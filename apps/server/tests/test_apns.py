"""Apple Watches: what they may register, the provider token, what APNs is
sent (sealed as Web Push is), how each of its answers is taken, and the
messages kept for a watch to fetch."""

import asyncio
import base64
import json
import logging

import httpx
import pytest
from conftest import AUTH, connector
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from test_push import AUTH_SECRET, UA_PRIVATE, UA_PUBLIC, opened, private

from bitty_server import apns, push
from bitty_server import app as server
from bitty_server.push import Key, Push, unb64url

TOKEN = "ab" * 32
TOPIC = "com.example.bitty.watchkitapp"
REGISTRATION = {
    "apns": {"token": TOKEN, "environment": "sandbox", "topic": TOPIC},
    "keys": {"p256dh": UA_PUBLIC, "auth": AUTH_SECRET},
}


@pytest.fixture
def team_key(tmp_path):
    made = ec.generate_private_key(ec.SECP256R1())
    path = tmp_path / "AuthKey_ABCDE12345.p8"
    path.write_bytes(
        made.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    return path, made


def unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def test_an_apple_watch_registers_its_token_the_app_and_keys_to_seal_with():
    found = push.apple_subscription(REGISTRATION, 1_800_000_000.25, TOPIC)
    assert found == {
        "apns": TOKEN,
        "environment": "sandbox",
        "topic": TOPIC,
        "since": 1_800_000_000.25,
        "p256dh": UA_PUBLIC,
        "auth": AUTH_SECRET,
    }
    for apns_part in (
        {"token": "AB" * 32, "environment": "sandbox", "topic": TOPIC},  # not lowercase hex
        {"token": TOKEN, "environment": "development", "topic": TOPIC},
        # another app of the team's: a watch's key never makes the server push to it
        {"token": TOKEN, "environment": "sandbox", "topic": "com.example.another"},
    ):
        with pytest.raises(push.Refused):
            push.apple_subscription({"apns": apns_part, "keys": REGISTRATION["keys"]}, 0, TOPIC)
    with pytest.raises(push.Refused):
        push.apple_subscription({"apns": REGISTRATION["apns"], "keys": {"p256dh": "x"}}, 0, TOPIC)


def test_the_provider_token_is_es256_signed_and_kept_under_an_hour(team_key):
    path, made = team_key
    now = [1_800_000_000.0]
    key = apns.ProviderKey(path, "ABCDE12345", "TEAM123456", TOPIC, clock=lambda: now[0])
    token = key.token()
    header, claims, signature = token.split(".")
    assert json.loads(unb64(header)) == {"alg": "ES256", "kid": "ABCDE12345"}
    assert json.loads(unb64(claims)) == {"iss": "TEAM123456", "iat": 1_800_000_000}
    raw = unb64(signature)
    der = encode_dss_signature(int.from_bytes(raw[:32]), int.from_bytes(raw[32:]))
    made.public_key().verify(der, f"{header}.{claims}".encode(), ec.ECDSA(hashes.SHA256()))
    # APNs refuses one renewed more often than every 20 minutes
    now[0] += 49 * 60
    assert key.token() == token
    now[0] += 2 * 60
    renewed = key.token()
    assert renewed != token
    # expired for one push and then another: renewed once, not per push
    assert key.renew(token) == renewed
    with pytest.raises(apns.Refused):
        apns.ProviderKey(path, "short", "TEAM123456", TOPIC)
    with pytest.raises(apns.Refused):
        apns.ProviderKey(path, "ABCDE12345", "TEAM123456", "no-dots")


def test_the_largest_message_fits_in_an_apns_payload():
    plain = push.said("message", 86400, 0, {"title": "न" * 100, "text": "न" * (push.MAX_TEXT // 3)})
    sealed = push.seal(plain, unb64url(UA_PUBLIC), unb64url(AUTH_SECRET))
    assert len(apns.payload(sealed, "message", alert=True)) <= apns.MAX_PAYLOAD


class FakeApns:
    """APNs as httpx's mock transport: each request kept, answers in turn."""

    def __init__(self):
        self.sent: list[httpx.Request] = []
        self.answers: list[tuple[int, dict]] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.sent.append(request)
        answer = self.answers.pop(0) if self.answers else (200, {})
        if answer == "dropped":
            raise httpx.ConnectError("the connection died", request=request)
        status, body = answer
        return httpx.Response(status, json=body or None)


async def with_apple_watch(make, state, watches, team_key, transport=None):
    fake = FakeApns()
    client = httpx.AsyncClient(transport=transport or httpx.MockTransport(fake))
    sender = apns.Apns(apns.ProviderKey(team_key[0], "ABCDE12345", "TEAM123456", TOPIC), client)
    pusher = Push(Key(state / "push_key.pem"), watches, apns=sender)
    pusher.backoff = 0
    [watch] = [w["id"] for w in watches.listed()]
    watches.register_push(watch, push.apple_subscription(REGISTRATION, pusher.clock(), TOPIC))
    app = await make(push=pusher)
    return app, fake, watch


async def test_a_message_reaches_an_apple_watch_sealed_in_an_alert(make, state, watches, team_key):
    client, fake, _ = await with_apple_watch(make, state, watches, team_key)
    note = {"json": {"text": "The backup finished.", "title": "Bitty"}, "headers": connector(state)}
    assert (await client.post("/v1/connector/notify", **note)).status == 200
    [sent] = fake.sent
    assert sent.url == f"https://api.sandbox.push.apple.com/3/device/{TOKEN}"
    h = sent.headers
    assert (
        h["apns-topic"] == TOPIC and h["apns-push-type"] == "alert" and h["apns-priority"] == "10"
    )
    assert h["authorization"].startswith("bearer ")
    body = json.loads(sent.content)
    # Apple sees a fallback line, never what's said
    assert b"backup" not in sent.content
    assert body["aps"]["mutable-content"] == 1 and body["aps"]["alert"]["body"]
    told = json.loads(opened(unb64(body["b"]), private(UA_PRIVATE), unb64url(AUTH_SECRET)))
    assert told["kind"] == "message" and told["text"] == "The backup finished."
    # kept by APNs until the message stops mattering, replacing a copy of itself
    assert h["apns-expiration"] == str(told["exp"]) and h["apns-collapse-id"] == told["msg"]


async def test_nudges_are_background_never_kept_and_spaced(make, state, watches, team_key):
    client, fake, _ = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    await pusher.send_settings(session)
    # a second within APPLE_NUDGE_EVERY: the watch syncs when Bitty opens anyway
    await pusher.send_chamber(session, None)
    [nudge] = fake.sent
    h = nudge.headers
    assert h["apns-push-type"] == "background" and h["apns-priority"] == "5"
    assert h["apns-expiration"] == "0" and "apns-collapse-id" not in h
    assert json.loads(nudge.content)["aps"] == {"content-available": 1}
    # a new item is an alert, whenever it comes
    await pusher.send_chamber(session, {"id": 3, "ref": "r", "title": "#3 Deploy", "text": "ok?"})
    assert fake.sent[-1].headers["apns-push-type"] == "alert"


async def test_each_answer_of_apns(make, state, watches, team_key):
    client, fake, watch = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    # busy, then taken
    fake.answers = [(429, {"reason": "TooManyRequests"}), (200, {})]
    await pusher.send(session, "Bitty", "One.")
    assert len(fake.sent) == 2
    # an expired token is made anew once, not counted as a refusal
    fake.answers = [(403, {"reason": "ExpiredProviderToken"}), (200, {})]
    await pusher.send(session, "Bitty", "Two.")
    assert fake.sent[-1].headers["authorization"] != fake.sent[-2].headers["authorization"]
    # a token of the other APNs host: kept for doctor to show
    fake.answers = [(400, {"reason": "BadDeviceToken"})]
    with pytest.raises(RuntimeError):
        await pusher.send(session, "Bitty", "Three.")
    assert watches.push_summary(pusher.allowed)["refused"] == 1
    # unregistered before the watch registered this token, in the same second
    # even: not this one's to drop
    watches.register_push(watch, push.apple_subscription(REGISTRATION, 1_800_000_000.9, TOPIC))
    since = watches.push_registrations()[watch]["since"]
    fake.answers = [(410, {"reason": "Unregistered", "timestamp": 1_800_000_000_100})]
    with pytest.raises(RuntimeError):
        await pusher.send(session, "Bitty", "Four.")
    assert watches.push_registrations()
    # unregistered since: dropped, the watch registers again when Bitty opens
    fake.answers = [(410, {"reason": "Unregistered", "timestamp": (since + 60) * 1000})]
    with pytest.raises(push.NotSetUp):
        await pusher.send(session, "Bitty", "Five.")
    assert watches.push_registrations() == {}


async def test_messages_wait_for_an_apple_watch_until_they_expire(make, state, watches, team_key):
    client, _, _ = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    await pusher.send(session, "Bitty", "First.")
    await pusher.send(session, "Bitty", "Second.")
    found = await (await client.get("/v1/messages", headers=AUTH)).json()
    assert [m["text"] for m in found["messages"]] == ["First.", "Second."]
    assert all(m["kind"] == "message" and m["msg"] for m in found["messages"])
    assert (await client.get("/v1/messages")).status == 401
    # a day later they no longer matter
    pusher.clock = lambda: found["messages"][-1]["exp"] + 1
    assert (await (await client.get("/v1/messages", headers=AUTH)).json())["messages"] == []


async def test_an_apple_watch_registers_only_where_the_server_has_an_apns_key(
    make, state, watches, team_key
):
    plain = await make(push=Push(Key(state / "push_key.pem"), watches))
    told = await (await plain.get("/v1/hello", headers=AUTH)).json()
    assert told["push"]["apns"] is False
    response = await plain.post("/v1/push/register", json=REGISTRATION, headers=AUTH)
    assert response.status == 400 and "APNs" in await response.text()

    client, _, _ = await with_apple_watch(make, state, watches, team_key)
    assert (await (await client.get("/v1/hello", headers=AUTH)).json())["push"]["apns"] is True
    assert (await client.post("/v1/push/register", json=REGISTRATION, headers=AUTH)).status == 200
    assert watches.listed(client.server.app[server.PUSH].allowed)[0]["push"] == "on"
    bad = REGISTRATION | {"apns": REGISTRATION["apns"] | {"token": "nothex"}}
    assert (await client.post("/v1/push/register", json=bad, headers=AUTH)).status == 400
    assert (await client.post("/v1/push/register", json={"apns": None}, headers=AUTH)).status == 200
    assert watches.push_registrations() == {}


async def test_a_dropped_connection_and_an_expired_token_each_get_their_retry(
    make, state, watches, team_key
):
    client, fake, _ = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    fake.answers = ["dropped", (403, {"reason": "ExpiredProviderToken"}), (200, {})]
    await pusher.send(session, "Bitty", "One.")
    assert len(fake.sent) == 3
    assert fake.sent[2].headers["authorization"] != fake.sent[1].headers["authorization"]


async def test_apns_out_of_reach_is_a_bad_gateway_for_the_assistant(make, state, watches, team_key):
    client, fake, _ = await with_apple_watch(make, state, watches, team_key)
    fake.answers = ["dropped", "dropped"]
    note = {"json": {"text": "Hello."}, "headers": connector(state)}
    assert (await client.post("/v1/connector/notify", **note)).status == 502
    # not sent: not kept for the watch to fetch either
    assert (await (await client.get("/v1/messages", headers=AUTH)).json())["messages"] == []


async def test_the_device_token_is_never_logged(make, state, watches, team_key, caplog):
    client, _, _ = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    with caplog.at_level(logging.DEBUG):
        await pusher.send(client.server.app[server.SESSION], "Bitty", "One.")
    assert TOKEN not in caplog.text


async def test_only_what_apns_took_is_kept_and_never_past_its_time(make, state, watches, team_key):
    client, fake, watch = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    fake.answers = [(400, {"reason": "BadDeviceToken"})]
    with pytest.raises(RuntimeError):
        await pusher.send(session, "Bitty", "Refused.")
    assert pusher.kept(watch) == []
    # the newest APPLE_KEPT, oldest first
    for i in range(push.APPLE_KEPT + 1):
        await pusher.send(session, "Bitty", f"Message {i}.")
    kept = pusher.kept(watch)
    assert len(kept) == push.APPLE_KEPT and kept[0]["text"] == "Message 1."
    # expired: gone from memory, not only from what's served
    later = kept[-1]["exp"] + 1
    pusher.clock = lambda: later
    await pusher.purge()
    assert pusher._kept == {}
    # a watch unpaired: its messages go with it
    pusher.clock = lambda: later - 2 * 86400
    await pusher.send(session, "Bitty", "Again.")
    watches.forget(watch)
    await pusher.purge()
    assert pusher._kept == {}


async def test_an_apple_watch_of_another_app_is_blocked(make, state, watches, team_key):
    client, fake, watch = await with_apple_watch(make, state, watches, team_key)
    pusher = client.server.app[server.PUSH]
    other = push.apple_subscription(REGISTRATION, 0, TOPIC) | {"topic": "com.example.another"}
    watches.register_push(watch, other)
    assert watches.listed(pusher.allowed)[0]["push"] == "blocked"
    with pytest.raises(push.NotSetUp):
        await pusher.send(client.server.app[server.SESSION], "Bitty", "One.")
    assert fake.sent == [] and pusher.kept(watch) == []


class HeldFirst:
    """APNs answering the first push only once let go."""

    def __init__(self):
        self.let_go = asyncio.Event()
        self.seen = 0

    async def __call__(self, request: httpx.Request) -> httpx.Response:
        self.seen += 1
        if self.seen == 1:
            await self.let_go.wait()
        return httpx.Response(200)


async def test_kept_messages_keep_the_order_they_were_said_in(make, state, watches, team_key):
    held = HeldFirst()
    client, _, watch = await with_apple_watch(
        make, state, watches, team_key, httpx.MockTransport(held)
    )
    pusher = client.server.app[server.PUSH]
    session = client.server.app[server.SESSION]
    first = asyncio.create_task(pusher.send(session, "Bitty", "First."))
    while held.seen < 1:
        await asyncio.sleep(0)
    await pusher.send(session, "Bitty", "Second.")
    held.let_go.set()
    await first
    assert [m["text"] for m in pusher.kept(watch)] == ["First.", "Second."]


async def test_an_answer_after_the_watch_was_unpaired_keeps_nothing(make, state, watches, team_key):
    held = HeldFirst()
    client, _, watch = await with_apple_watch(
        make, state, watches, team_key, httpx.MockTransport(held)
    )
    pusher = client.server.app[server.PUSH]
    sending = asyncio.create_task(pusher.send(client.server.app[server.SESSION], "Bitty", "Late."))
    while held.seen < 1:
        await asyncio.sleep(0)
    watches.forget(watch)
    await pusher.purge()
    held.let_go.set()
    await sending
    assert pusher._kept == {}


async def test_registering_again_meanwhile_keeps_what_was_sent(make, state, watches, team_key):
    held = HeldFirst()
    client, _, watch = await with_apple_watch(
        make, state, watches, team_key, httpx.MockTransport(held)
    )
    pusher = client.server.app[server.PUSH]
    sending = asyncio.create_task(pusher.send(client.server.app[server.SESSION], "Bitty", "Kept."))
    while held.seen < 1:
        await asyncio.sleep(0)
    # Bitty opened: the same watch, the same token and keys, registered anew
    watches.register_push(watch, push.apple_subscription(REGISTRATION, pusher.clock() + 5, TOPIC))
    held.let_go.set()
    await sending
    assert [m["text"] for m in pusher.kept(watch)] == ["Kept."]
