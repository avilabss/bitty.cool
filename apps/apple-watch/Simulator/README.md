# The Apple Watch app, checked on a simulator

Runs the app on a watch simulator as a user would, tap by tap, against the real
Bitty server from this checkout. It's run by hand, before a release and after
changing the app or what the server tells it; CI runs only `BittyKit`'s tests.

```sh
./run.sh                                       # everything, 46 mm: about 15 minutes
./run.sh "Apple Watch SE 3 (40mm)"             # another size (xcrun simctl list devicetypes)
./run.sh "Apple Watch SE 3 (40mm)" -only-testing:BittyScenarios/Scenarios/test04Approval
```

Needs a Mac with what builds the app (Xcode with its watchOS platform,
[XcodeGen](https://github.com/yonaskolb/XcodeGen)) and
[uv](https://docs.astral.sh/uv/), for the server, and ports 8650-8655 and 8660
free. It makes a simulator of its own and deletes it when it ends, and works on
a copy of the app in `apps/apple-watch/build/simulator`, where the screenshots
and logs are left: look through the screenshots too, since a check can pass on
a screen that looks wrong. Two checks use the
Mac's sound: the watch's own voice speaks out loud, and the microphone is opened
for a few seconds. What it hears stays in the test, sent nowhere.

## What's in it

- `Scenarios/`: what a user does. Pairing, asking, approvals, Agents, Pause (on
  the watch and from the console), voice, follow-ups, the worker away, the line
  dropping, closing and opening again, commands, settings, forgetting, messages.
- `Inside/`: what no tap reaches, run inside the app. The notification
  extension's code on pushes the server sealed, the Siri intent, the clock and
  complication drawn, the speech detector, the watch's own voice.
- `standins.py`: stands in for the assistant, the worker, Home Assistant and
  Apple's push service, and does what a test can't: deliver a push, dim the
  screen, cut the line.
- `patch.py`: gives the copy what a simulator lacks (a push token, silent
  pushes, dimming, recorded speech for the microphone).

## What it can't show

Only a real watch does: Apple's push service itself, watchOS running the
notification extension, a real microphone, and opening Bitty from the
complication, Siri or the Action button.
