import EddyKit
import UIKit
import XCTest
@testable import EddyMobile

final class MobileTests: XCTestCase {
    private final class PictureEngine: EddyEngine, @unchecked Sendable {
        override func image(url: String, page: String?) async throws -> ImageData {
            await MainActor.run {
                let rect = CGRect(x: 0, y: 0, width: 32, height: 48)
                let png = UIGraphicsImageRenderer(bounds: rect).pngData { context in
                    UIColor.green.setFill()
                    context.fill(rect)
                }
                return ImageData(bytes: png, mime: "image/png")
            }
        }
    }

    @MainActor
    func testReaderDrawsPictureWithoutDeclaredDimensions() async throws {
        let attachment = ReaderIllustration(engine: PictureEngine(noHandle: .init()), cache: MobileImageCache(),
                                            source: "https://example.invalid/sample.png", page: nil, label: "Sample")
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.frame = CGRect(x: 0, y: 0, width: 160, height: 320)
        view.attributedText = NSAttributedString(attachment: attachment)

        // Probe a pixel in the text view. Reserved space alone does not mean
        // that UIKit has asked the attachment to draw its bitmap.
        func renderedGreen() throws -> Bool {
            view.layoutIfNeeded()
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -80, y: -60)
            view.layer.render(in: context)
            let pixel = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
            return pixel[0] < 40 && pixel[1] > 200 && pixel[2] < 40
        }

        for _ in 0..<100 {
            if try renderedGreen() { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try renderedGreen())
        XCTAssertEqual(attachment.ratio, 1.5, accuracy: 0.01)
        XCTAssertGreaterThan(view.contentSize.height, 200)
    }

    @MainActor
    func testGalleryAndPanesCancelShortOrReversedSwipes() {
        for direction in [CGFloat(1), -1] {
            XCTAssertFalse(PaneSwipe.commits(distance: 34 * direction, velocity: 700 * direction))
            XCTAssertFalse(PaneSwipe.commits(distance: 120 * direction, velocity: -200 * direction))
            XCTAssertTrue(PaneSwipe.commits(distance: 60 * direction, velocity: 700 * direction))
            XCTAssertTrue(PaneSwipe.commits(distance: 100 * direction, velocity: 0))
        }
    }

    func testGalleryReturnsToCurrentTileAcrossWindowAndSafeAreaOffsets() {
        let window = CGRect(x: 53, y: 64, width: 400, height: 760)
        let photo = CGRect(x: 93, y: 224, width: 320, height: 400)
        let tile = CGRect(x: 270, y: 120, width: 128, height: 160)
        let motion = GalleryMotion(viewport: window, media: photo, drag: 140, landing: tile)
        XCTAssertEqual(photo.width * motion.scale, tile.width, accuracy: 0.01)
        XCTAssertEqual(photo.height * motion.scale, tile.height, accuracy: 0.01)
        let x = window.midX + (photo.midX - window.midX) * motion.scale + motion.offset.width
        let y = window.midY + (photo.midY - window.midY) * motion.scale + motion.offset.height
        XCTAssertEqual(x, tile.midX, accuracy: 0.01)
        XCTAssertEqual(y, tile.midY, accuracy: 0.01)
    }

    func testGalleryCropsLandscapePhotoToPortraitCoverWithoutStretching() {
        let window = CGRect(x: 0, y: 60, width: 400, height: 760)
        let photo = CGRect(x: 0, y: 320, width: 400, height: 240)
        let tile = CGRect(x: 10, y: 120, width: 80, height: 120)
        let motion = GalleryMotion(viewport: window, media: photo, drag: 160, landing: tile)
        let visible = photo.insetBy(dx: motion.crop.x, dy: motion.crop.y)
        XCTAssertEqual(visible.width * motion.scale, tile.width, accuracy: 0.01)
        XCTAssertEqual(visible.height * motion.scale, tile.height, accuracy: 0.01)
        XCTAssertEqual(motion.crop.radius * motion.scale, GalleryRow.cornerRadius, accuracy: 0.01)
    }

