import AVFoundation
import BittyKit
import SwiftUI

/// Settings, as a phone's: one short list, each row saying where it stands
/// and opening its own screen; but Pause, first, a switch on the list itself,
/// so going private is one tap. The console's Settings has the same sections.
struct SettingsPage: View {
    /// The screens its rows open.
    enum Screen: Hashable {
        case conversation, languages, pages, commands, connection
    }

    @Environment(Bitty.self) private var bitty
    /// kept by RootView: it's asked for an OK, or changes the pages, around it
    @Binding var open: [Screen]

    var body: some View {
        let settings = bitty.settings
        NavigationStack(path: $open) {
            List {
                Toggle(isOn: flag("paused", settings.paused)) {
                    VStack(alignment: .leading) {
                        Text("Pause")
                        Text(settings.paused ? "Not listening or speaking" : "Mic and voice off, settings kept")
                            .font(.caption2).foregroundStyle(Colours.faint)
                    }
                }
                row("Conversation", [settings.speak ? "Replies spoken" : nil, settings.followUps ? "follow-ups" : nil]
                    .compactMap { $0 }.joined(separator: ", "), or: "Replies shown only", opens: .conversation)
                row("Languages & voices", ["English", Languages.of(settings.secondLanguage)?.name].compactMap { $0 }
                    .joined(separator: " and "), or: "English", opens: .languages)
                row("Pages", Pages.shown(settings.pages, connected: bitty.connected).map(Pages.name).joined(separator: ", "),
                    or: "Her face only", opens: .pages)
                row("Commands", bitty.known.proposals.isEmpty ? "Made instant" : "\(bitty.known.proposals.count) to approve",
                    or: "", opens: .commands)
                row("Watch & server", bitty.home?.url.host() ?? "", or: "", opens: .connection)
            }
            .navigationTitle("Settings")
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .conversation: ConversationSettings()
                case .languages: LanguageSettings()
                case .pages: PagesSettings()
                case .commands: CommandsSettings()
                case .connection: ConnectionSettings()
                }
            }
        }
    }

    private func flag(_ name: String, _ on: Bool) -> Binding<Bool> {
        Binding(get: { on }, set: { bitty.set(name, .flag($0)) })
    }

    private func row(_ title: String, _ state: String, or empty: String, opens screen: Screen) -> some View {
        NavigationLink(value: screen) {
            VStack(alignment: .leading) {
                Text(title)
                Text(state.isEmpty ? empty : state).font(.caption2).foregroundStyle(Colours.faint).lineLimit(1)
            }
        }
    }
}

private struct ConversationSettings: View {
    @Environment(Bitty.self) private var bitty

    var body: some View {
        List {
            Toggle("Speak replies", isOn: Binding(get: { bitty.settings.speak }, set: { bitty.set("speak", .flag($0)) }))
            // a follow-up goes only to the assistant
            if bitty.connected.hasAssistant {
                Toggle(isOn: Binding(get: { bitty.settings.followUps }, set: { bitty.set("follow_ups", .flag($0)) })) {
                    VStack(alignment: .leading) {
                        Text("Follow-ups")
                        Text("Listens again after answers, while she's on screen").font(.caption2).foregroundStyle(Colours.faint)
                    }
                }
            }
            Button("Clear chat") { bitty.clearChat() }.disabled(bitty.chat.isEmpty && !bitty.chatUnreadable)
        }
        .navigationTitle("Conversation")
    }
}

private struct LanguageSettings: View {
    @Environment(Bitty.self) private var bitty

    var body: some View {
        let second = Languages.of(bitty.settings.secondLanguage)
        let worker = bitty.connected.worker && bitty.settings.speaking == WatchSettings.worker
        List {
            Picker("Second language", selection: Binding(
                get: { bitty.settings.secondLanguage ?? "" },
                set: { bitty.set("second_language", .text($0.isEmpty ? nil : $0)) }
            )) {
                Text("None").tag("")
                ForEach(Languages.second, id: \.code) { Text($0.name).tag($0.code) }
            }
            Text(second.map { "She answers in the one you speak: English, \($0.name) or the two mixed." }
                ?? "Add one you speak to her too, and she answers in it.")
                .font(.caption2).foregroundStyle(Colours.faint)
            ForEach(["en"] + (second.map { [$0.code] } ?? []), id: \.self) { language in
                Section(Languages.of(language)?.name ?? "English") {
                    if worker {
                        NavigationLink("Voice") {
                            WorkerVoices(language: language, setting: language == "en" ? "worker_voice" : "worker_voice_second")
                        }
                    }
                    NavigationLink(worker ? "Watch voice" : "Voice") { WatchVoices(language: language) }
                }
            }
        }
        .navigationTitle("Languages & voices")
    }
}

/// The worker's voices in a language, from the server.
private struct WorkerVoices: View {
    @Environment(Bitty.self) private var bitty
    var language: String
    var setting: String
    @State private var voices: [(id: String, name: String, about: String)] = []

    var body: some View {
        let current = setting == "worker_voice" ? bitty.settings.workerVoice : bitty.settings.workerVoiceSecond
        List(voices, id: \.id) { voice in
            Button {
                bitty.set(setting, .text(voice.id))
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(voice.name)
                        if !voice.about.isEmpty { Text(voice.about).font(.caption2).foregroundStyle(Colours.faint) }
                    }
                    if voice.id == current { Spacer(); Image(systemName: "checkmark") }
                }
            }
        }
        .task {
            guard let home = bitty.home else { return }
            voices = (try? await bitty.server.voices(home, language: language)) ?? []
        }
        .navigationTitle("Voice")
    }
}

