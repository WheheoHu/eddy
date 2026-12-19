import EddyKit
import SwiftUI

/// Shared by Settings and the two setup shortcuts in the reader. A reader
/// beside Settings on iPad stays mounted while the provider is edited.
struct MobileAIPage: View, Identifiable {
    let id: AiRoleView
    @Environment(MobileModel.self) private var store

    var body: some View {
        MobileAISettings(engine: store.engine, role: id) {
            store.aiSettingsChange = .init(role: id)
            store.changed()
        }
    }
}

struct MobileAccounts: View {
    let engine: EddyEngine
    let status: StatusView?
    let changed: () -> Void

    @State private var request = MobileSheetRequest()
    @State private var latest: StatusView?
    @State private var server: ServerStatusView?
    @State private var serverURL = ""
    @State private var pairingCode = ""
    @State private var freshURL = ""
    @State private var username = ""
    @State private var password = ""
    @AppStorage("reader.appearance") private var appearance = ReaderAppearance.system
    @State private var setup: MobileAIPage?
    @State private var providers: [AiRoleView: String] = [:]

    private var current: StatusView? { latest ?? status }
    private var paired: Bool { current?.mode == .server || server != nil }

    var body: some View {
        MobileActionPage(title: "Settings", request: request) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Reader Appearance").font(.headline)
                Picker("Reader Appearance", selection: $appearance) {
                    ForEach(ReaderAppearance.allCases, id: \.self) { mode in
                        Text(mode.rawValue.capitalized).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("AI").font(.headline).padding(.bottom, 4)
                providerRow(.translation, title: "Translation", icon: "translate")
                providerRow(.summary, title: "Summaries", icon: "sparkles")
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text("Eddy Server").font(.headline)
                if paired {
                    serverDetails
                } else {
                    pairing
                }
            }
            if !paired || server != nil {
                Divider()
                freshRSS
            }
        } controls: {
            if paired {
                Button("Check Server", action: checkServer).paneAction(prominent: true)
            }
        }
        .sheet(item: $setup, onDismiss: refreshProviders) { $0 }
        .onAppear {
            refreshProviders()
            if let local = status?.account {
                freshURL = local.baseUrl
                username = local.username
            }
        }
    }

    private func refreshProviders() {
        let settings = try? engine.aiSettings()
        providers[.translation] = settings?.translationProvider.map {
            engine.hasAiRoleKey(role: .translation) ? $0.model : "Add Key"
        }
        providers[.summary] = settings?.summaryProvider.map {
            engine.hasAiRoleKey(role: .summary) ? $0.model : "Add Key"
        }
    }

    private func providerRow(_ role: AiRoleView, title: String, icon: String) -> some View {
        Button {
            setup = MobileAIPage(id: role)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(Theme.accent)
                Text(title).fontWeight(.medium).layoutPriority(1)
                Spacer(minLength: 4)
                Text(providers[role] ?? "Set Up").font(.subheadline).lineLimit(1).foregroundStyle(Theme.text2)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Theme.text3)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(providers[role] ?? "Set Up")
    }

    @ViewBuilder private var serverDetails: some View {
        if let url = server?.url, let host = URL(string: url)?.host {
            Text(host).font(.subheadline.weight(.medium))
        }
        if let current {
            Text(current.serverOnline ? "Connected" : "Offline")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(current.serverOnline ? Theme.ok : Theme.text2)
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
            Text("FreshRSS").font(.headline)
            if let known {
                Text("\(known.username) · \(URL(string: known.baseUrl)?.host ?? "FreshRSS")")
                    .privacySensitive().font(.subheadline.weight(.medium))
            } else {
                if current?.mode == .standalone {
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
                    Text(current?.offlineRefresh == true
                         ? "This device can already fetch new articles directly when the server is offline."
                         : "Enter the API password for this account to fetch new articles directly when the server is offline.")
                        .mobileHint()
                }
            } else {
                Text("Use the API password from FreshRSS settings. Eddy stores it in the device keychain.").mobileHint()
            }
            Button(known == nil ? "Connect and Refresh" : (current?.offlineRefresh == true ? "Update Password" : "Enable Offline Refresh")) {
                connect(address: address, username: user)
            }
            .paneAction(prominent: true)
            .disabled(address.mobileAddress == nil || user.mobileTrimmed.isEmpty || password.isEmpty)
        }
    }

    private func reload() {
        latest = try? engine.status()
        changed()
    }

    private func pair() {
        guard let url = serverURL.mobileAddress else { return }
        let code = pairingCode.mobileTrimmed
        pairingCode = ""
        password = ""
        request.run("Pairing…", failure: "Pairing failed. Check the address, pairing code and FreshRSS account.") {
            server = try await engine.connectServer(url: url, pairingCode: code, deviceName: UIDevice.current.model)
            reload()
            request.notice = "Paired. Your library is syncing in the background."
        }
    }

    private func checkServer() {
        request.run("Checking server…", failure: "Couldn’t reach the server. Check your connection.") {
            defer { reload() }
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
            defer { reload() }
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