    func testGallerySwipeTracksDistanceAndResetsWithoutATarget() {
        let frame = CGRect(x: 0, y: 62, width: 402, height: 780)
        func motion(_ drag: CGFloat, _ tile: CGRect? = nil) -> GalleryMotion {
            GalleryMotion(viewport: frame, media: frame, drag: drag, landing: tile)
        }
        XCTAssertEqual(motion(0).scale, 1)
        XCTAssertEqual(motion(0).offset, .zero)
        XCTAssertLessThan(motion(140).scale, motion(34).scale)
        XCTAssertGreaterThan(motion(140).offset.width, motion(34).offset.width)
        XCTAssertEqual(motion(800).progress, 1)
        let offscreen = CGRect(x: 10, y: 1000, width: 160, height: 180)
        XCTAssertEqual(motion(140, offscreen).offset, motion(140).offset)
        XCTAssertEqual(motion(140, .zero).scale, motion(140).scale)
    }

    func testPullProgressTracksBothEdgesAndReversesBeforeRelease() throws {
        func pull(_ y: CGFloat) -> ReadingPull? {
            ReadingPull(offset: y, limit: 450, previousID: "before", nextID: "after")
        }
        XCTAssertNil(pull(-24))
        XCTAssertNil(pull(225))
        XCTAssertNil(pull(470))
        let halfway = try XCTUnwrap(pull(506))
        XCTAssertTrue(halfway.next)
        XCTAssertEqual(halfway.targetID, "after")
        XCTAssertEqual(halfway.progress, 0.5)
        XCTAssertFalse(halfway.armed)
        XCTAssertEqual(pull(542)?.armed, true)
        XCTAssertEqual(pull(620)?.progress, 1)
        XCTAssertEqual(pull(530)?.armed, false)
        let previous = try XCTUnwrap(pull(-60))
        XCTAssertFalse(previous.next)
        XCTAssertEqual(previous.targetID, "before")
        XCTAssertEqual(previous.progress, 0.5)
        XCTAssertEqual(pull(-96)?.armed, true)
        XCTAssertEqual(pull(-95)?.armed, false)
    }

    func testShortDocumentCanTurnButCannotGoPastItsBoundaries() throws {
        for direction in [CGFloat(-1), 1] {
            let start = try XCTUnwrap(ReadingPull(offset: 56 * direction, limit: 0, previousID: nil, nextID: nil))
            XCTAssertTrue(start.progress > 0 && start.progress < 1)
            XCTAssertFalse(start.reachedThreshold)
            let edge = try XCTUnwrap(ReadingPull(offset: 200 * direction, limit: 0, previousID: nil, nextID: nil))
            XCTAssertEqual(edge.next, direction > 0)
            XCTAssertNil(edge.targetID)
            XCTAssertEqual(edge.progress, 1)
            XCTAssertTrue(edge.reachedThreshold)
            XCTAssertFalse(edge.armed)
        }
        let turn = try XCTUnwrap(ReadingPull(offset: 100, limit: 0, previousID: nil, nextID: "chapter-2"))
        XCTAssertTrue(turn.armed)
    }

    @MainActor
    func testPDFStarAndReadingPositionSurviveReopening() async throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let data = root.appendingPathComponent("library")
        let service = "dev.eddy.MobileTests.\(id)"
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer {
            KeychainPlatform(service: service).secretClear()
            try? FileManager.default.removeItem(at: root)
        }

        func open() throws -> EddyEngine {
            try EddyEngine(dataDir: data.path, platform: KeychainPlatform(service: service),
                           defaultCacheLimit: 64 * 1024 * 1024)
        }

