import EddyKit
import SwiftUI

/// Shared by Settings and the two setup shortcuts in the reader. A reader
/// beside Settings on iPad stays mounted while the provider is edited.
struct MobileAIPage: View, Identifiable {
    let id: AiRoleView
    var pushed = false
    @Environment(MobileModel.self) private var store

    var body: some View {
        if let engine = store.engine {
            MobileAISettings(engine: engine, role: id, pushed: pushed) {
                store.aiSettingsChange = .init(role: id)
                store.changed()
            }
        }
    }
}

struct MobileServerState {
    let title: String
    let detail: String?
    let connected: Bool

    init(_ status: StatusView) {
        connected = status.serverOnline && status.syncBlock == nil
        switch status.syncBlock {
        case .upgradePending(let message):
            title = "Sync Paused — Waiting for Other Devices to Upgrade"
            detail = message
        case .upgradeRequired(let message):
            title = "Update Required"
            detail = message
        case .revoked(let message):
            title = "Device Removed"
            detail = "\(message) Disconnect and re-pair with a new pairing code."
        case .offline(let message):
            title = "Offline"
            detail = message
        case nil:
            title = connected ? "Connected" : "Offline"
            detail = nil
        }
    }
}

struct MobileAccounts: View {
    let engine: EddyEngine
    let status: StatusView?
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("app.appearance") private var appAppearance = MobileAppearance.system
    @AppStorage("reader.appearance") private var readerAppearance = ReaderAppearance.auto
    @State private var providers: [AiRoleView: String] = [:]
    @Environment(MobileModel.self) private var store
    @State private var server: ServerStatusView?

    private var current: StatusView? { store.status ?? status }
    private var paired: Bool { current.map { $0.mode == .server } ?? (server != nil) }