/// The watch's own voices for a language: kept on the watch, not shared,
/// as an Android watch's voices aren't this one's.
private struct WatchVoices: View {
    var language: String
    @AppStorage private var picked: String

    init(language: String) {
        self.language = language
        _picked = AppStorage(wrappedValue: "", "watchVoice.\(language)")
    }

    var body: some View {
        List {
            Button { picked = "" } label: { choice("The default", on: picked.isEmpty) }
            ForEach(Voice.voices(for: language), id: \.identifier) { voice in
                Button { picked = voice.identifier } label: { choice(voice.name, on: picked == voice.identifier) }
            }
        }
        .navigationTitle("Watch voice")
    }

    private func choice(_ name: String, on: Bool) -> some View {
        HStack {
            Text(name)
            if on { Spacer(); Image(systemName: "checkmark") }
        }
    }
}

private struct PagesSettings: View {
    @Environment(Bitty.self) private var bitty

    var body: some View {
        let order = bitty.settings.pages
        List {
            ForEach(Pages.rows(order), id: \.page) { row in
                let there = row.page != Pages.agents || bitty.connected.agents
                Toggle(isOn: Binding(get: { row.on }, set: { bitty.set("pages", .list(Pages.turned(order, page: row.page, on: $0))) })) {
                    VStack(alignment: .leading) {
                        Text(Pages.name(row.page))
                        if !there { Text("Not connected").font(.caption2).foregroundStyle(Colours.faint) }
                    }
                }
                if row.on, order.filter({ Pages.all.map(\.key).contains($0) }).first != row.page {
                    Button("Move \(Pages.name(row.page)) earlier") { bitty.set("pages", .list(Pages.earlier(order, page: row.page))) }
                }
            }
            Text("Her face is always first, Settings last.").font(.caption2).foregroundStyle(Colours.faint)
        }
        .navigationTitle("Pages")
    }
}

/// Bitty's own commands: what each runs, shown in full, to approve or turn
/// down; approved ones switched off or on. Nothing of hers runs until it's
/// approved here.
private struct CommandsSettings: View {
    @Environment(Bitty.self) private var bitty

    var body: some View {
        List {
            ForEach(bitty.known.proposals) { proposed in
                // each button a row of its own: a tap on a row presses every
                // button in it
                Section("To approve") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(proposed.description)
                        Text(proposed.saidAs.map { "“\($0)”" }.joined(separator: ", ")).font(.caption2).foregroundStyle(Colours.faint)
                        Text(proposed.command).font(.system(.caption2, design: .monospaced))
                    }
                    Button("Approve") { Task { await bitty.approveCommand(proposed.id) } }.foregroundStyle(Colours.violet)
                    Button("Turn down", role: .destructive) { Task { await bitty.removeCommand(proposed.id) } }
                }
            }
            Section("Bitty's") {
                ForEach(bitty.known.approved) { command in
                    Toggle(isOn: Binding(get: { command.enabled }, set: { on in Task { await bitty.enableCommand(command.id, on: on) } })) {
                        VStack(alignment: .leading) {
                            Text(command.description)
                            Text(command.command).font(.system(.caption2, design: .monospaced)).foregroundStyle(Colours.faint)
                        }
                    }
                }
                if bitty.known.approved.isEmpty { Text("None yet.").foregroundStyle(Colours.faint) }
            }
        }
        .task { await bitty.refreshCommands() }
        .navigationTitle("Commands")
    }
}

private struct ConnectionSettings: View {
    @Environment(Bitty.self) private var bitty
    @State private var forgetting = false

    var body: some View {
        List {
            if bitty.connected.worker {
                Section("Worker") {
                    Toggle("Hear with it", isOn: place("hearing", bitty.settings.hearing))
                    Toggle("Speak with it", isOn: place("speaking", bitty.settings.speaking))
                }
            }
            Section("Paired with") {
                Button(bitty.home?.url.host() ?? "") { forgetting = true }
                Text(bitty.outdated ? "Update this app" : "Tap to forget it and pair again").font(.caption2).foregroundStyle(Colours.faint)
            }
            Section("This app") {
                NavigationLink("Notices") { Notices() }
            }
        }
        .confirmationDialog("Forget \(bitty.home?.url.host() ?? "this server")?", isPresented: $forgetting) {
            Button("Forget", role: .destructive) { bitty.unpair() }
        }
        .navigationTitle("Watch & server")
    }

    private func place(_ name: String, _ now: String) -> Binding<Bool> {
        Binding(get: { now == WatchSettings.worker }, set: { bitty.set(name, .text($0 ? WatchSettings.worker : WatchSettings.watch)) })
    }
}

/// What the app ships that isn't its own, with its licence.
private struct Notices: View {
    var body: some View {
        ScrollView {
            Text("""
            Bitty's watch app is open source (MIT). Her face and colours are drawn by bitty.cool's packages/face. \
            It uses only Apple's own frameworks.
            """)
            .font(.footnote)
        }
        .navigationTitle("Notices")
    }
}