        let file = root.appendingPathComponent("Field Notes.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 480))
        try renderer.writePDF(to: file) { context in
            for page in 1...4 {
                context.beginPage()
                ("Field notes, page \(page)" as NSString).draw(at: CGPoint(x: 24, y: 36),
                                                              withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }

        let itemID = try await importAndRead(file, using: open())
        try FileManager.default.removeItem(at: file)
        let reopened = try open()
        let saved = try XCTUnwrap(reopened.item(id: itemID))
        XCTAssertTrue(saved.starred)
        XCTAssertEqual(saved.progress, 0.25, accuracy: 0.0001)
        let reader = ReadingSession(engine: reopened, item: saved, changed: {})
        await reader.open()
        XCTAssertTrue(reader.showsPDF)
        XCTAssertEqual(reader.page, 1)
        reader.close()
    }

    // Release the first engine, its model and its reader before opening the library again.
    @MainActor
    private func importAndRead(_ file: URL, using engine: EddyEngine) async throws -> String {
        let imported = try await engine.importFile(path: file.path)
        XCTAssertFalse(imported.existing)
        let model = MobileModel(engine: engine)
        await model.reload()
        var panes = PaneBrowsing()
        panes.choose(.pdfs, sources: model.feeds)
        let row = try XCTUnwrap(panes.volumes(model.volumes, in: panes.scope).first)
        XCTAssertEqual(row.id, imported.itemId)
        XCTAssertEqual(row.entry?.kind, .pdf)

        let reading = try XCTUnwrap(MobileReading.open(row, current: nil, engine: engine))
        let reader = ReadingSession(engine: engine, item: reading.item, changed: {})
        await reader.open()
        XCTAssertEqual(reader.pdf?.pageCount, 4)
        await reader.toggleStar()
        reader.showPage(1)
        reader.close()

        await model.reload()
        XCTAssertEqual(model.starredCount, 1)
        panes.switchMode(.library)
        let volume = try XCTUnwrap(panes.volumes(model.volumes, in: panes.scope).first)
        let book = try XCTUnwrap(MobileReading.open(volume, current: nil, engine: engine))
        XCTAssertEqual(book.item.id, imported.itemId)
        XCTAssertTrue(book.item.starred)
        XCTAssertTrue(volume.inProgress)
        XCTAssertEqual(try engine.resumePoint(itemId: imported.itemId)?.page, 1)
        return imported.itemId
    }

    func testContentSelectionDoesNotSwitchModes() {
        var panes = PaneBrowsing()
        panes.choose(.books, sources: [])
        XCTAssertEqual(panes.mode, .feeds)
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .books)
        panes.choose(.subscriptions, sources: [])
        panes.openedPeriodical("journal")
        XCTAssertEqual(panes.mode, .library)

        panes.switchMode(.gallery)
        panes.choose(.media, sources: [])
        panes.switchMode(.feeds)
        XCTAssertEqual(panes.scope, .feed("journal"))
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .subscriptions)
        panes.switchMode(.gallery)
        XCTAssertEqual(panes.scope.galleryScope, .saved)
    }

    func testFeedMapsToShelfWithoutReplacingGallerySelection() {
        let source = SourceView(id: "journal", saved: false, title: "Journal", category: "Design",
                                siteUrl: nil, unread: 3, fullText: .auto, sourceRule: nil,
                                truncated: false, gallery: false)
        var panes = PaneBrowsing()
        panes.choose(.feed(source.id), sources: [source])
        XCTAssertEqual(panes.mode, .feeds)
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .folder("Design"))
        let volumes = MobileVolume.all(sources: [source], entries: [], stats: [:])
        XCTAssertEqual(panes.volumes(volumes, in: panes.scope).map(\.id), ["journal"])
        panes.switchMode(.gallery)
        panes.choose(.feed(source.id), sources: [source])
        panes.validateGallery(feeds: [source], folders: ["Design"])
        XCTAssertEqual(panes.gallery.galleryScope, .source(id: "journal"))
        panes.validateGallery(feeds: [source], folders: [])
        XCTAssertEqual(panes.gallery, .all)
        panes.switchMode(.feeds)
        XCTAssertEqual(panes.scope, .feed(source.id))
    }
}

extension MobileTests {
    private final class FeedIconEngine: EddyEngine, @unchecked Sendable {
        @MainActor private(set) var requests: [String: Int] = [:]

        override func feedIcon(sourceId: String) async throws -> ImageData? {
            await MainActor.run {
                requests[sourceId, default: 0] += 1
                if sourceId == "offline", requests[sourceId] == 1 { return nil }
                let png = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { context in
                    (sourceId == "black" ? UIColor.black : UIColor.white).setFill()
                    context.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
                }
                return ImageData(bytes: png, mime: "image/png")
            }
        }
    }