    var body: some View {
        NavigationStack {
            List {
                Section("Appearance") {
                    link("App Appearance", icon: "circle.lefthalf.filled", color: .indigo,
                         detail: appAppearance.rawValue.capitalized) {
                        List {
                            Section {
                                AppearanceChoices(selection: $appAppearance) { $0.rawValue.capitalized }
                            } footer: {
                                Text("System follows the appearance of this device.")
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                }
                Section("Reading") {
                    link("Reader Appearance", icon: "book.fill", color: .orange,
                         detail: readerAppearance.title) {
                        ReaderAppearancePage(selection: $readerAppearance)
                    }
                    link("Typography", icon: "textformat.size", color: .blue) {
                        TypographySettings()
                    }
                    link("Full Text Rules", icon: "doc.text.magnifyingglass", color: .teal) {
                        MobileRulesPage(kind: .fullText)
                    }
                }
                Section("AI") {
                    link("Translation", icon: "translate", color: .blue, detail: providers[.translation] ?? "Set Up") {
                        MobileAIPage(id: .translation, pushed: true)
                    }
                    link("Translation Rules", icon: "list.bullet.rectangle", color: .indigo) {
                        MobileRulesPage(kind: .translation)
                    }
                    link("Summaries", icon: "sparkles", color: .purple, detail: providers[.summary] ?? "Set Up") {
                        MobileAIPage(id: .summary, pushed: true)
                    }
                }
                Section("Accounts & Sync") {
                    link("Eddy Server", icon: "server.rack", color: .teal,
                         detail: paired ? current.map { MobileServerState($0).title } : "Pair") {
                        account(.server)
                    }
                    link("FreshRSS", icon: "dot.radiowaves.up.forward", color: .orange,
                         detail: freshRSSStatus) {
                        account(.freshRSS)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(10)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .paneBar(edge: .bottom) {
                HStack {
                    Button("Close") { dismiss() }.paneAction()
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .onAppear(perform: refreshProviders)
            .onChange(of: current?.mode) { if !paired { server = nil } }
        }
        .presentationSizing(SettingsSizing())
    }

    private var freshRSSStatus: String? {
        if current?.mode == .standalone || server?.account != nil || current?.offlineRefresh == true {
            return "Connected"
        }
        return paired && server == nil ? nil : "Set Up"
    }

    private func link<Page: View>(_ title: LocalizedStringKey, icon: String, color: Color, detail: String? = nil,
                                  @ViewBuilder destination: () -> Page) -> some View {
        NavigationLink {
            destination()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).layoutPriority(1)
                Spacer(minLength: 0)
                if let detail {
                    Text(detail).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(minHeight: 34)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
        .accessibilityLabel(Text(title))
        .accessibilityValue(detail ?? "")
    }

    private func account(_ page: AccountEditor.Page) -> some View {
        AccountEditor(page: page, engine: engine, initialStatus: current, server: $server, reload: changed)
    }

    private func refreshProviders() {
        guard let snapshot = try? engine.aiSettingsSnapshot() else { return }
        providers[.translation] = snapshot.settings.translationProvider.map {
            snapshot.hasTranslationKey ? $0.model : "Add Key"
        }
        providers[.summary] = snapshot.settings.summaryProvider.map {
            snapshot.hasSummaryKey ? $0.model : "Add Key"
        }
    }
}

/// Keep the form width on iPad, with room for the last account row above Close.
private struct SettingsSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        var size = FormPresentationSizing.form.proposedSize(for: root, context: context)
        size.height = max(760, size.height ?? 0)
        return size
    }
}

private struct ReaderAppearancePage: View {
    @Binding var selection: ReaderAppearance
    @Environment(\.colorScheme) private var appScheme
    private var preferences = ReaderTypographyPreferences()

    var body: some View {
        List {
            Section("Preview") {
                TypographySample(style: preferences.style, appearance: selection, appScheme: appScheme)
                    .frame(height: 164)
                    .listRowInsets(EdgeInsets())
            }
            Section {
                AppearanceChoices(selection: $selection) { $0.title }
            } footer: {
                Text("Auto follows the app’s appearance. Comfort pairs reddish-brown text with warm paper that dims in Dark Mode.")
            }
        }
        .listStyle(.insetGrouped)
    }
}

private struct AppearanceChoices<Mode: CaseIterable & Hashable>: View {
    @Binding var selection: Mode
    let title: (Mode) -> String

    var body: some View {
        ForEach(Array(Mode.allCases), id: \.self) { mode in
            Button {
                selection = mode
            } label: {
                HStack {
                    Text(title(mode)).foregroundStyle(Theme.text1)
                    Spacer()
                    if mode == selection {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                    }
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(title(mode))
            .accessibilityAddTraits(mode == selection ? .isSelected : [])
        }
    }
}

/// Keep pairing codes and passwords local to the page that asks for them.
private struct AccountEditor: View {
    enum Page { case server, freshRSS }

    let page: Page
    let engine: EddyEngine
    let initialStatus: StatusView?
    @Binding var server: ServerStatusView?
    let reload: () -> Void
    @Environment(MobileModel.self) private var store
    @State private var confirmingSignOut = false
    @State private var unsent: UInt32?

    @State private var request = MobileSheetRequest()
    @State private var serverURL = ""
    @State private var pairingCode = ""
    @State private var freshURL = ""
    @State private var username = ""
    @State private var password = ""

    // The navigation destination can outlive the row that pushed it.
    private var status: StatusView? { store.status ?? initialStatus }
    private var paired: Bool { status.map { $0.mode == .server } ?? (server != nil) }

    var body: some View {
        MobileActionPage(title: page == .server ? "Eddy Server" : "FreshRSS", request: request, pushed: true) {
            if page == .server {
                if paired { serverDetails } else { pairing }
                Divider()
                Button("Sign Out and Erase Data…", role: .destructive) { confirmingSignOut = true }
                Text("Removes this device’s library, accounts, API keys and website sign-ins. Appearance settings are kept.")
                    .mobileHint()
            } else if paired && server == nil {
                Text("Check your Eddy server to see its FreshRSS account and manage offline refresh.").mobileHint()
            } else {
                freshRSS
            }
        } controls: {
            if paired && (page == .server || server == nil) {
                Button("Check Server", action: checkServer).paneAction(prominent: true)
            }
        }
        .onAppear {
            if let local = status?.account {
                freshURL = local.baseUrl
                username = local.username
            }
        }
        .onDisappear {
            pairingCode = ""
            password = ""
        }
        .confirmationDialog("Sign out and erase this device’s library?", isPresented: $confirmingSignOut,
                            titleVisibility: .visible) {
            Button("Sign Out and Erase", role: .destructive) { signOut(discardUnsent: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(paired ? "Synced data stays on the server. Eddy will try to upload pending changes first."
                 : "Saved pages, books, highlights, tags and reading progress on this device will be lost.")
        }
        .confirmationDialog("Erase unsent changes?", isPresented: Binding(
            get: { unsent != nil }, set: { if !$0 { unsent = nil } }
        ), titleVisibility: .visible) {
            Button("Erase Anyway", role: .destructive) { signOut(discardUnsent: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(unsent ?? 0) changes could not be sent. Erasing now loses them. Nothing has been removed yet.")
        }
    }

    private func signOut(discardUnsent: Bool) {
        request.run("Signing out…", failure: "Couldn’t sign out. Please try again.") {
            let result = try await store.signOut(discardUnsent: discardUnsent)
            if !result.erased { unsent = result.unsent }
        }
    }

    @ViewBuilder private var serverDetails: some View {
        if let url = server?.url, let host = URL(string: url)?.host {
            Text(host).font(.subheadline.weight(.medium))
        }
        if let current = status {
            let state = MobileServerState(current)
            Text(state.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(state.connected ? Theme.ok : Theme.text2)
            if let detail = state.detail { Text(detail).mobileHint() }
            if current.pendingUploads > 0 {
                Text("\(current.pendingUploads) changes waiting to upload").mobileHint()
            }
            if current.rejectedUploads > 0 {
                Text("\(current.rejectedUploads) changes were refused by the server.").mobileHint()
            }
        }
        if let server {
            Text(server.videoCapable ? "Video conversion is available." : "Video conversion is unavailable.").mobileHint()
        } else {
            Text("Check the server to see its FreshRSS account and video conversion settings.").mobileHint()
        }
        Button("Disconnect from Server", role: .destructive) {
            request.run("Disconnecting…", failure: "Couldn’t disconnect. Unlock this device and try again.") {
                try await store.disconnect()
                server = nil
                pairingCode = ""
                reload()
            }
        }
        Text("Disconnecting keeps your library on this device. You can pair again immediately.").mobileHint()
    }

    @ViewBuilder private var pairing: some View {
        TextField("Eddy server URL", text: $serverURL)
            .keyboardType(.URL).textContentType(.URL).mobileInput()
        SecureField("Pairing code", text: $pairingCode)
            .textContentType(.oneTimeCode).privacySensitive().mobileInput()
        Text("Get a pairing code from your eddy-server. Pairing syncs your library and reading activity and shares any connected FreshRSS account with that server.")
            .mobileHint()
        Button("Pair and Sync", action: pair)
            .paneAction(prominent: true)
            .disabled(serverURL.mobileAddress == nil || pairingCode.mobileTrimmed.isEmpty)
    }

    private var freshRSS: some View {
        let known = server?.account
        let address = known?.baseUrl ?? freshURL
        let user = known?.username ?? username
        return VStack(alignment: .leading, spacing: 12) {
            if let known {
                Text("\(known.username) · \(URL(string: known.baseUrl)?.host ?? "FreshRSS")")
                    .privacySensitive().font(.subheadline.weight(.medium))
            } else {
                if status?.mode == .standalone {
                    Text("Connected on this device").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ok)
                }
                TextField("FreshRSS URL", text: $freshURL)
                    .keyboardType(.URL).textContentType(.URL).mobileInput()
                TextField("Username", text: $username)
                    .textContentType(.username).privacySensitive().mobileInput()
            }
            SecureField("API password", text: $password)
                .textContentType(.password).privacySensitive().mobileInput()
            if paired {
                if known == nil {
                    Text("Connect this account to eddy-server and keep its API password in the device keychain for offline refresh.").mobileHint()
                } else {
                    Text(status?.offlineRefresh == true
                         ? "This device can already fetch new articles directly when the server is offline."
                         : "Enter the API password for this account to fetch new articles directly when the server is offline.")
                        .mobileHint()
                }
            } else {
                Text("Use the API password from FreshRSS settings. Eddy stores it in the device keychain.").mobileHint()
            }
            Button(known == nil ? "Connect and Refresh" : (status?.offlineRefresh == true ? "Update Password" : "Enable Offline Refresh")) {
                connect(address: address, username: user)
            }
            .paneAction(prominent: true)
            .disabled(address.mobileAddress == nil || user.mobileTrimmed.isEmpty || password.isEmpty)
        }
    }

    private func pair() {
        guard let url = serverURL.mobileAddress else { return }
        let code = pairingCode.mobileTrimmed
        pairingCode = ""
        password = ""
        request.run("Pairing…", failure: "Pairing failed. Check the address, pairing code and FreshRSS account.") {
            server = try await store.pair(url: url, code: code, device: UIDevice.current.model)
            reload()
            request.notice = "Paired."
        }
    }

    private func checkServer() {
        request.run("Checking server…", failure: "Couldn’t reach the server. Check your connection.") {
            defer { store.refreshStatus(); reload() }
            password = ""
            server = try await engine.serverStatus()
        }
    }

    private func connect(address: String, username: String) {
        guard let url = address.mobileAddress else { return }
        let user = username.mobileTrimmed
        let secret = password
        let configureServer = paired && server?.account == nil
        password = ""
        request.run("Connecting FreshRSS…", failure: "Couldn’t connect to FreshRSS. Check the address, username and API password.") {
            defer { store.refreshStatus(); reload() }
            if configureServer {
                try await engine.configureServerFreshrss(url: url, username: user, password: secret)
                server = try await engine.serverStatus()
            }
            do {
                _ = try await engine.configureFreshrss(url: url, username: user, password: secret)
            } catch {
                guard configureServer else { throw error }
                request.notice = "FreshRSS is connected on the server. Offline refresh could not be enabled on this device."
                return
            }
            if !paired {
                do {
                    _ = try await engine.refresh()
                } catch {
                    request.notice = "Connected. Refresh your feeds again when the network is available."
                    return
                }
            }
            request.notice = paired ? "Offline refresh is enabled." : "FreshRSS is connected."
        }
    }
}
