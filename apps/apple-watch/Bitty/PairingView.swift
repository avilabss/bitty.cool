import SwiftUI

/// Pairing: the user types their Bitty's address (opened for pairing in its
/// console), the watch shows a code to type there, and that's it. No address
/// is built in.
struct PairingView: View {
    @Environment(Bitty.self) private var bitty
    @State private var address = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                switch bitty.pairing {
                case .address, .failed:
                    Text("Pair me with your Bitty").font(.headline).multilineTextAlignment(.center)
                    Text("Open pairing in its console first, under Settings → Watches.")
                        .font(.footnote).foregroundStyle(Colours.faint).multilineTextAlignment(.center)
                    TextField("Its address", text: $address)
                        .textContentType(.URL)
                        .onSubmit { bitty.pair(address) }
                    if case .failed(let why) = bitty.pairing {
                        Text(why).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                case .asking:
                    ProgressView()
                    Text("Asking your Bitty…").font(.footnote)
                case .code(let code):
                    Text("Type this in the console").font(.footnote).foregroundStyle(Colours.faint)
                    Text(code).font(.system(.title, design: .monospaced)).foregroundStyle(Colours.cream)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    Button("Cancel") { bitty.cancelPairing() }.buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 4)
        }
    }
}