    @MainActor
    func testFeedIconsShareRequestsAndRetryOnlyMisses() async throws {
        let engine = FeedIconEngine(noHandle: .init())
        let icons = MobileFeedIcons(engine: engine)
        async let sidebar = icons.icon(for: "black")
        async let article = icons.icon(for: "black")
        let (first, second) = await (sidebar, article)
        let black = try XCTUnwrap(first)
        XCTAssertTrue(black === second)
        XCTAssertEqual(black.ink, .dark)
        XCTAssertEqual(engine.requests["black"], 1)

        for _ in 0..<2 {
            let missing = await icons.icon(for: "offline")
            XCTAssertNil(missing)
        }
        XCTAssertEqual(engine.requests["offline"], 1)
        icons.retryMissing()
        XCTAssertEqual(icons.epoch, 1)
        let recovered = await icons.icon(for: "offline")
        XCTAssertEqual(recovered?.ink, .light)
        XCTAssertEqual(engine.requests["offline"], 2)
        XCTAssertTrue(icons.cached("black") === black)
        XCTAssertEqual(engine.requests["black"], 1)
    }
}

extension MobileTests {
    func testCollapsedSubscriptionFoldersRestoreIndependently() throws {
        let first = "Design, 文档"
        let second = "Books \"new\"\n2026"
        var folders = MobileFolderFolds()
        XCTAssertTrue(folders.collapsed.isEmpty)
        folders.toggle(first)
        folders.toggle(second)
        var restored = try XCTUnwrap(MobileFolderFolds(rawValue: folders.rawValue))
        XCTAssertEqual(restored.collapsed, [first, second])
        restored.toggle(first)
        XCTAssertEqual(MobileFolderFolds(rawValue: restored.rawValue)?.collapsed, [second])
        XCTAssertNil(MobileFolderFolds(rawValue: "invalid"))
    }

    @MainActor
    func testSubscriptionFullTextOverrideReplacesAndRestoresRules() async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let platform = KeychainPlatform(service: "dev.eddy.MobileTests.\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            platform.secretClear()
            try? FileManager.default.removeItem(at: directory)
        }
        let engine = try EddyEngine(dataDir: directory.path, platform: platform, defaultCacheLimit: 64 * 1024 * 1024)
        let otherRules = [FullTextRuleView(scope: .source(id: "other"), mode: .always),
                          FullTextRuleView(scope: .category(name: "Design"), mode: .never),
                          FullTextRuleView(scope: .all, mode: .auto)]
        try engine.setFullTextRules(rules: otherRules)
        let model = MobileModel(engine: engine)
        var override: FullTextModeView?
        for mode: FullTextModeView? in [.always, .auto, .never, nil] {
            let feed = SourceView(id: "journal", saved: false, title: "Journal", category: "Design",
                                  siteUrl: nil, unread: 2, fullText: override ?? .never, sourceRule: override,
                                  truncated: false, gallery: false)
            await model.setFullText(source: feed, mode)
            XCTAssertNil(model.message)
            let ownRule = mode.map { [FullTextRuleView(scope: .source(id: feed.id), mode: $0)] } ?? []
            XCTAssertEqual(try engine.fullTextRules(), ownRule + otherRules)
            override = mode
        }
    }
}

extension MobileTests {
    @MainActor
    func testWenKaiFacesAndLicenseAreBundled() throws {
        let license = try XCTUnwrap(Bundle.main.url(forResource: "OFL", withExtension: "txt"))
        let text = try String(contentsOf: license, encoding: .utf8)
        XCTAssertTrue(text.contains("LXGW"))
        XCTAssertTrue(text.contains("SIL OPEN FONT LICENSE Version 1.1"))
        for weight in ReaderWeight.allCases {
            let font = try XCTUnwrap(weight.chineseFont(size: 20))
            XCTAssertEqual(font.fontName, weight.postScriptName)
        }
    }

