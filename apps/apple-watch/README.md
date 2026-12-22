# Bitty on an Apple Watch

A watch-only app for watchOS 10 and newer that makes the watch a direct line
to Bitty, as the Android app does on Wear OS and standalone Android watches:
her face, talking and typing, the chat, approvals, what your coding agents
wait on, commands, and messages from her. It talks only to the Bitty server
it's paired with. Swift and SwiftUI; built and signed in Xcode by each user,
with their own Apple Developer account ([docs/apple-watch.md](../../docs/apple-watch.md)).

## How it talks

Pages, swiped between: her face, filling the screen; the chat and Agents, in
the order the user set (on the watch or the console); and Settings.

- **Her face** plays `packages/face`'s tall export, the one the Android app
  plays on a rectangular watch: Apple Watch screens are about 1.22 times as
  tall as wide. Each cell is an LED, at the largest whole size that fits.
  With the wrist down (Always On), her clock shows, dimmed. A tap on her
  listens, or stops her.
- **Listening**: with the worker, the watch records what's said (16 kHz
  PCM, until a pause: `Ears.swift`, and BittyKit's `Utterance`) and the worker
  hears it, through Bitty's server. Without it, or without the microphone, a
  text field opens: the watch's own dictation, Scribble or keyboard.
- **Thinking**: a run on the assistant through Bitty's server, the same run
  contract as the Android app (`BittyKit`): the conversation goes on while
  the user keeps talking, and a stream that drops is picked up again where it
  was. A run left when the app closed is picked up when it opens again.
- **Answering**: the first paragraph is said aloud as it streams in (the
  worker's voice, or the watch's own), the whole reply is in the chat.
  Follow-ups (Settings → Conversation) listen again while she's on screen.
- **Approvals**, **Agents** and **Commands** work as on the Android app: by
  tap, never "always", "this session" behind More; an item's fields and
  buttons; Bitty's proposed commands shown in full to approve.
- **Messages from Bitty** come through Apple's push service, sealed for this
  watch alone (RFC 8291, as Web Push seals them for an Android watch): the
  notification extension (`BittyNotifications`) opens each on the watch and
  shows what's said; Apple sees only a fallback line. A message is also put
  in the chat. APNs keeps only the newest push while a watch is away, so each
  opening fetches the messages the server kept, the settings and what waits.
- **Her complication** (`BittyWidgets`) shows her face and opens her;
  **Talk to Bitty** is offered to Siri, Shortcuts and the Ultra's Action button.

Not on Apple Watch: listening all day, her name and Only my voice, which need
the microphone in the background, and watchOS doesn't give it.

## Build

Needs a Mac with Xcode 26 or newer (Swift 6.2) and its watchOS platform, and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) only to change the project.

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # your team id and bundle id
open Bitty.xcodeproj                                      # the Bitty scheme, your watch, Run
cd BittyKit && swift test                                 # its core, without Xcode's watchOS SDK
```

`project.yml` is the source of `Bitty.xcodeproj`: change it, run `xcodegen`,
commit both. On a Mac with only the Command Line Tools, `swift test` needs
`-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`
to find Swift Testing's macros.

A debug build may pair with a test server on the Mac running the simulator,
over plain HTTP to `localhost` (`bitty-server` with `BITTY_PUBLIC_URL` and
`BITTY_HOST` on it); the release build takes HTTPS only.

After changing the app, `Simulator/run.sh` goes through it on a simulator, tap by
tap, against the server in this checkout ([Simulator/README.md](Simulator/README.md)).

## Layout

```
BittyKit/            the app's core, a Swift package: the server's API, the run contract,
                     pushes, settings, Agents, commands, languages, picking speech out
                     of the microphone (Utterance), the face's manifest
Bitty/               the app: Bitty.swift (one exchange at a time), Ears, Voice, FaceView,
                     the screens, Intents (Siri, Shortcuts, the Action button)
BittyNotifications/  opens each push on the watch
BittyWidgets/        her complication
Shared/              what the app and the extension share: the keychain, the chat
Config/              build settings; your team and bundle id in Local.xcconfig
Simulator/           the whole app checked on a simulator, by hand
project.yml          the source of Bitty.xcodeproj (XcodeGen)
```
