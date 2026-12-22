"""What Bitty's server talks to, stood in for, so the simulator check needs
nothing of anyone's: the assistant (Hermes's run API, 8651), Apple's push
service (8652), the worker (8653) and Home Assistant (8654).

The tests set them up and read them on 8655, which also does what a test
can't do from inside a simulator: deliver a push, dim the screen, cut the
line. The watch reaches the server through 8660 so that the line can be cut.

Run by run.sh with the server's Python: BITTY_CHECK_DIR is where the app
looks for silent pushes and dimming (patch.py), BITTY_CHECK_DEVICE the
simulator's id.
"""

import asyncio
import json
import os
import secrets
from pathlib import Path

from aiohttp import web

from bitty_server import apns, push

DIR = Path(os.environ["BITTY_CHECK_DIR"])
DEVICE = os.environ["BITTY_CHECK_DEVICE"]
SERVER = 8650

S = {}


def reset():
    S.clear()
    S.update(
        runs={},
        asked=[],
        approvals=[],
        refuse_approvals=0,  # how many answers to approvals fail before one is taken
        heard=[],  # the bytes of each recording the worker was sent
        hear=[],  # what it makes of the next ones
        hear_status=200,
        said=[],
        say_seconds=2.0,
        pushes=[],
        home=[],
        story=0,  # which one is told, so that a test knows its own in the chat
        drop_once=False,  # the next answer's stream breaks after 5 events
    )


reset()
# in the server's instructions for a follow-up nobody addressed to Bitty, which
# the assistant lets pass by answering ∅
FOLLOW_UP = "right after your last answer"


class Run:
    def __init__(self, words, instructions):
        self.id = "run_" + secrets.token_hex(4)
        self.words, self.instructions = words, instructions or ""
        self.events, self.changed, self.answered = [], asyncio.Condition(), asyncio.Event()
        self.status, self.output = "running", ""
        self.choice = None

    async def emit(self, body):
        async with self.changed:
            self.events.append(body)
            self.changed.notify_all()

    async def say(self, text, pause=0.05):
        for word in text.split(" "):
            await self.emit({"event": "message.delta", "delta": word + " "})
            await asyncio.sleep(pause)

    async def done(self, output):
        self.status, self.output = "completed", output
        await self.emit({"event": "run.completed", "output": output})

    async def approval(self, request, text, command):
        self.answered.clear()
        await self.emit(
            {
                "event": "approval.request",
                "request_id": request,
                "description": text,
                "command": command,
                "choices": ["once", "session", "always", "deny"],
                "timeout_s": 300,
            }
        )

    async def go(self):
        w = self.words.lower()
        if FOLLOW_UP in self.instructions and "for you" not in w:
            await asyncio.sleep(1)
            await self.say("∅")
            return await self.done("∅")
        if "story" in w:
            told = [f"Sentence number {i} of story {S['story']}." for i in range(1, 31)]
            for s in told:
                await self.say(s, 0.12)  # 25 s in all: long enough to interrupt
            return await self.done(" ".join(told))
        if "approve twice" in w:
            await self.approval("req-a", "First: clean the build.", "rm -rf build")
            await asyncio.sleep(6)  # time for the test to unfold More on the first
            await self.emit({"event": "approval.settled", "request_id": "req-a"})
            await self.approval("req-b", "Second: push it.", "git push")
            await self.answered.wait()
            return await self.done(f"The second was answered {self.choice}.")
        if "later" in w:
            await asyncio.sleep(8)  # time for the test to get deep into Settings
            await self.approval("req-l", "Later: push it.", "git push")
            await self.answered.wait()
            return await self.done(f"You said {self.choice}.")
        if "approve" in w:
            await self.say("I need to check with you.")
            await self.emit({"event": "message.interim"})
            await self.approval(
                "req-1",
                "Clean the build folder of the website, all of it.",
                "rm -rf /home/user/code/website/build --verbose --one-file-system",
            )
            await self.answered.wait()
            await self.emit({"event": "approval.responded", "request_id": "req-1"})
            return await self.done(f"You said {self.choice}.")
        if "drop" in w:
            S["drop_once"] = True
            text = "The line dropped in the middle and I carried on without repeating myself."
            await self.say(text, 0.3)
            return await self.done(text)
        await asyncio.sleep(1)
        text = "Here is a short answer. And its second sentence."
        await self.say(text)
        await self.done(text)


async def start(r):
    body = await r.json()
    run = Run(body.get("input", ""), body.get("instructions"))
    S["runs"][run.id] = run
    S["asked"].append(
        {
            "input": run.words,
            "session": r.headers.get("X-Hermes-Session-Key"),
            "overheard": FOLLOW_UP in run.instructions,
        }
    )
    run.task = asyncio.create_task(run.go())
    return web.json_response({"run_id": run.id, "status": "started"})


async def events(r):
    run = S["runs"].get(r.match_info["run"])
    if run is None:
        return web.Response(status=404)
    out = web.StreamResponse(headers={"Content-Type": "text/event-stream"})
    await out.prepare(r)
    at = int(r.headers.get("Last-Event-ID", "0"))
    sent = 0
    while True:
        async with run.changed:
            while len(run.events) <= at:
                try:
                    # Hermes sends its own every 10 s
                    await asyncio.wait_for(run.changed.wait(), 10)
                except TimeoutError:
                    await out.write(b": keepalive\n\n")
        while at < len(run.events):
            body = run.events[at]
            at += 1
            await out.write(f"id: {at}\ndata: {json.dumps(body)}\n\n".encode())
            sent += 1
            if S["drop_once"] and sent == 5:
                S["drop_once"] = False
                r.transport.close()
                return out
            if body["event"] in ("run.completed", "run.failed"):
                return out