    @MainActor
    func testMixedReaderTextPreservesOffsetsAndCode() throws {
        var style = ReaderTypography()
        let latin = style.font(size: style.size)
        XCTAssertNotEqual(latin.fontName, UIFont.systemFont(ofSize: style.size).fontName)
        let phrase = "🌊Eddy中文，晨光"
        let part = NSMutableAttributedString(string: phrase, attributes: [.font: latin])
        let code = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        part.append(NSAttributedString(string: "示例code", attributes: [.font: code]))
        style.tracking = 0.5
        style.typeset(part)
        let firstHan = (phrase as NSString).range(of: "中").location
        func font(_ offset: Int) -> UIFont? { part.attribute(.font, at: offset, effectiveRange: nil) as? UIFont }
        XCTAssertEqual(font(firstHan)?.fontName, ReaderWeight.regular.postScriptName)
        XCTAssertEqual(font(firstHan - 1), latin)
        XCTAssertEqual(font(phrase.utf16.count), code)
        XCTAssertEqual(part.string, phrase + "示例code")
        let gap = try XCTUnwrap(part.attribute(.kern, at: firstHan - 1, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(gap, style.size / 4 + style.tracking, accuracy: 0.01)
        XCTAssertNil(part.attribute(.kern, at: phrase.utf16.count + 1, effectiveRange: nil))
        style.wenKai = false
        style.mixedSpacing = false
        style.serif = false
        let base = style.font(size: style.size)
        let system = NSMutableAttributedString(string: phrase, attributes: [.font: base])
        style.typeset(system)
        XCTAssertEqual(base, UIFont.systemFont(ofSize: style.size))
        XCTAssertEqual(system.attribute(.font, at: firstHan, effectiveRange: nil) as? UIFont, base)
        XCTAssertNil(system.attribute(.kern, at: firstHan - 1, effectiveRange: nil))
    }
}

extension MobileTests {
    private var aiDefaults: AiSettingsView {
        AiSettingsView(
            translationProvider: ProviderView(protocol: .openAi, baseUrl: "https://translation.example.invalid/v1",
                                              model: "translate", maxConcurrency: 2),
            targetLanguage: "English", glossary: "Eddy = Eddy", syncTranslations: true,
            translationDailyLimit: 75,
            summaryProvider: nil, summaryLanguage: "简体中文", syncSummaries: false, summaryDailyLimit: 25,
            rules: [AutoRuleView(scope: .all, action: .translate, minChars: 1200, onlyForeign: true)]
        )
    }

    func testMobileAIEditingOneRolePreservesNewerChangesForOtherRole() {
        let initial = aiDefaults
        var translation = MobileAIDraft(role: .translation, settings: initial)
        var summary = MobileAIDraft(role: .summary, settings: initial)
        XCTAssertEqual(translation.merged(into: initial), initial)
        XCTAssertEqual(summary.merged(into: initial), initial)

        summary.baseURL = " https://summary.example.invalid/v1beta "
        summary.api = .gemini
        summary.model = " summary "
        summary.concurrency = 3
        summary.language = " French "
        summary.syncResults = true
        let synced = summary.merged(into: initial)
        XCTAssertEqual(synced.translationProvider, initial.translationProvider)
        XCTAssertEqual(synced.glossary, initial.glossary)
        XCTAssertEqual(synced.summaryProvider, ProviderView(protocol: .gemini, baseUrl: "https://summary.example.invalid/v1beta",
                                                          model: "summary", maxConcurrency: 3))
        translation.language = "简体中文"
        translation.glossary = "term = 术语"
        translation.syncResults = false
        let final = translation.merged(into: synced)
        XCTAssertEqual(final.targetLanguage, "简体中文")
        XCTAssertEqual(final.glossary, "term = 术语")
        XCTAssertFalse(final.syncTranslations)
        XCTAssertEqual(final.summaryProvider, synced.summaryProvider)
        XCTAssertEqual(final.summaryLanguage, "French")
        XCTAssertTrue(final.syncSummaries)
        XCTAssertEqual(final.translationDailyLimit, initial.translationDailyLimit)
        XCTAssertEqual(final.summaryDailyLimit, initial.summaryDailyLimit)
        XCTAssertEqual(final.rules, initial.rules)
    }

    func testMobileAIValidatesProviderBeforeSavingOrReusingKey() {
        var draft = MobileAIDraft(role: .translation, settings: aiDefaults)
        XCTAssertNil(draft.problem)
        XCTAssertTrue(draft.sameServer)
        for address in ["", "invalid", "https://user@example.invalid", "https://example.invalid?query", "https://example.invalid#fragment"] {
            draft.baseURL = address
            XCTAssertNotNil(draft.problem)
            XCTAssertNil(draft.provider)
        }
        for address in ["https://another.example.invalid", "http://translation.example.invalid", "https://translation.example.invalid:8080"] {
            draft.baseURL = address
            XCTAssertNil(draft.problem)
            XCTAssertFalse(draft.sameServer)
        }
        draft.model = ""
        XCTAssertNotNil(draft.problem)
        draft.baseURL = ""
        XCTAssertNil(draft.problem)
        XCTAssertNil(draft.merged(into: aiDefaults).translationProvider)
        draft.language = "  "
        XCTAssertNotNil(draft.problem)
    }
}

extension MobileTests {
    private final class ReaderEngine: EddyEngine, @unchecked Sendable {
        var settings: AiSettingsView?
        var keyed = false
        var cached = false
        var fetchFullText = false
        var releaseFetch: AsyncStream<Void>?

        override func document(itemId: String) async throws -> DocumentView? {
            article(full: false)
        }
        private func article(full: Bool) -> DocumentView {
            DocumentView(contentHash: full ? "v2" : "v1", origin: full ? .extracted : .feed, format: .article, sourceUrl: nil,
                         blocks: [BlockView(id: "first", quoteDepth: 0, commentDepth: 0, kind: .paragraph(runs: []))],
                         pages: [])
        }
        override func resumePoint(itemId: String) throws -> ResumePointView? { nil }
        override func fullTextOnOpen(itemId: String) throws -> Bool { fetchFullText }
        override func applyRules(itemId: String) async throws -> RulesOnOpenView {
            if let releaseFetch { for await _ in releaseFetch {} }
            return RulesOnOpenView(document: fetchFullText ? article(full: true) : nil,
                                   fullTextError: nil, summarize: false, translate: false)
        }
        override func aiSettings() throws -> AiSettingsView { try XCTUnwrap(settings) }
        override func hasAiRoleKey(role: AiRoleView) -> Bool { keyed }
        override func cachedSummary(itemId: String) throws -> SummaryView? {
            cached ? SummaryView(tldr: "Saved summary", points: [], cached: true) : nil
        }
        override func cachedTranslation(itemId: String) throws -> TranslationView? {
            cached ? TranslationView(contentHash: "v1", targetLanguage: "English", segments: ["first": "Saved"],
                                     cached: true, complete: true) : nil
        }
        override func translate(itemId: String, force: Bool, listener: TranslationListener?) async throws -> TranslationView {
            XCTAssertNotNil(listener)
            return TranslationView(contentHash: "v1", targetLanguage: "English", segments: ["first": "New"],
                                   cached: false, complete: true)
        }
        override func summarize(itemId: String, force: Bool) async throws -> SummaryView {
            if force { throw URLError(.notConnectedToInternet) }
            return SummaryView(tldr: "New summary", points: ["One"], cached: false)
        }
    }

    @MainActor
    private func makeReader(_ engine: ReaderEngine) -> ReadingSession {
        let item = ItemView(id: "story", kind: .feed, format: .article, title: "Example", url: nil, author: nil,
                            sourceId: nil, sourceTitle: nil, publishedAt: 0, read: true, starred: false,
                            progress: 0, finished: false, excerpt: nil, lang: nil, textLen: 1000, seriesId: nil,
                            chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
        engine.settings = aiDefaults
        return ReadingSession(engine: engine, item: item, changed: {})
    }

    @MainActor
    func testReaderCompletionReversesOnScrollAndResize() {
        let reader = makeReader(ReaderEngine(noHandle: .init()))
        XCTAssertTrue(reader.read)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: 890, limit: 860)
        XCTAssertTrue(reader.finished)
        reader.updateViewport(offset: 430, limit: 860)
        XCTAssertEqual(reader.progress, 0.5)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: -50, limit: 0)
        XCTAssertTrue(reader.finished)
        reader.updateViewport(offset: 0, limit: 860)
        XCTAssertFalse(reader.finished)
        XCTAssertFalse(reader.atTextEnd)
    }

    @MainActor
    func testReaderKeepsFullTextFetchAcrossPaneChanges() async throws {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine)
        engine.fetchFullText = true
        let gate = AsyncStream<Void>.makeStream()
        engine.releaseFetch = gate.stream
        defer { gate.continuation.finish(); reader.close() }
        let first = Task { await reader.open() }
        for _ in 0..<100 where !reader.switching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(reader.switching)
        XCTAssertEqual(reader.document?.origin, .feed)
        reader.close()
        first.cancel()
        gate.continuation.finish()
        await first.value
        engine.fetchFullText = false
        await reader.open()
        XCTAssertFalse(reader.switching)
        XCTAssertEqual(reader.document?.origin, .extracted)
    }

