import BittyKit
import SwiftUI

/// Bitty's screens. Dimmed (Always On), her clock, over whatever was open: it's
/// still there, half-typed answers too, once the wrist is up. Not paired, pairing.
/// While the assistant waits for an OK, the approval. Otherwise pages,
/// swiped between: her face, filling the screen; the pages the user turned
/// on, in their order; and settings.
struct RootView: View {
    @Environment(Bitty.self) private var bitty
    @Environment(\.isLuminanceReduced) private var dimmed
    @State private var page = "face"
    @State private var settingsOpen: [SettingsPage.Screen] = []
    /// the pages as they were when one of Settings' screens opened: watchOS
    /// builds them all anew when they change, which would close the screen
    /// that's changing them
    @State private var held: [String]?

    private var pages: [String] { Pages.shown(bitty.settings.pages, connected: bitty.connected) }

    var body: some View {
        ZStack {
            screens.opacity(dimmed ? 0 : 1)
            if dimmed { AmbientClock() }
        }
        .onChange(of: bitty.home == nil) {
            // forgotten or paired: from her face again
            page = "face"
            settingsOpen = []
        }
        .onChange(of: settingsOpen.isEmpty) { held = settingsOpen.isEmpty ? nil : pages }
    }

    @ViewBuilder private var screens: some View {
        if bitty.home == nil {
            PairingView()
        } else if let approval = bitty.approval {
            // a new request starts afresh (More folded again)
            ApprovalView(approval: approval, run: bitty.approvalRun)
                .id(ApprovalView.Shown(run: bitty.approvalRun, request: approval.requestId, generation: approval.generation, description: approval.description))
        } else {
            TabView(selection: $page) {
                FacePage(open: { page = Pages.agents }).tag("face")
                ForEach(held ?? pages, id: \.self) { shown in
                    switch shown {
                    case Pages.chat: ChatPage().tag(shown)
                    case Pages.agents: AgentsPage().tag(shown)
                    default: EmptyView()
                    }
                }
                SettingsPage(open: $settingsOpen).tag("settings")
            }
            .tabViewStyle(.page)
            .onOpenURL { url in
                // the complication, or the Action button: her face
                page = url.host == "agents" ? Pages.agents : "face"
            }
            // her worker's ears aren't there: the watch's own take the
            // question, from whichever page she was asked on
            .sheet(isPresented: Binding(get: { bitty.dictating }, set: { bitty.dictating = $0 })) { Dictation() }
            .onChange(of: bitty.opening) {
                // a notification's item: its page
                if let opening = bitty.opening {
                    page = opening
                    bitty.opening = nil
                }
            }
        }
    }
}

/// Her face alone, filling the screen. While she's quiet and the agents wait
/// on the user, she asks for them, with how many under her eyes.
struct FacePage: View {
    @Environment(Bitty.self) private var bitty
    var open: () -> Void

