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

/// All windows share one open. Never retain a completed Task's engine result
/// across sign-out, or reopen the directory while a reader still owns it.
@MainActor @Observable
final class MobileLibrary {
    private(set) var model: MobileModel?
    private(set) var initialReading: MobileReading?
    private(set) var failed = false
    private var opening = false
    #if DEBUG
    private var loadedFixture = false
    #endif
    @ObservationIgnored private weak var retired: EddyEngine?

    init() {
        MobilePerformance.signposter.emitEvent("App init")
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           ProcessInfo.processInfo.environment["EDDY_UI_TEST_ID"] == nil {
            return
        }
        #endif
        // Overlap the local open with scene creation. All windows share this task.
        open()
    }

    func reopenAfterErase() {
        guard model?.erased == true else { return }
        retired = model?.retiredEngine
        model = nil
        initialReading = nil
        Task {
            await BrowserStorage.clear()
            open()
        }
    }

    func open() {
        guard !opening, model == nil else { return }
        opening = true
        failed = false
        Task {
            defer { opening = false }
            do {
                let deadline = ContinuousClock.now + .seconds(15)
                while retired != nil {
                    guard ContinuousClock.now < deadline else { throw CancellationError() }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let engine = try await Self.startOpening().value
                #if DEBUG
                if ReaderFixture.enabled, !loadedFixture {
                    initialReading = try await ReaderFixture.load(in: engine)
                    loadedFixture = true
                }
                #endif
                let opened = MobileModel(engine: engine)
                model = opened
                Task { await opened.reload(initial: true) }
            } catch {
                failed = true
            }
        }
    }

    nonisolated private static func startOpening() -> Task<EddyEngine, Error> {
        Task.detached(priority: .userInitiated) {
            try MobilePerformance.measure("Open engine") { try openEngine() }
        }
    }

    nonisolated private static func openEngine() throws -> EddyEngine {
        #if DEBUG
        // UI tests get a fresh container subdirectory and a distinct keychain service.
        if let id = ProcessInfo.processInfo.environment["EDDY_UI_TEST_ID"].flatMap(UUID.init(uuidString:)) {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try EddyEngine(dataDir: dir.path, platform: KeychainPlatform(service: "dev.eddy.test.\(id)"),
                                  defaultCacheLimit: 64 * 1024 * 1024)
        }
        #endif
        let engine = try EddyCore.openDefault()
        try engine.setWebRenderer(renderer: WebViewRenderer())
        return engine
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
                        .onChange(of: model.erased) { library.reopenAfterErase() }
                        .onChange(of: phase, initial: true) { _, phase in
                            model.setActive(phase == .active)
                        }
                        .alert("Eddy", isPresented: Binding(
                            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
                        )) { Button("OK") {} } message: { Text(model.message ?? "") }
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
            .tint(Theme.accent)
        }
    }
}
