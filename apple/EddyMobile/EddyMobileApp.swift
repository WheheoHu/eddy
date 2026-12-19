import EddyKit
import SwiftUI

@main
struct EddyMobileApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var model: MobileModel?
    @State private var failed = false
    @State private var attempt = 0

    var body: some Scene {
        WindowGroup {
            Group {
                if let model {
                    MobilePanes()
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
                    ProgressView("Opening Library…")
                }
            }
            .tint(Theme.accent)
            .task(id: attempt) {
                guard model == nil else { return }
                #if DEBUG
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil,
                   ProcessInfo.processInfo.environment["EDDY_UI_TEST_ID"] == nil { return }
                #endif
                failed = false
                do {
                    let engine = try await Task.detached(priority: .userInitiated) {
                        try Self.openEngine()
                    }.value
                    let opened = MobileModel(engine: engine)
                    await opened.reload()
                    model = opened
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