    var body: some View {
        let waiting = bitty.settings.pages.contains(Pages.agents) ? bitty.waiting.items.count : 0
        let asking = waiting > 0 && !bitty.busy && bitty.caption.isEmpty
        let resting = bitty.settings.paused && bitty.mood == .idle ? Mood.sleepy : bitty.mood
        let caption = asking ? "Agents: \(waiting) waiting →" : (bitty.outdated && !bitty.busy ? "Update me: too old for your Bitty" : bitty.caption)
        ZStack(alignment: .top) {
            FaceView(mood: asking ? .asking : resting, then: asking ? nil : bitty.then)
            if !caption.isEmpty {
                GeometryReader { space in
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(Colours.cream)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        // the smallest watch fits "I didn't hear anything…" only a little smaller
                        .minimumScaleFactor(0.8)
                        .shadow(color: .black, radius: 3)
                        .frame(width: space.size.width * 0.8)
                        .position(x: space.size.width / 2, y: space.size.height * 0.84)
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { asking ? open() : bitty.tap() }
        .accessibilityLabel("Bitty, \(Self.doing(asking ? .asking : resting))")
        // the label stands for all of her: the words under her eyes too
        .accessibilityValue(caption)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityHint(bitty.busy ? "Stops her" : "Talks to her")
    }

    static func doing(_ mood: Mood) -> String {
        switch mood {
        case .listening: "listening"
        case .thinking: "thinking"
        case .speaking: "speaking"
        case .asking: "asking for you"
        case .offline: "can't reach home"
        case .surprised: "surprised"
        case .sleepy: "sleepy"
        case .happy, .love: "happy"
        case .idle: "resting"
        }
    }
}

/// The conversation as bubbles, newest at the bottom; talk or type below.
struct ChatPage: View {
    @Environment(Bitty.self) private var bitty
    @State private var typed = ""
    // each question sent: a new field, since watchOS's keeps showing what was
    // typed after `typed` is cleared
    @State private var sent = 0

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 6) {
                    Text("Chat").font(.headline)
                    if bitty.chat.isEmpty && bitty.replying.isEmpty {
                        Text("Nothing said yet.").foregroundStyle(Colours.faint)
                    }
                    ForEach(bitty.chat) { Bubble(line: $0) }
                    if !bitty.replying.isEmpty { Bubble(line: Line(mine: false, text: bitty.replying)) }
                    HStack {
                        Button { bitty.listen() } label: { Image(systemName: "mic.fill") }
                            .accessibilityLabel("Talk")
                        // the watch's own text input: dictation, Scribble or its keyboard
                        TextField("Type", text: $typed)
                            .onSubmit {
                                bitty.ask(typed)
                                typed = ""
                                sent += 1
                            }
                            .id(sent)
                    }
                    .disabled(bitty.busy)
                    .id("bottom")
                }
            }
            // the newest in view, as the page opens and as she answers
            .onAppear { scroll.scrollTo("bottom") }
            .onChange(of: bitty.chat.count) { scroll.scrollTo("bottom") }
            .onChange(of: bitty.replying) { scroll.scrollTo("bottom") }
        }
    }
}

/// The watch's own input (dictation, Scribble or its keyboard), opened for
/// a question when her worker's ears aren't there.
private struct Dictation: View {
    @Environment(Bitty.self) private var bitty
    @Environment(\.dismiss) private var dismiss
    @State private var said = ""
    @FocusState private var open: Bool

    var body: some View {
        TextField("Ask Bitty", text: $said)
            .focused($open)
            .onSubmit {
                bitty.ask(said)
                dismiss()
            }
            .onAppear { open = true }
    }
}

private struct Bubble: View {
    var line: Line

    var body: some View {
        HStack {
            if line.mine { Spacer(minLength: 20) }
            Text(line.text)
                .font(.footnote)
                .foregroundStyle(Colours.cream)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(line.mine ? Colours.mine : Colours.panel, in: RoundedRectangle(cornerRadius: 14))
            if !line.mine { Spacer(minLength: 20) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(line.mine ? "You" : "Bitty"): \(line.text)")
    }
}

/// What the assistant wants an OK for: answered by tap, never by voice;
/// never "always" from the watch, and "this session" behind More.
struct ApprovalView: View {
    @Environment(Bitty.self) private var bitty
    var approval: RunEvent.Approval
    var run: String?
    @State private var more = false

    /// Which request is up: a new one, even with the same id, is a new view.
    struct Shown: Hashable {
        var run: String?
        var request: String?
        var generation: Int?
        var description: String
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                FaceView(mood: .asking).frame(height: 60)
                Text("\(bitty.connected.assistantName) needs your OK").font(.headline).multilineTextAlignment(.center)
                Text(approval.description).multilineTextAlignment(.center)
                if !approval.command.isEmpty {
                    Text(approval.command)
                        .font(.system(.footnote, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Colours.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                // one answer at a time: the buttons wait while one is on its way
                Group {
                    if approval.offered.contains("once") { Button("Allow once") { bitty.approve(approval, run: run, "once") }.tint(Colours.violet) }
                    if approval.offered.contains("deny") { Button("Deny", role: .destructive) { bitty.approve(approval, run: run, "deny") } }
                    if approval.offered.contains("session") {
                        if more {
                            Button("Allow this session") { bitty.approve(approval, run: run, "session") }
                        } else {
                            Button("More") { more = true }.buttonStyle(.bordered)
                        }
                    }
                }
                .disabled(bitty.approving)
            }
        }
    }
}
