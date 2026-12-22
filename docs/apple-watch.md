# Bitty on an Apple Watch

Bitty's Apple Watch app is the same assistant as the Android one, for
watchOS 10 or newer: her face, talking and typing, the chat, approvals, what
your coding agents wait on, commands and messages. There's no App Store
listing: you build it in Xcode and sign it with your own Apple Developer
account, and your server sends it messages with that account's push key.

**New, and not yet run on a real Apple Watch.** It has been built and run on
the watchOS simulator against a real server, with stand-ins for the
assistant, the worker and Apple's push service: talking, approvals, Agents,
commands, settings, messages, and the network coming and going, on the 46 and
49 mm screens, and the main screens on 40, 42 and 44 mm. What a simulator
can't show:

- how well she hears you through a wrist's microphone;
- Apple's push service itself, and the notification extension, which opens a
  message while the app is closed. If it fails, the notification only says
  "Bitty has a message for you", and the message is in the chat when you open
  her;
- opening her from the complication, Siri or the Action button.

Expect rough edges; an issue with what you find helps.

What it can't do, because watchOS doesn't let an app do it: listen all day,
answer to her name, or tell your voice from others' (all three need the
microphone in the background). She opens from her app, her complication, Siri
("Talk to Bitty") or, on an Apple Watch Ultra, the Action button.

## What you need

- Bitty's server installed ([install.md](install.md)).
- A Mac with Xcode 26 or newer and its watchOS platform.
- A paid Apple Developer account: a free one can't use push notifications,
  and its builds stop opening after seven days.
- The Apple Watch, paired with an iPhone signed in to that account (Xcode
  installs to the watch through it).

## 1. Your identifiers

In your Apple Developer account, under **Certificates, Identifiers &
Profiles**:

1. **Keys → +**: name it Bitty, tick **Apple Push Notifications service
   (APNs)**, and download the `.p8` (it downloads once). Note its **Key ID**,
   and your **Team ID** (top right, or under Membership).
2. Pick a bundle id of your own, such as `com.yourname.bitty`. Xcode makes
   the identifiers for it (and its `.notifications` and `.widgets` extensions),
   the App Group `group.<bundle id>` and the push capability when it first
   signs the app.

## 2. Build and install

```sh
cd apps/apple-watch
cp Config/Local.xcconfig.example Config/Local.xcconfig   # your team id and bundle id
open Bitty.xcodeproj
```

In Xcode, pick the **Bitty** scheme and your watch, and **Run**. The first
build signs everything for your team. A build run from Xcode gets push tokens
from Apple's sandbox; an archive (**Product → Archive**, for TestFlight or ad
hoc) gets production ones. The app tells the server which, so either works,
as long as the scheme's Run stays in Debug: a Release build run from Xcode
would tell the server production while holding a sandbox token, and Apple
would refuse its messages.

## 3. Let the server push to it

Put the `.p8` in `deploy/data/server/secrets/` and set, in `deploy/.env`:

```sh
BITTY_APNS_KEY_FILE=/data/secrets/apns_key.p8
BITTY_APNS_KEY_ID=ABCDE12345
BITTY_APNS_TEAM_ID=FGHIJ67890
BITTY_APNS_TOPIC=com.yourname.bitty    # the bundle id in Local.xcconfig
```

Then `docker compose up -d` and `docker compose exec server bitty-server
doctor`: **APNs** says `ok`. Messages go through Apple's push service sealed
for your watch alone, as Web Push carries them to an Android watch: Apple
sees when, and roughly how big, never what's said. The watch opens each one
itself. Apple keeps only the newest push while the watch is away, so the
server keeps your watch's messages (its newest 20) in memory until they
expire, a day, and the watch fetches any it missed when Bitty opens. The
server pushes only to the app `BITTY_APNS_TOPIC` names, whatever a watch
registers.

A setting changed in the console, Pause among them, reaches an open Bitty by
a silent push, and Apple allows few of those: the server sends one every 20
minutes at most, and a change made sooner waits until you open her. To quiet her at once, tap her face or switch Pause on the
watch itself. Opening Bitty always fetches the settings.

## 4. Pair it

As any watch ([install.md](install.md#5-pair-the-watch)): open pairing in the
console, open Bitty on the watch, type your Bitty's address, and type the
code the watch shows into the console. She asks for the microphone and for
notifications the first time she needs them.

## Hearing and speaking

With the worker ([worker.md](worker.md)), she hears and speaks with it, as on
any watch. Without it, she hears through the watch's own dictation (the chat
page's text field, which offers dictation, Scribble or the keyboard) and
speaks with the watch's own voice, picked in **Settings → Languages &
voices** on the watch.
