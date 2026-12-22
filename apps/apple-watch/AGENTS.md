# Bitty's Apple Watch app (`apps/apple-watch`)

> **Keep this file current.** When structure, tooling or the contract with the server change, update this document in the same change.
>
> Repo-wide rules are in the root [`AGENTS.md`](../../AGENTS.md); the Android app's [`apps/watch/AGENTS.md`](../watch/AGENTS.md) holds the rules both watches keep (Pause, approvals, secrets, no address built in, never logging what's said). This adds what's specific to Apple Watch. Paths are relative to `apps/apple-watch/`.

## What it is

A watch-only SwiftUI app for watchOS 10 and newer that talks to the user's own Bitty server, as the Android app does: pairing by code, the run contract, approvals, Agents, commands, settings shared with the console, and pushes. Each user builds and signs it with their own Apple Developer team, bundle id and APNs key; nothing of a deployment is built in.

## Layout

- `BittyKit/`: a Swift package with everything that isn't a screen: the server's API (`Home.swift`), the run contract and its resumable event stream (`RunEvent.swift`, `EventStream.swift`), pushes opened on the watch (`Push.swift`), settings, Agents, commands, languages, `Saying`, `Utterance` (speech picked out of the microphone's sound) and the face's manifest. Plain Foundation and CryptoKit: `swift test` runs it on any Mac, without Xcode's watchOS SDK. Its tests port the Android app's tests of the same contract case for case; a change to the contract changes both.
- `Bitty/`: the app (SwiftUI): `Bitty.swift` (one exchange at a time, as the Android `Bitty`), `Ears.swift`, `Voice.swift`, `FaceView.swift`, the screens, `Intents.swift` (Siri, Shortcuts and the Ultra's Action button).
- `BittyNotifications/`: the notification service extension that opens each push.
- `BittyWidgets/`: the complication.
- `Shared/`: what the app and the extension share: the keychain, and the chat in the App Group (`ChatFile` in BittyKit: one file both processes change under a lock, each message added once, with its id).
- `Simulator/`: the app checked on a simulator against the real server, by hand (its [README](Simulator/README.md)). It runs on a patched copy: a change to the code `patch.py` replaces (the microphone, asking for notifications, the app's scene) changes it too.
- `project.yml`: the source of `Bitty.xcodeproj` (XcodeGen). Change it, run `xcodegen`, commit both. A folder two targets build (`Shared`) is listed plainly in each: given a `group:` of its own name, XcodeGen loops forever at "Generating project".
- `Config/`: build settings; the user's team and bundle id in `Local.xcconfig`, which Git ignores.

## Rules

- **The face is `packages/face`'s**: the app plays `apps/watch/app/src/main/assets/face-tall` and the complication `…/face`, taken by the project from there (folder references), never copied or drawn here. Apple Watch screens are about 1.22 times as tall as wide: the tall export fits them, in whole LEDs (`Leds`). Her colours come from `Palette.swift`, written by `bitty-face-palette`; `Colours.swift` names what the app uses. The app icon is `design/build_icons.py`'s.
- **Pushes are sealed** (RFC 8291) for this watch alone and opened on it (`PushKeys.open`, pinned to the RFC's example as the server's seal is): APNs sees a fallback line, never what's said. The extension opens a push without the network and keeps nothing of the sealed copy; the push keys and the server's key live in the keychain, this device only (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, never synced), in the access group the app and the extension share. APNs keeps only an app's newest push while the watch is away: every opening asks the server for the messages it kept (`GET /v1/messages`), the settings and what waits; a background push is a nudge to do the same.
- **The run contract is the Android app's**: `bitty-watch-…` session keys, a new conversation after 30 idle minutes, `Last-Event-ID` resumption, the stored outcome read for a minute of waiting, only a refusal (4xx but 404) ending it at once. A run left when the app was closed is picked up again when it opens (`Bitty.resume`). Never offer "always" for an approval; "this session" stays behind More; answered by tap, never by voice.
- **What Apple Watch can't do, it doesn't pretend to**: no background microphone, so no Listen all day, her name or Only my voice (those shared settings are never sent from here, so an Android watch's stay as they are); no assistant role for a button, so she opens from her app, the complication, Siri or the Action button (`TalkToBitty`). Hearing without the worker is the watch's own dictation (the chat's text field); speaking, `AVSpeechSynthesizer`, with the voice picked on the watch (kept there, not shared: an Android watch's voices aren't this one's).
- **Audio is made active off the main actor** (`Audio.activate`), with the microphone only while she listens: activating waits on the audio server, and on the main actor it froze her mid-answer.
- **Pause** stops the microphone and the voice whatever else is on, set here or in the console (`Bitty.apply`); anything new that listens or speaks checks `settings.paused`, and every wait before recording, sending what was heard or speaking checks for cancellation.
- **Each server is its own**: forgetting one stops what was under way and drops its settings, commands, items and run, and an answer from a server no longer paired is dropped (`Bitty.still`).
- **No address is built in**; HTTPS only, but a debug build may pair with `http://localhost` (a test server on the Mac running the simulator).

## Commands

```bash
cd BittyKit && swift test        # on a Mac with only the Command Line Tools, add
                                 # -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
xcodegen                         # after changing project.yml
xcodebuild -project Bitty.xcodeproj -scheme Bitty -destination 'generic/platform=watchOS Simulator' build
Simulator/run.sh                 # every flow on a simulator, about 15 minutes; CI doesn't run it
```
