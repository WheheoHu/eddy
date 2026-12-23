import EddyKit
import SwiftUI

#if DEBUG
/// The UI test needs a saved page with a source URL, including when offline.
enum ReaderFixture {
    static let url = "https://reader.example.invalid/article"
    static let enabled = ProcessInfo.processInfo.environment["EDDY_UI_TEST_ID"].flatMap(UUID.init(uuidString:)) != nil
        && ProcessInfo.processInfo.environment["EDDY_TEST_READER"] == "1"
    static let html = """
        <meta name="viewport" content="width=device-width">
        <nav>Site navigation</nav><article><h1>A quiet walk along the river</h1>
        \((1...40).map { "<p>Reader paragraph \($0). A quiet walk along the river.</p>" }.joined())
        </article>
        """

    static func load(in engine: EddyEngine) async throws -> MobileReading {
        let spool = URL(fileURLWithPath: engine.spoolDir())
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(["url": url, "title": "A quiet walk along the river", "html": html])
        try data.write(to: spool.appendingPathComponent("reader.json"))
        _ = try await engine.importCaptures()
        guard let id = try engine.savedItemForUrl(url: url), let item = try engine.item(id: id) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if ProcessInfo.processInfo.environment["EDDY_TEST_READER_PDF"] == "1" {
            let file = spool.deletingLastPathComponent().appendingPathComponent("Field Notes.pdf")
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 480))
            try renderer.writePDF(to: file) { context in
                for page in 1...4 {
                    context.beginPage()
                    ("Field notes, page \(page)" as NSString).draw(at: CGPoint(x: 24, y: 36),
                                                                  withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
                }
            }
            let pdf = try await engine.importFile(path: file.path)
            if let notes = try engine.item(id: pdf.itemId) {
                return MobileReading(item: item, contents: [notes, item])
            }
        }
        if ProcessInfo.processInfo.environment["EDDY_TEST_READER_NEIGHBOR"] == "1" {
            let short = try await engine.saveSelection(body: "Crossing the bridge\n\nThe far bank is quiet.", sourceUrl: nil)
            return MobileReading(item: item, contents: [short, item])
        }
        return MobileReading(item: item, contents: [item])
    }
}
#endif

/// All windows share a single mounted library. Track retiring engines by
/// directory so even a quick A → B → A never opens an in-use directory twice.
@MainActor @Observable
final class MobileLibrary {
    let profileStore: EddyProfileStore
    private(set) var activeProfile: EddyProfile
    private(set) var profiles: [EddyProfile]
    private(set) var model: MobileModel?
    private(set) var initialReading: MobileReading?
    private(set) var failed = false
    private(set) var pendingPairingLink: EddyPairingLink?
    private(set) var pairingInProgress = false
    var pairingResult: String?
    private var addingServer = false
    private var opening = false
    private var pendingErase: String?
    private struct Retired {
        weak var engine: EddyEngine?
    }
    @ObservationIgnored private var retired: [String: Retired] = [:]
    #if DEBUG
    private var loadedFixture = false
    #endif

    init(profileStore: EddyProfileStore? = nil) {
        MobilePerformance.signposter.emitEvent("App init")
        var store = profileStore
        var launch = true
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if store == nil, let id = environment["EDDY_UI_TEST_ID"].flatMap(UUID.init(uuidString:)) {
            store = Self.testStore(id)
        } else if store == nil, environment["XCTestConfigurationFilePath"] != nil {
            store = Self.testStore(UUID())
            launch = false
        }
        #endif
        let selected = store ?? .shared
        self.profileStore = selected
        activeProfile = selected.activeProfile
        profiles = selected.profiles
        if launch { open() }
    }

