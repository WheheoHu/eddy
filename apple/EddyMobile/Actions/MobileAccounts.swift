import EddyKit
import SwiftUI

/// Shared by Settings and the two setup shortcuts in the reader. A reader
/// beside Settings on iPad stays mounted while the provider is edited.
struct MobileAIPage: View, Identifiable {
    let id: AiRoleView
    var pushed = false
    @Environment(MobileModel.self) private var store

    var body: some View {
        if pushed {
            settings
        } else {
            NavigationStack {
                settings
                    .navigationTitle(id == .translation ? "Translation" : "Summaries")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private var settings: some View {
        MobileAISettings(role: id, pushed: pushed) {
            store.aiSettingsChange = .init(role: id)
            store.changed()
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
    @Environment(\.dismiss) private var dismiss
    @Environment(MobileModel.self) private var store
    @Environment(MobileLibrary.self) private var library
    @AppStorage("app.appearance") private var appAppearance = MobileAppearance.system
    @AppStorage("reader.appearance") private var readerAppearance = ReaderAppearance.auto
    private var typography = ReaderTypographyPreferences()
    @State private var ai: AiSettingsView?
    @State private var cache: UInt64?
    @State private var confirmCache = false
    @State private var request = MobileSheetRequest()

    private var connection: String {
        let name = library.activeProfile.displayName
        guard let status = store.status, status.mode == .server else { return "\(name) · Local" }
        return "\(name) · \(MobileServerState(status).title)"
    }

    private var freshRSSStatus: String {
        if store.status?.offlineRefresh == true { return "Offline Refresh" }
        return store.status?.mode == .standalone || store.server?.account != nil ? "Connected" : "Set Up"
    }

    private func provider(_ role: AiRoleView) -> String {
        let local = role == .translation ? ai?.localTranslationEnabled : ai?.localSummaryEnabled
        let provider = role == .translation ? ai?.translationProvider : ai?.summaryProvider
        if local == true, let provider { return provider.model }
        return store.status?.mode == .server ? "Server" : "Not Set Up"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Accounts & Sync") {
                    link("Servers & Libraries", icon: "server.rack", color: .teal, detail: connection, subtitle: true) {
                        ServersAndLibrariesPage()
                    }
                    link("FreshRSS", icon: "dot.radiowaves.up.forward", color: .orange, detail: freshRSSStatus) {
                        FreshRSSPage()
                    }
                }
                Section("Reading") {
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
                    link("Reader Appearance", icon: "book.fill", color: .orange, detail: readerAppearance.title) {
                        ReaderAppearancePage(selection: $readerAppearance)
                    }
                    link("Typography", icon: "textformat.size", color: .blue,
                         detail: "\(Int(typography.style.size)) pt · \(typography.style.margin.label)") {
                        TypographySettings()
                    }
                    link("Full-Text Rules", icon: "doc.text.magnifyingglass", color: .teal) {
                        MobileRulesPage(kind: .fullText)
                    }
                }
                Section("AI") {
                    link("Translation", icon: "translate", color: .blue, detail: provider(.translation)) {
                        MobileAIPage(id: .translation, pushed: true)
                    }
                    link("Summaries", icon: "sparkles", color: .purple, detail: provider(.summary)) {
                        MobileAIPage(id: .summary, pushed: true)
                    }
                }
                Section("Storage & About") {
                    LabeledContent("Offline Cache", value: cache.map { ByteCountFormatter.string(
                        fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "Unavailable")
                    Button("Clear Cache", role: .destructive) { confirmCache = true }
                        .disabled(request.working != nil)
                    MobileRequestFeedback(request: request)
                    LabeledContent("App Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    LabeledContent("Core Version", value: EddyCore.version)
                    LabeledContent("Sync Protocol", value: "v\(coreProtocolVersion())")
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
            .onAppear {
                ai = try? store.engine?.aiSettings()
                measureCache()
            }
            .onChange(of: store.aiSettingsChange) { ai = try? store.engine?.aiSettings() }
            .confirmationDialog("Clear this library’s offline cache?", isPresented: $confirmCache, titleVisibility: .visible) {
                Button("Clear Cache", role: .destructive) {
                    request.run("Clearing cache…", failure: "Couldn’t clear the cache.") {
                        guard let engine = store.engine else { throw CancellationError() }
                        _ = try await Task.detached { try engine.clearCache() }.value
                        request.notice = "Cache cleared."
                        measureCache()
                    }
                }
            } message: {
                Text("Cached files may need to download again before you can read offline.")
            }
        }
        .presentationSizing(SettingsSizing())
        .modifier(MobilePairingPresentation())
        .interactiveDismissDisabled(library.pairingInProgress)
    }

    private func measureCache() {
        Task {
            guard let engine = store.engine else { return }
            cache = await Task.detached { try? engine.cacheUsage() }.value
        }
    }

    private func link<Page: View>(_ title: LocalizedStringKey, icon: String, color: Color, detail: String? = nil,
                                  subtitle: Bool = false,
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if subtitle, let detail {
                        Text(detail).font(.footnote).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if !subtitle, let detail {
                    Text(detail).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(minHeight: 34)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
        .accessibilityLabel(Text(title))
        .accessibilityValue(detail ?? "")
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

private struct ServersAndLibrariesPage: View {
    @Environment(MobileModel.self) private var store
    @Environment(MobileLibrary.self) private var library
    @State private var request = MobileSheetRequest()
    @State private var rename: EddyProfile?
    @State private var name = ""
    @State private var deleting: EddyProfile?
    @State private var confirmingSignOut = false
    @State private var unsent: UInt32?
    @State private var serverURL = ""
    @State private var pairingCode = ""
    @State private var scanning = false
    @State private var addingServer = false
    @State private var scannedLink: EddyPairingLink?

    private var paired: Bool { store.status?.mode == .server }

    var body: some View {
        List {
            Section("Profiles") {
                ForEach(library.profiles) { profile in
                    profileRow(profile)
                }
                if !library.profileStore.isSingleDirectoryOverride {
                    Button("Add Server / Library", systemImage: "plus.circle") {
                        request.run("Creating library…", failure: "Couldn’t add a library.") {
                            try await library.addProfileAndSwitch()
                        }
                    }
                    Button("Scan QR to Add Server", systemImage: "qrcode.viewfinder") {
                        addingServer = true
                        scanning = true
                    }
                    .accessibilityIdentifier("Servers.scanAdd")
                }
            }
            if paired, let status = store.status { serverDetails(status) }
            else { pairing }
            MobileRequestFeedback(request: request)
            Section {
                Button("Sign Out and Erase Library…", role: .destructive) { confirmingSignOut = true }
            } header: {
                Text("Danger Zone")
            } footer: {
                Text(library.profiles.count == 1
                     ? "Removes this library, accounts, API keys and website sign-ins on this device. Appearance settings are kept."
                     : "Removes this library, its accounts and API keys on this device. Other libraries and website sign-ins are kept.")
            }
        }
        .listStyle(.insetGrouped)
        .disabled(request.working != nil)
        .interactiveDismissDisabled(request.working != nil)
        .navigationBarBackButtonHidden(request.working != nil)
        .onDisappear { pairingCode = "" }
        .onChange(of: store.retryPairingURL, initial: true) { _, retry in
            guard let retry else { return }
            serverURL = retry
            pairingCode = ""
            store.retryPairingURL = nil
        }
        .fullScreenCover(isPresented: $scanning, onDismiss: {
            guard let link = scannedLink else { return }
            scannedLink = nil
            library.requestPairing(link, adding: addingServer)
        }) {
            MobileQRScannerSheet { scannedLink = $0 }
        }
        .alert("Rename Library", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
               presenting: rename) { profile in
            TextField("Library name", text: $name)
            Button("Rename") {
                do { try library.renameProfile(id: profile.id, name: name) }
                catch { request.problem = "Couldn’t rename this library." }
            }.disabled(name.mobileTrimmed.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this library?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { profile in
            Button("Delete Library", role: .destructive) {
                request.run("Deleting library…", failure: "Couldn’t remove this library. Try again.") {
                    try await library.removeInactiveProfile(id: profile.id)
                }
            }
        } message: { profile in
            Text("All local data and unsent changes in \(profile.displayName) will be lost. Synced data stays on the server.")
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
            let result = try await library.eraseActiveProfile(discardUnsent: discardUnsent)
            if !result.erased { unsent = result.unsent }
        }
    }

    private func profileRow(_ profile: EddyProfile) -> some View {
        let current = library.activeProfile.id == profile.id
        let status = current && paired ? store.status.map { " · " + MobileServerState($0).title } ?? "" : ""
        return Button {
            guard !current else { return }
            request.run("Switching libraries…", failure: "Couldn’t switch libraries.") {
                try await library.switchProfile(to: profile.id)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile.displayName).foregroundStyle(Theme.text1)
                    Text((profile.serverHost ?? (paired && current ? "Eddy Server" : "Local Library")) + status)
                        .font(.footnote).foregroundStyle(Theme.text2)
                }
                Spacer()
                if current { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(profile.displayName)
        .accessibilityAddTraits(current ? .isSelected : [])
        .swipeActions { profileActions(profile) }
        .contextMenu { profileActions(profile) }
    }

    @ViewBuilder private func profileActions(_ profile: EddyProfile) -> some View {
        if profile.id != library.activeProfile.id {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = profile }
        }
        Button("Rename", systemImage: "pencil") {
            name = profile.displayName
            rename = profile
        }
    }

    private func serverDetails(_ status: StatusView) -> some View {
        let state = MobileServerState(status)
        return Section {
            LabeledContent("Server Host", value: library.activeProfile.serverHost ?? "Unknown")
            LabeledContent("Status", value: state.title)
            if let detail = state.detail { Text(detail).mobileHint() }
            LabeledContent("Pending Uploads", value: status.pendingUploads.formatted())
            LabeledContent("Rejected Uploads", value: status.rejectedUploads.formatted())
            LabeledContent("Video Conversion", value: store.server.map { $0.videoCapable ? "Available" : "Unavailable" } ?? "Not Checked")
            CheckServerButton(request: request)
            Button("Disconnect from Server", role: .destructive) {
                request.run("Disconnecting…", failure: "Couldn’t disconnect. Unlock this device and try again.") {
                    try await store.disconnect()
                    pairingCode = ""
                }
            }
        } header: {
            Text("Current Connection")
        } footer: {
            Text("Disconnecting keeps your library on this device. You can pair again immediately.")
        }
    }

    private var pairing: some View {
        Section {
            Button("Scan QR Code", systemImage: "qrcode.viewfinder") {
                addingServer = false
                scanning = true
            }
            .accessibilityIdentifier("Servers.scanPair")
            TextField("Server URL", text: $serverURL)
                .keyboardType(.URL).textContentType(.URL)
            SecureField("Pairing Code", text: $pairingCode)
                .textContentType(.oneTimeCode).privacySensitive()
            Button("Pair and Sync", action: pair)
                .disabled(serverURL.mobileAddress == nil || pairingCode.mobileTrimmed.isEmpty)
        } header: {
            Text("Current Connection")
        } footer: {
            Text("Get a pairing code from your Eddy Server. Pairing syncs this library, reading activity and any connected FreshRSS account with that server.")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    private func pair() {
        guard let url = serverURL.mobileAddress else { return }
        let code = pairingCode.mobileTrimmed
        pairingCode = ""
        request.run("Pairing…", failure: "Pairing failed. Check the address, pairing code and FreshRSS account.") {
            _ = try await store.pair(url: url, code: code, device: UIDevice.current.model)
            request.notice = "Paired."
        }
    }
}

private struct CheckServerButton: View {
    @Environment(MobileModel.self) private var store
    let request: MobileSheetRequest

    var body: some View {
        Button("Check Server") {
            request.run("Checking server…", failure: "Couldn’t reach the server. Check your connection.") {
                try await store.checkServer()
            }
        }
    }
}

private struct FreshRSSPage: View {
    @Environment(MobileModel.self) private var store
    @State private var request = MobileSheetRequest()
    @State private var freshURL = ""
    @State private var username = ""
    @State private var password = ""
    private var status: StatusView? { store.status }
    private var paired: Bool { status?.mode == .server }
    private var server: ServerStatusView? { store.server }

    var body: some View {
        List {
            if paired && server == nil {
                Section {
                    CheckServerButton(request: request)
                } footer: {
                    Text("Check your Eddy Server to see its FreshRSS account and manage offline refresh.")
                }
            } else {
                freshRSS
            }
            MobileRequestFeedback(request: request)
        }
        .listStyle(.insetGrouped)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(request.working != nil)
        .interactiveDismissDisabled(request.working != nil)
        .navigationBarBackButtonHidden(request.working != nil)
        .onAppear {
            if let local = status?.account {
                freshURL = local.baseUrl
                username = local.username
            }
        }
        .onDisappear { password = "" }
    }

    private var freshRSS: some View {
        let known = server?.account
        let address = known?.baseUrl ?? freshURL
        let user = known?.username ?? username
        return Section {
            if let known {
                Text("\(known.username) · \(URL(string: known.baseUrl)?.host ?? "FreshRSS")")
                    .privacySensitive().font(.subheadline.weight(.medium))
            } else {
                if status?.mode == .standalone {
                    Text("Connected on this device").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ok)
                }
                TextField("FreshRSS URL", text: $freshURL)
                    .keyboardType(.URL).textContentType(.URL)
                TextField("Username", text: $username)
                    .textContentType(.username).privacySensitive()
            }
            SecureField("API password", text: $password)
                .textContentType(.password).privacySensitive()
            Button(known == nil ? "Connect and Refresh" : (status?.offlineRefresh == true ? "Update Password" : "Enable Offline Refresh")) {
                connect(address: address, username: user)
            }
            .disabled(address.mobileAddress == nil || user.mobileTrimmed.isEmpty || password.isEmpty)
        } header: {
            Text(paired ? "Offline Refresh" : "Account")
        } footer: {
            if paired {
                Text(known == nil ? "Connect FreshRSS to your Eddy Server and enable direct refresh when offline."
                     : "Use the API password to fetch articles directly when the server is offline.")
            } else {
                Text("Use the API password from FreshRSS settings. Eddy stores it in the device keychain.")
            }
        }
    }

    private func connect(address: String, username: String) {
        guard let url = address.mobileAddress else { return }
        let user = username.mobileTrimmed
        let secret = password
        let configureServer = paired && server?.account == nil
        password = ""
        request.run("Connecting FreshRSS…", failure: "Couldn’t connect to FreshRSS. Check the address, username and API password.") {
            guard let engine = store.engine else { throw CancellationError() }
            defer { store.refreshStatus() }
            if configureServer {
                try await engine.configureServerFreshrss(url: url, username: user, password: secret)
                try await store.checkServer()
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
