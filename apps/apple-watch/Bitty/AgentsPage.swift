import BittyKit
import SwiftUI

/// What the user's coding agents (OpenChamber, Claude Code, Codex) wait on
/// them for: a stack, each headed with who asks and on which computer,
/// tapped open and gone once answered. "On the computer" decides nothing:
/// it's drawn neutral, never as an allow or a deny.
struct AgentsPage: View {
    @Environment(Bitty.self) private var bitty

    var body: some View {
        NavigationStack {
            List {
                if bitty.waiting.items.isEmpty {
                    Text(bitty.waiting.reachable == false ? "OpenChamber's computer is away." : "Nothing waits on you.")
                        .foregroundStyle(Colours.faint)
                }
                ForEach(bitty.waiting.items) { item in
                    NavigationLink(value: item.ref) {
                        VStack(alignment: .leading, spacing: 2) {
                            if !item.origin.isEmpty { Text(item.origin).font(.caption2).foregroundStyle(Colours.faint) }
                            Text(item.heading).font(.footnote).lineLimit(2)
                        }
                    }
                }
            }
            .navigationTitle("Agents")
            .navigationDestination(for: String.self) { ref in
                if let item = bitty.waiting.items.first(where: { $0.ref == ref }) { ItemView(item: item) }
            }
            .task { await bitty.refreshAgents() }
        }
    }
}

/// One item: its fields to fill in, and its buttons.
private struct ItemView: View {
    @Environment(Bitty.self) private var bitty
    @Environment(\.dismiss) private var dismiss
    var item: ChamberItem
    @State private var values: [String: ChamberValue] = [:]
    @State private var done: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !item.origin.isEmpty { Text(item.origin).font(.caption2).foregroundStyle(Colours.faint) }
                Text(item.heading).font(.headline)
                if !item.session.isEmpty { Text(item.session).font(.caption2).foregroundStyle(Colours.faint) }
                if !item.text.isEmpty {
                    Text(item.text).font(.footnote).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Colours.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                ForEach(item.fields, id: \.key) { field in FieldView(field: field, values: $values, oneTap: item.oneTap) { send("send") } }
                ForEach(item.actions.filter { !(item.oneTap && $0.id == "send") }, id: \.id) { action in
                    if action.neutral {
                        Button(action.label) { send(action.id) }.buttonStyle(.bordered)
                    } else {
                        Button(action.label, role: action.refuses ? .destructive : nil) { send(action.id) }
                    }
                }
                if let done { Text(done).font(.footnote).foregroundStyle(Colours.faint) }
            }
        }
    }

    private func send(_ action: String) {
        Task {
            done = await bitty.answer(item, action: action, values: values)
            if !bitty.waiting.items.contains(where: { $0.ref == item.ref }) { dismiss() }
        }
    }
}

/// A field: a choice's options (a tap answers a lone one), several to tick,
/// or something to type, masked for a secret, kept only in memory.
private struct FieldView: View {
    var field: ChamberItem.Field
    @Binding var values: [String: ChamberValue]
    var oneTap: Bool
    var answer: () -> Void
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !field.label.isEmpty, !(oneTap) { Text(field.label).font(.footnote) }
            switch field.type {
            case "choice", "multi":
                ForEach(field.options, id: \.value) { option in
                    Button {
                        pick(option.value)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(option.label)
                            if !option.description.isEmpty { Text(option.description).font(.caption2).foregroundStyle(Colours.faint) }
                        }
                    }
                    .tint(chosen(option.value) ? Colours.violet : nil)
                }
                if field.custom { typing }
            default:
                typing
            }
        }
    }

    @ViewBuilder private var typing: some View {
        if field.type == "secret" {
            SecureField(field.placeholder.isEmpty ? "Type it" : field.placeholder, text: $typed)
                .onSubmit { values[field.key] = .text(typed) }
        } else {
            TextField(field.placeholder.isEmpty ? "Type" : field.placeholder, text: $typed)
                .onSubmit { values[field.key] = .text(typed) }
        }
    }

    private func chosen(_ value: String) -> Bool {
        switch values[field.key] {
        case .text(let picked): picked == value
        case .choices(let picked): picked.contains(value)
        case nil: false
        }
    }

    private func pick(_ value: String) {
        if field.type == "multi" {
            var picked: [String] = []
            if case .choices(let now) = values[field.key] { picked = now }
            if let at = picked.firstIndex(of: value) { picked.remove(at: at) } else { picked.append(value) }
            values[field.key] = .choices(picked)
        } else {
            values[field.key] = .text(value)
            if oneTap { answer() }
        }
    }
}
