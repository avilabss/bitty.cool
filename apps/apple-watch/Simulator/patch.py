"""Gives a copy of the app what the simulator lacks. Run by run.sh, in the copy.

A simulator has no push token to give, takes no silent push, can't dim its
screen, and its microphone is whatever the Mac hears. The copy gets a made-up
token, reads silent pushes and dimming from files in $BITTY_CHECK_DIR, which
standins.py writes, and plays a recording into the code that takes the
microphone's sound. The app in the repository has none of this.

Each change fails loudly when the code it replaces has moved: change it here too.
"""

from pathlib import Path


def swap(path: str, *changes: tuple[str, str]) -> None:
    text = Path(path).read_text()
    for old, new in changes:
        if old not in text:
            raise SystemExit(f"patch.py: {path} no longer has: {old.strip()}")
        text = text.replace(old, new, 1)
    Path(path).write_text(text)


swap(
    "Bitty/Bitty.swift",
    (
        "if allowed == true { WKApplication.shared().registerForRemoteNotifications() }",
        "_ = allowed; registered(token: Data(repeating: 7, count: 32))",
    ),
)

swap(
    "Bitty/BittyApp.swift",
    (
        "    @Environment(\\.scenePhase)",
        "    @State private var dimmed = false\n    @Environment(\\.scenePhase)",
    ),
    (
        "            RootView()\n",
        """            RootView()
                .environment(\\.isLuminanceReduced, dimmed)
                .task {
                    guard let dir = ProcessInfo.processInfo.environment["BITTY_CHECK_DIR"] else { return }
                    let nudge = URL(fileURLWithPath: dir + "/nudge.json")
                    while true {
                        dimmed = FileManager.default.fileExists(atPath: dir + "/dim")
                        if let data = try? Data(contentsOf: nudge), let push = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            try? FileManager.default.removeItem(at: nudge)
                            _ = await delegate.didReceiveRemoteNotification(push)
                        }
                        try? await Task.sleep(for: .milliseconds(300)) // the tests wait 2 s for it at least
                    }
                }
""",
    ),
)

# a test can only run an intent that returns a value
swap(
    "Bitty/Intents.swift",
    ("some IntentResult", "some IntentResult & ReturnsValue<Bool>"),
    ("return .result()", "return .result(value: true)"),
)

# the recording goes through the app's own tap, converter and capture
ears = Path("Bitty/Ears.swift").read_text()
START, END = (
    "            try await Audio.activate(listening: true)",
    "            // a call or another app can take",
)
CAPTURE = "            let capture = Capture(waitForSpeech: waitForSpeech)\n            self.capture = capture\n"
if START not in ears or END not in ears:
    raise SystemExit("patch.py: Bitty/Ears.swift opens the microphone somewhere else now")
microphone = ears[ears.index(START) : ears.index(END)]
if CAPTURE not in microphone:
    raise SystemExit("patch.py: Bitty/Ears.swift makes its Capture somewhere else now")
RECORDING = (
    CAPTURE
    + """            if let recording = ProcessInfo.processInfo.environment["BITTY_CHECK_AUDIO"] {
                let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Utterance.rate), channels: 1, interleaved: true)!
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: recording))
                let from = file.processingFormat
                let block = Self.tap(capture, AVAudioConverter(from: from, to: target)!, target)
                Task.detached {
                    // 4800 frames of 48 kHz: a tenth of a second, as fast as they'd be said
                    while true {
                        let part = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 4800)!
                        if (try? file.read(into: part, frameCount: 4800)) == nil || part.frameLength == 0 { break }
                        block(part, AVAudioTime(hostTime: 0))
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    // then a room for 20 s, longer than she waits for a word: not digital
                    // silence, which no microphone gives, but far below speech (0.1 and up)
                    for _ in 0..<200 {
                        let part = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 4800)!
                        part.frameLength = 4800
                        for i in 0..<4800 { part.floatChannelData![0][i] = Float.random(in: -0.002...0.002) }
                        block(part, AVAudioTime(hostTime: 0))
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            } else {
"""
)
Path("Bitty/Ears.swift").write_text(
    ears.replace(microphone, RECORDING + microphone.replace(CAPTURE, "") + "            }\n", 1)
)
swap("Bitty/Ears.swift", ("private final class Capture", "final class Capture"))

# the extensions' code, for the tests that run it inside the app
copies = Path("Simulator/Copies")
copies.mkdir(exist_ok=True)
for source in ("BittyNotifications/NotificationService.swift", "BittyWidgets/BittyWidgets.swift"):
    text = "@testable import Bitty\n" + Path(source).read_text()
    (copies / Path(source).name).write_text(text)
swap(
    "Simulator/Copies/BittyWidgets.swift",
    ("@main", ""),
    ("private struct Picture", "struct Picture"),
    ("Bundle.main", "Bundle(for: Inside.self)"),
)