    @MainActor
    func testReaderRespondsToAISetupAndKeepsCachedResultsWithoutKeys() async throws {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine)
        await reader.open()
        defer { reader.close() }
        XCTAssertFalse(reader.canTranslate)
        XCTAssertFalse(reader.canSummarize)

        var draft = MobileAIDraft(role: .summary, settings: aiDefaults)
        draft.baseURL = "https://summary.example.invalid/v1"
        draft.model = "summary"
        engine.settings = draft.merged(into: aiDefaults)
        engine.keyed = true
        reader.refreshAI()
        XCTAssertTrue(reader.canTranslate)
        XCTAssertTrue(reader.canSummarize)
        reader.choose(.bilingual)
        reader.summarize()
        for _ in 0..<100 where reader.summarizing || reader.translating {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reader.translation?.segments["first"], "New")
        XCTAssertEqual(reader.summary?.tldr, "New summary")
        reader.summarize(force: true)
        for _ in 0..<100 where reader.summarizing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(reader.summaryFailure)
        XCTAssertEqual(reader.summary?.tldr, "New summary")

        engine.cached = true
        var translation = MobileAIDraft(role: .translation, settings: aiDefaults)
        translation.language = "French"
        engine.settings = translation.merged(into: try XCTUnwrap(engine.settings))
        reader.refreshAI(role: .translation)
        XCTAssertNil(reader.translation)
        XCTAssertEqual(reader.language, .original)
        XCTAssertEqual(reader.summary?.tldr, "New summary")
        engine.keyed = false
        reader.refreshAI()
        reader.choose(.translation)
        reader.summarize()
        XCTAssertEqual(reader.language, .translation)
        XCTAssertFalse(reader.translating)
        XCTAssertFalse(reader.summarizing)
        XCTAssertEqual(reader.translation?.segments["first"], "Saved")
        XCTAssertEqual(reader.summary?.tldr, "Saved summary")
    }
}

