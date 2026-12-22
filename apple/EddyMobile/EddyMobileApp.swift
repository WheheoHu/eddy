import EddyKit
import SwiftUI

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
                    let env = ProcessInfo.processInfo.environment
                    if env["EDDY_UI_TEST_ID"].flatMap(UUID.init(uuidString:)) != nil, env["EDDY_TEST_READER"] == "1" {
                        let note = try await engine.saveSelection(
                            body: (1...40).map { "Reader paragraph \($0). A quiet walk along the river." }.joined(separator: "\n\n"),
                            sourceUrl: nil)
                        initialReading = MobileReading(item: note, contents: [note])
                    }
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
