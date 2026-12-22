"""Messages to Apple Watches, through Apple's push service (APNs).

Sealed as Web Push seals them (push.seal, RFC 8291): the watch registers its
APNs device token with a P-256 public key and a secret of its own, and what's
said travels as ciphertext that the watch's notification extension opens.
Apple sees the device token, when, the size in 256-byte steps and whether
it's an alert, never what's said. Each user signs with their own APNs key
(BITTY_APNS_*), from the Apple Developer team the watch app is built with.

APNs keeps only the newest push for an app while the watch is away, so a
nudge is sent never to be stored (`apns-expiration: 0`), and the server
keeps each message until it expires for the watch to fetch when it opens
(push.Push.kept).
"""

import base64
import json
import logging
import re
import time
from dataclasses import dataclass
from pathlib import Path

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature

log = logging.getLogger("bitty-server.apns")
# httpx logs each request's URL at INFO, and an APNs URL ends in the watch's
# device token: never logged
logging.getLogger("httpx").setLevel(logging.WARNING)

HOSTS = {
    "production": "https://api.push.apple.com",
    "sandbox": "https://api.sandbox.push.apple.com",
}
# APNs refuses a provider token refreshed more often than every 20 minutes
# and one older than an hour: renewed at 50
TOKEN_SECONDS = 50 * 60
# an alert's whole payload, APNs's limit
MAX_PAYLOAD = 4096
# what an alert says until the watch's extension opens it, and if it can't
FALLBACK = {"message": "Bitty has a message for you.", "chamber": "An agent is waiting on you."}
# a connection idle for hours dies without a word: kept a minute at most
KEEPALIVE_SECONDS = 60
# APNs answers in well under a second: this bounds a connection that hangs,
# so the assistant's notify gets its answer
TIMEOUT_SECONDS = 10.0
# a device token is 32 bytes today; Apple says not to count on its length,
# and allows up to 100
TOKEN = re.compile(r"[0-9a-f]{64,200}")
# a bundle id, reverse DNS: what the watch app is, and what APNs pushes to
TOPIC = re.compile(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")
TEN = re.compile(r"[A-Z0-9]{10}")


class Refused(ValueError):
    """A registration or a configuration this server won't use."""


class Unreachable(RuntimeError):
    """APNs couldn't be reached, twice."""


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


class ProviderKey:
    """The APNs auth key (.p8) of the Apple Developer team the watch app is
    built with, its key id and the team's id: they sign a provider token
    (ES256), kept for TOKEN_SECONDS."""

    def __init__(self, path: Path, key_id: str, team_id: str, topic: str, clock=time.time):
        if not TEN.fullmatch(key_id or ""):
            raise Refused("BITTY_APNS_KEY_ID is the key's 10-character id, as Apple shows it")
        if not TEN.fullmatch(team_id or ""):
            raise Refused("BITTY_APNS_TEAM_ID is the team's 10-character id, as Apple shows it")
        if not TOPIC.fullmatch(topic or ""):
            raise Refused(
                "BITTY_APNS_TOPIC is the watch app's bundle id, such as com.example.bitty"
            )
        loaded = serialization.load_pem_private_key(path.read_bytes(), password=None)
        if not isinstance(loaded, ec.EllipticCurvePrivateKey) or loaded.curve.name != "secp256r1":
            raise Refused(f"{path} isn't an APNs auth key (a .p8, P-256)")
        self._key = loaded
        self.key_id, self.team_id = key_id, team_id
        # the only app pushes go to: a team's key reaches all its apps, and a
        # watch's key must not make this server push to another
        self.topic = topic
        self.clock = clock
        self._token: tuple[float, str] | None = None

    def token(self) -> str:
        """The provider token, made anew when it's TOKEN_SECONDS old."""
        if self._token and self.clock() - self._token[0] < TOKEN_SECONDS:
            return self._token[1]
        return self._make()

    def renew(self, rejected: str) -> str:
        """APNs called `rejected` expired: a new one, unless another push
        already made one (APNs throttles a team's token changes)."""
        if self._token and self._token[1] != rejected:
            return self._token[1]
        return self._make()

    def _make(self) -> str:
        now = self.clock()
        header = b64url(json.dumps({"alg": "ES256", "kid": self.key_id}).encode())
        claims = b64url(json.dumps({"iss": self.team_id, "iat": int(now)}).encode())
        signing = f"{header}.{claims}".encode()
        r, s = decode_dss_signature(self._key.sign(signing, ec.ECDSA(hashes.SHA256())))
        signature = b64url(r.to_bytes(32, "big") + s.to_bytes(32, "big"))
        self._token = (now, f"{header}.{claims}.{signature}")
        return self._token[1]


def registration(apns: object, now: float, topic: str) -> dict:
    """Where APNs reaches a watch (`{"token", "environment", "topic"}`),
    checked: its device token in hex, the APNs host that token belongs to,
    and the app's bundle id, which must be `topic`, the one configured. Kept
    with when it came (seconds, as precise as the clock: a 410's time is in
    milliseconds), which a later 410 is weighed against. Raises Refused."""
    if not isinstance(apns, dict):
        raise Refused("expected apns")
    token, environment, given_topic = apns.get("token"), apns.get("environment"), apns.get("topic")
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise Refused("expected apns.token, the device token in lowercase hex")
    if environment not in HOSTS:
        raise Refused("expected apns.environment, sandbox or production")
    if given_topic != topic:
        raise Refused(
            "expected apns.topic, the watch app's bundle id this server pushes to (BITTY_APNS_TOPIC)"
        )
    return {"apns": token, "environment": environment, "topic": topic, "since": now}


def payload(sealed: bytes, kind: str, alert: bool) -> bytes:
    """What APNs carries: the sealed push in `b`, and for an alert, a
    fallback line the watch's extension replaces with what's said (it runs
    only for a mutable alert with a body)."""
    aps: dict = {"content-available": 1}
    if alert:
        aps = {"alert": {"title": "Bitty", "body": FALLBACK.get(kind, FALLBACK["message"])}}
        aps |= {"mutable-content": 1, "sound": "default"}
    body = json.dumps({"aps": aps, "b": b64url(sealed)}, separators=(",", ":")).encode()
    if len(body) > MAX_PAYLOAD:
        # push.MAX_PLAIN is sized for this not to happen
        raise ValueError(f"an APNs payload of {len(body)} bytes, of {MAX_PAYLOAD} at most")
    return body


@dataclass(frozen=True)
class Answer:
    """What APNs said: its status, its reason, and for 410 since when the
    token is no longer valid (seconds)."""

    status: int
    reason: str = ""
    gone_since: float | None = None


class Apns:
    """One HTTP/2 client for the server's life (APNs wants a connection kept,
    not one per push), and the provider key it signs with."""

    def __init__(self, key: ProviderKey, client: httpx.AsyncClient | None = None):
        self.key = key
        self.client = client or httpx.AsyncClient(
            http2=True,
            timeout=httpx.Timeout(TIMEOUT_SECONDS),
            limits=httpx.Limits(keepalive_expiry=KEEPALIVE_SECONDS),
        )

    async def close(self) -> None:
        await self.client.aclose()

    async def send(
        self, sub: dict, body: bytes, *, alert: bool, expires: int, collapse: str | None
    ) -> Answer:
        """Posts `body` to the watch registered as `sub`. A token APNs calls
        expired is made anew once, and a connection that died idle is tried
        once more, each on its own. Raises Unreachable."""
        headers = {
            # the configured app's, whatever a registration says
            "apns-topic": self.key.topic,
            "apns-push-type": "alert" if alert else "background",
            # a background push must be 5; an alert shows at once
            "apns-priority": "10" if alert else "5",
            "apns-expiration": str(expires),
        }
        if collapse:
            headers["apns-collapse-id"] = collapse
        url = f"{HOSTS[sub['environment']]}/3/device/{sub['apns']}"
        token = self.key.token()
        reconnected = renewed = False
        while True:
            headers["authorization"] = f"bearer {token}"
            try:
                response = await self.client.post(url, content=body, headers=headers)
            except httpx.TransportError as e:
                if reconnected:
                    raise Unreachable(f"APNs can't be reached: {type(e).__name__}") from None
                reconnected = True
                continue
            reason, gone = _said(response)
            if response.status_code == 403 and reason == "ExpiredProviderToken" and not renewed:
                renewed = True
                token = self.key.renew(token)
                continue
            return Answer(response.status_code, reason, gone)


def _said(response: httpx.Response) -> tuple[str, float | None]:
    """APNs's reason for an answer, and for 410 its timestamp (ms) in seconds."""
    try:
        found = response.json()
    except ValueError:
        return "", None
    if not isinstance(found, dict):
        return "", None
    stamp = found.get("timestamp")
    return str(found.get("reason", "")), stamp / 1000 if isinstance(stamp, int | float) else None