extension MobileTests {
    @MainActor
    func testReaderAndListControlsHandOffWithoutOverlap() {
        let progress = stride(from: CGFloat(0), through: 1, by: 0.01).map { $0 }
        for distance in progress + progress.reversed() {
            let reader = PaneControlTransition.reveal(.reader, at: distance)
            let list = PaneControlTransition.reveal(.list, at: distance)
            XCTAssertTrue(reader == 0 || list == 0)
            XCTAssertTrue((0...1).contains(reader) && (0...1).contains(list))
        }
        XCTAssertEqual(PaneControlTransition.reveal(.reader, at: 0), 1)
        XCTAssertEqual(PaneControlTransition.reveal(.list, at: 1), 1)
        XCTAssertGreaterThan(PaneControlTransition.reveal(.reader, at: 0.18), 0)
        XCTAssertLessThan(PaneControlTransition.reveal(.list, at: 0.72), 1)
    }

    func testReaderDockKeepsTouchTargetsAndFoldsUnavailableActions() {
        for width: CGFloat in [240, 280, 320, 375, 402, 430, 744, 1024] {
            for feed in [true, false] {
                let layout = ReaderDockLayout(width: width, hasContents: true, hasText: true,
                                              fullText: feed, hasSummary: false)
                XCTAssertLessThanOrEqual(layout.expandedWidth, width - ReaderDockLayout.margin * 2)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                XCTAssertEqual(layout.expandedWidth - 2 * ReaderDockLayout.padding,
                               3 * layout.step + layout.toolsWidth, accuracy: 0.001)
                XCTAssertEqual(layout.fullText || layout.overflowFullText, feed)
                if width >= 320 {
                    XCTAssertTrue(layout.translate && layout.summary)
                    XCTAssertEqual(layout.fullText, feed)
                    XCTAssertEqual(layout.toolsWidth, layout.step * (feed ? 3 : 2), accuracy: 0.001)
                }
            }
        }
        let pdf = ReaderDockLayout(width: 402, hasContents: true, hasText: false,
                                   fullText: false, hasSummary: false)
        XCTAssertEqual(pdf.toolsWidth, 0)
    }
}