    #if DEBUG
    private static func testStore(_ id: UUID) -> EddyProfileStore {
        EddyProfileStore(rootDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString),
                         baseKeychainService: "dev.eddy.test.\(id)")
    }
    #endif

    private func refreshProfiles() {
        activeProfile = profileStore.activeProfile
        profiles = profileStore.profiles
    }

    func syncMetadata(for id: String, serverURL: String?) {
        guard id == model?.profileID, id == activeProfile.id,
              let profile = profileStore.syncServerMetadata(id: id, serverURL: serverURL),
              profile != activeProfile else { return }
        refreshProfiles()
    }

    func renameProfile(id: String, name: String) throws {
        guard !opening else { throw CancellationError() }
        try profileStore.renameProfile(id: id, name: name)
        refreshProfiles()
    }

    func removeInactiveProfile(id: String) async throws {
        guard !opening, id != activeProfile.id, retired[id]?.engine == nil else { throw CancellationError() }
        opening = true
        defer { opening = false }
        try await removeFiles(id: id, keeping: activeProfile.id)
        refreshProfiles()
    }

    // Removing cached books and media can be expensive. Keep file and
    // keychain operations off the UI thread after releasing the old engine.
    private func removeFiles(id: String, keeping current: String? = nil) async throws {
        try await Task.detached(priority: .userInitiated) { [profileStore] in
            let selected = try profileStore.removeProfile(id: id)
            // Removing the legacy directory can reset the manifest selection.
            if let current, selected.id != current { try profileStore.selectProfile(id: current) }
        }.value
    }

    func addProfileAndSwitch(name: String? = nil) async throws {
        guard !opening else { throw CancellationError() }
        try profileStore.addProfile(name: name, activate: true)
        await replaceModel()
    }

    func switchProfile(to id: String) async throws {
        guard !opening, id != activeProfile.id else { return }
        try profileStore.selectProfile(id: id)
        await replaceModel()
    }

    func eraseActiveProfile(discardUnsent: Bool) async throws -> SignOutView {
        guard !opening, let model else { throw CancellationError() }
        opening = true
        defer { opening = false }
        let result = try await model.signOut(discardUnsent: discardUnsent)
        if result.erased {
            pendingErase = model.profileID
            await replaceModel()
        }
        return result
    }

    private func replaceModel() async {
        opening = true
        defer { opening = false }
        if let model {
            if !model.erased { _ = model.retireForSwitch() }
            retired[model.profileID] = Retired(engine: model.retiredEngine)
        }
        initialReading = nil
        // Give all scenes a pass to dismiss their sheets and close readers.
        try? await Task.sleep(for: .milliseconds(20))
        model = nil
        await mount()
    }

    func open() {
        guard !opening, model == nil else { return }
        opening = true
        Task {
            defer { opening = false }
            await mount()
        }
    }

    private func mount() async {
        failed = false
        do {
            // Different profiles have disjoint storage. Only wait for the
            // directory we are about to erase or reopen.
            if let id = pendingErase {
                if profiles.count == 1 { await BrowserStorage.clear() }
                try await waitForRelease(id)
                if !profileStore.isSingleDirectoryOverride {
                    try await removeFiles(id: id)
                }
                pendingErase = nil
            }
            refreshProfiles()
            let profile = activeProfile
            try await waitForRelease(profile.id)
            let engine = try await Task.detached(priority: .userInitiated) { [profileStore] in
                try MobilePerformance.measure("Open engine") {
                    let engine = try EddyCore.open(profile: profile, store: profileStore)
                    try engine.setWebRenderer(renderer: WebViewRenderer())
                    return engine
                }
            }.value
            #if DEBUG
            if ReaderFixture.enabled, !loadedFixture {
                initialReading = try await ReaderFixture.load(in: engine)
                loadedFixture = true
            }
            #endif
            let opened = MobileModel(engine: engine, profileID: profile.id, library: self)
            model = opened
            Task { await opened.reload(initial: true) }
        } catch {
            failed = true
        }
    }

    private func waitForRelease(_ id: String) async throws {
        while retired[id]?.engine != nil { try await Task.sleep(for: .milliseconds(20)) }
        retired = retired.filter { $0.value.engine != nil }
    }

    func receiveOpenURL(_ url: URL) {
        if let link = EddyPairingLink(url: url) { requestPairing(link) }
    }

    func requestPairing(_ link: EddyPairingLink, adding: Bool = false) {
        // Never replace the server under a confirmation that's already visible.
        guard pendingPairingLink == nil else { return }
        addingServer = adding
        pendingPairingLink = link
    }

    func dismissPairing() {
        pendingPairingLink = nil
        addingServer = false
    }

    var pairingPrompt: MobilePairingPrompt? {
        // Mounting precedes the first snapshot. Don't treat missing status as local.
        guard let link = pendingPairingLink, !opening, !pairingInProgress, pairingResult == nil,
              let model, !model.erased, let status = model.status else { return nil }
        let empty = status.mode == .unconfigured && model.feeds.isEmpty && model.volumes.isEmpty
        return MobilePairingPrompt(link: link, profileID: model.profileID, paired: status.mode == .server,
                                   singleDirectory: profileStore.isSingleDirectoryOverride,
                                   addOnly: addingServer && !empty)
    }

    // Owned by the library, since switching profiles tears down the initiating sheet.
    func pair(_ prompt: MobilePairingPrompt, newLibrary: Bool) async {
        guard !opening, !pairingInProgress, let current = model, current.profileID == prompt.profileID,
              !current.erased, let status = current.status,
              newLibrary ? prompt.canAdd : (prompt.canPairCurrent && status.mode != .server) else { return }
        pairingInProgress = true
        defer { pairingInProgress = false }
        let link = prompt.link
        if newLibrary {
            do { try await addProfileAndSwitch() }
            catch {
                pairingResult = "Couldn’t create a new library. Check available storage and try again."
                return
            }
        }
        do {
            guard let model else { throw CancellationError() }
            // Keep all scenes on the confirmed target until the request completes.
            opening = true
            defer { opening = false }
            _ = try await model.pair(url: link.serverURL, code: link.code, device: UIDevice.current.model)
            pairingResult = "Paired with \(link.hostLabel)."
        } catch {
            if newLibrary {
                let createdID = activeProfile.id
                do {
                    try await switchProfile(to: prompt.profileID)
                    try await waitForRelease(createdID)
                    try await removeInactiveProfile(id: createdID)
                } catch {
                    pairingResult = "Pairing failed. Couldn’t remove the new library. Check Servers & Libraries."
                    return
                }
            } else {
                current.retryPairingURL = link.serverURL
            }
            pairingResult = "Couldn’t pair with \(link.hostLabel). Check the server address and FreshRSS account, then try a new pairing code."
        }
    }
}

@main
struct EddyMobileApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var library = MobileLibrary()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model = library.model {
                    MobilePanes(initialReading: library.initialReading)
                        .environment(model)
                        .onChange(of: phase, initial: true) { _, phase in
                            model.setActive(phase == .active)
                        }
                        .alert("Eddy", isPresented: Binding(
                            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
                        )) { Button("OK") {} } message: { Text(model.message ?? "") }
                        .id(ObjectIdentifier(model))
                } else if library.failed {
                    ContentUnavailableView {
                        Label("Couldn’t Open Library", systemImage: "books.vertical")
                    } description: {
                        Text("Check available storage and unlock this device, then try again.")
                    } actions: {
                        Button("Try Again") { library.open() }.paneAction()
                    }
                } else {
                    ZStack {
                        Theme.list.ignoresSafeArea()
                        ProgressView("Opening Library…")
                    }
                }
            }
            .environment(library)
            .onOpenURL { url in library.receiveOpenURL(url) }
            .tint(Theme.accent)
        }
    }
}