async def status(r):
    run = S["runs"].get(r.match_info["run"])
    if run is None:
        return web.Response(status=404)
    return web.json_response({"run_id": run.id, "status": run.status, "output": run.output})


async def approval(r):
    body = await r.json()
    if S["refuse_approvals"] > 0:
        S["refuse_approvals"] -= 1
        S["approvals"].append(body | {"refused": True})
        return web.Response(status=500, text="not this time")
    S["approvals"].append(body)
    run = S["runs"][r.match_info["run"]]
    run.choice = body.get("choice")
    run.answered.set()
    return web.json_response({"ok": True})


async def apns_push(r):
    headers = {k.lower(): v for k, v in r.headers.items() if k.lower().startswith("apns")}
    S["pushes"].append({"headers": headers, "body": await r.json()})
    return web.Response(status=200)


async def hear(r):
    pcm = await r.read()
    S["heard"].append(len(pcm))
    if S["hear_status"] != 200:
        return web.Response(status=S["hear_status"], text="away")
    text = S["hear"].pop(0) if S["hear"] else ""
    return web.json_response({"text": text, "language": "en"})


async def say(r):
    body = await r.json()
    S["said"].append(body["text"])
    # silence, so the Mac isn't talking to anyone: 24 kHz, 2 bytes a sample
    return web.Response(
        body=bytes(int(24000 * S["say_seconds"]) * 2),
        headers={"X-Sample-Rate": "24000", "Content-Type": "audio/L16"},
    )


async def voices(r):
    return web.json_response([{"id": "ada", "name": "Ada", "about": "calm", "language": "en"}])


async def home(r):
    body = await r.json()
    S["home"].append(body["text"])
    speech = {"plain": {"speech": "Turned on the lamp"}}
    return web.json_response({"response": {"response_type": "action_done", "speech": speech}})


async def ctl_reset(r):
    old = S["runs"]
    for run in old.values():
        run.task.cancel()
        if run.status == "running":
            run.status = "failed"
            await run.emit({"event": "run.failed", "error": "the next test began"})
    reset()
    S["runs"] = old
    return web.json_response({})


async def ctl_set(r):
    S.update(await r.json())
    return web.json_response({})


async def ctl_state(r):
    return web.json_response({k: v for k, v in S.items() if k != "runs"})


async def ctl_seal(r):
    """A push as the server seals and sends it, for the keys a test made."""
    b = await r.json()
    said = push.said(b["kind"], 86400, b["now"], b["fields"])
    sealed = push.seal(said, push.unb64url(b["p256dh"]), push.unb64url(b["auth"]))
    return web.json_response(json.loads(apns.payload(sealed, b["kind"], True)))


async def ctl_push(r):
    """Delivers a push the server sent, as it was."""
    payload = await r.json()
    file = DIR / "push.json"
    file.write_text(json.dumps(payload))
    if "alert" not in payload["aps"]:
        # simctl refuses a push with nothing to show: the patched app takes it,
        # renamed into place so it's never read half written
        file.rename(DIR / "nudge.json")
        return web.Response()
    command = ["xcrun", "simctl", "push", DEVICE, "com.example.bitty", str(file)]
    process = await asyncio.create_subprocess_exec(*command)
    return web.Response(status=200 if await process.wait() == 0 else 500)


async def ctl_dim(r):
    if r.match_info["to"] == "on":
        (DIR / "dim").touch()
    else:
        (DIR / "dim").unlink(missing_ok=True)
    return web.Response()


LINE = {"up": True, "open": set()}


async def ctl_line(r):
    LINE["up"] = r.match_info["to"] == "on"
    if not LINE["up"]:
        for writer in list(LINE["open"]):
            writer.transport.abort()
    return web.Response()


async def pipe(reader, writer):
    try:
        while part := await reader.read(65536):
            writer.write(part)
            await writer.drain()
    except OSError:
        pass  # the line was cut, or one end hung up
    finally:
        writer.close()


async def line(reader, writer):
    if not LINE["up"]:
        return writer.transport.abort()
    there, back = await asyncio.open_connection("127.0.0.1", SERVER)
    LINE["open"] |= {writer, back}
    await asyncio.gather(pipe(reader, back), pipe(there, writer))
    LINE["open"] -= {writer, back}


def make(routes):
    # room for a recording: 16 kHz PCM is 2 MB a minute, and aiohttp takes 1 MB
    app = web.Application(client_max_size=8 << 20)
    app.add_routes(routes)
    return app


async def main():
    apps = {
        8651: make(
            [
                web.post("/v1/runs", start),
                web.get("/v1/runs/{run}/events", events),
                web.get("/v1/runs/{run}", status),
                web.post("/v1/runs/{run}/approval", approval),
            ]
        ),
        8652: make([web.post("/3/device/{token}", apns_push)]),
        8653: make(
            [web.post("/v1/hear", hear), web.post("/v1/say", say), web.get("/v1/voices", voices)]
        ),
        8654: make([web.post("/api/conversation/process", home)]),
        8655: make(
            [
                web.post("/reset", ctl_reset),
                web.post("/set", ctl_set),
                web.get("/state", ctl_state),
                web.post("/seal", ctl_seal),
                web.post("/push", ctl_push),
                web.post("/dim/{to}", ctl_dim),
                web.post("/line/{to}", ctl_line),
            ]
        ),
    }
    for port, app in apps.items():
        runner = web.AppRunner(app)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", port).start()
    async with await asyncio.start_server(line, "127.0.0.1", 8660) as server:
        await server.serve_forever()


asyncio.run(main())
