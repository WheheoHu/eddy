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
        return MobileReading(item: item, contents: [item])
    }
}
#endif

@main
struct EddyMobileApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var model: MobileModel?
    @State private var initialReading: MobileReading?
    @State private var failed = false
    @State private var attempt = 0

    private let initialOpen: Task<EddyEngine, Error>?

    init() {
        MobilePerformance.signposter.emitEvent("App init")
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
           ProcessInfo.processInfo.environment["EDDY_UI_TEST_ID"] == nil {
            initialOpen = nil
            return
        }
        #endif
        // Overlap the local open with scene creation. All windows share this task.
        initialOpen = Self.startOpening()
    }

    nonisolated private static func startOpening() -> Task<EddyEngine, Error> {
        Task.detached(priority: .userInitiated) {
            try MobilePerformance.measure("Open engine") { try openEngine() }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    MobilePanes(initialReading: initialReading)
                        .environment(model)
                        .onChange(of: phase, initial: true) { _, phase in
                            model.setActive(phase == .active)
                        }
                        .alert("Eddy", isPresented: Binding(
                            get: { model.message != nil }, set: { if !$0 { model.message = nil } }
                        )) { Button("OK") {} } message: { Text(model.message ?? "") }
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn’t Open Library", systemImage: "books.vertical")
                    } description: {
                        Text("Check available storage and unlock this device, then try again.")
                    } actions: {
                        Button("Try Again") { attempt += 1 }.paneAction()
                    }
                } else {
                    ZStack {
                        Theme.list.ignoresSafeArea()
                        ProgressView("Opening Library…")
                    }
                }
            }
            .tint(Theme.accent)
            .task(id: attempt) {
                guard model == nil, let initialOpen else { return }
                failed = false
                do {
                    let engine = try await (attempt == 0 ? initialOpen : Self.startOpening()).value
                    guard model == nil else { return }
                    #if DEBUG
                    if ReaderFixture.enabled { initialReading = try await ReaderFixture.load(in: engine) }
                    #endif
                    let opened = MobileModel(engine: engine)
                    // The first page only needs the engine. Counts, reading history
                    // and the shelf can arrive independently of the article query.
                    model = opened
                    await opened.reload(initial: true)
                } catch {
                    failed = true
                }
            }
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
