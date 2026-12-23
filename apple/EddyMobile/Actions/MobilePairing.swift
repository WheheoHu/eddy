import EddyKit
import SwiftUI

struct MobilePairingPrompt {
    let link: EddyPairingLink
    let profileID: String
    let canPairCurrent: Bool
    let canAdd: Bool

    init(link: EddyPairingLink, profileID: String, paired: Bool, singleDirectory: Bool, addOnly: Bool = false) {
        self.link = link
        self.profileID = profileID
        canPairCurrent = !paired && !addOnly
        canAdd = !singleDirectory
    }

    var title: String {
        if canPairCurrent { return "Pair with \(link.hostLabel)?" }
        if canAdd { return "Add and pair \(link.hostLabel)?" }
        return "Disconnect from the current server before pairing a different server."
    }

    var message: String {
        if canPairCurrent {
            return "\(link.serverURL)\n\nPairing this library shares its contents, reading activity and any connected FreshRSS account with this server."
        }
        if canAdd { return "\(link.serverURL)\n\nEddy will create a separate library for this server." }
        return link.serverURL
    }
}

/// Present in the current window or its Settings sheet. Both read the same
/// queued link and render the same choices, including after a cold launch.
struct MobilePairingPresentation: ViewModifier {
    @Environment(MobileLibrary.self) private var library
    var enabled = true

    func body(content: Content) -> some View {
        let prompt = enabled ? library.pairingPrompt : nil
        content
            .disabled(library.pairingInProgress)
            .overlay {
                if library.pairingInProgress {
                    ZStack {
                        Theme.scrim.ignoresSafeArea()
                        ProgressView("Pairing…")
                            .padding(24)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                    }
                }
            }
            .alert(prompt?.title ?? "", isPresented: Binding(
                get: { prompt != nil }, set: { if !$0 { library.dismissPairing() } }
            ), presenting: prompt) { prompt in
                if prompt.canPairCurrent {
                    Button("Pair This Library") { pair(prompt, newLibrary: false) }
                }
                if prompt.canAdd {
                    Button(prompt.canPairCurrent ? "Add as New Library" : "Add and Pair") {
                        pair(prompt, newLibrary: true)
                    }
                }
                if prompt.canPairCurrent || prompt.canAdd {
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { prompt in
                Text(prompt.message)
            }
            .alert("Server Pairing", isPresented: Binding(
                get: { enabled && library.pairingResult != nil },
                set: { if !$0 { library.pairingResult = nil } }
            )) {
                Button("OK") {}
            } message: {
                Text(library.pairingResult ?? "")
            }
    }

    private func pair(_ prompt: MobilePairingPrompt, newLibrary: Bool) {
        Task { await library.pair(prompt, newLibrary: newLibrary) }
    }
}
