import EddyKit
import Observation
import PDFKit

enum ReadingLanguage: String, CaseIterable {
    case original = "Original"
    case bilingual = "Bilingual"
    case translation = "Translation"
}

struct ReadingTarget {
    let block: String
    var offset = 0
    /// Used only for local reflow. Only original UTF-16 offsets are synced.
    var translationOffset: Int?
    var resetting = false
    let token = UUID()
}

struct PageTarget {
    let page: Int
    let token = UUID()
}

final class ReadingBatches: TranslationListener {
    let receive: @MainActor @Sendable ([String: String]) -> Void
    init(_ receive: @escaping @MainActor @Sendable ([String: String]) -> Void) { self.receive = receive }
    func onBatch(segments: [String: String]) {
        Task { @MainActor in receive(segments) }
    }
}

/// One session per engine and item. Covering it with another pane suspends
/// reporting without dismantling the text view or losing its precise offset.
@MainActor
@Observable
final class ReadingSession {
    let engine: EddyEngine
    let itemID: String
    private let changed: () -> Void
    private(set) var document: DocumentView?
    private(set) var pdf: PDFDocument?
    private(set) var mediaSet: MediaSetView?
    private(set) var resolvingMedia = false
    private(set) var page = 0
    private(set) var pageTarget: PageTarget?
    private(set) var textTarget: ReadingTarget?
    private(set) var loading = true
    private var manualSwitch = false
    private var fullTextRequest: Task<RulesOnOpenView?, Never>?
    var switching: Bool { manualSwitch || fullTextRequest != nil }
    private(set) var failure: String?
    private(set) var canRecoverFullText = false
    private(set) var emptyFeedVersion = false
    private(set) var savingStar = false
    private(set) var savingRead = false
    var starred: Bool
    var readingState: ReadingState
    var message: String?
    var browser: BrowserLink?
    var progress: Double
    var finished: Bool { readingState == .read }
    var pull: ReadingPull?
    var atTextEnd = false
    var reflow = false
    var language = ReadingLanguage.original
    private(set) var paired = false
    private(set) var localSummaryAvailable = false
    private(set) var localTranslationAvailable = false
    private(set) var pendingTargetServer: Bool?
    var needsConfirmation: Bool { pendingTargetServer != nil }
    var preferred: ReadingLanguage {
        UserDefaults.standard.string(forKey: "reader.translationMode") == "Translation" ? .translation : .bilingual
    }
    private var manual: ReadingLanguage? {
        guard let hash = document?.contentHash, let raw = engine.readingMode(itemId: itemID, hash: hash) else { return nil }
        return ReadingLanguage(rawValue: raw)
    }

    private func remember(_ choice: ReadingLanguage) {
        guard let hash = document?.contentHash else { return }
        try? engine.rememberMode(itemId: itemID, hash: hash, mode: choice.rawValue)
    }

    func toggleTranslation() {
        if translating { pauseTranslation() }
        else if language != .original && translation?.complete == true { choose(.original) }
        else { choose(language == .original ? preferred : language) }
    }

    func confirmContinuation() {
        guard let pendingTargetServer else { return }
        choose(language == .original ? preferred : language, server: pendingTargetServer, acceptChange: true)
    }

    func translateAgain() {
        choose(language == .original ? preferred : language, force: true, server: pendingTargetServer)
    }

    func cancelProviderChange() {
        if needsConfirmation { message = nil }
        pendingTargetServer = nil
    }

    func pauseTranslation() {
        if let hash = document?.contentHash { displayBatches(hash: hash) }
        remember(language)
        stopTranslation()
    }
    var thread = ThreadViewOptions()
    var findRequest = 0
    var localPosition: ReadingTarget?
    var showRemoteResumeBanner = false
    var codeMenu: String?

    func saveSelection(_ text: String) async {
        do {
            _ = try await engine.saveSelection(body: text, sourceUrl: sourceURL?.absoluteString)
            changed()
            message = "Selection saved as note."
        } catch { message = "Could not save this selection." }
    }

    func setLanguage(_ language: String?, for blockID: String) async {
        do {
            try engine.setCodeLanguage(itemId: itemID, blockId: blockID, language: language)
            if let latest = try await engine.document(itemId: itemID), latest.contentHash == document?.contentHash {
                document = latest
                translationRevision += 1
            }
        } catch { message = "Could not update code highlighting." }
    }

    func returnToLocalPosition() {
        guard let localPosition else { return }
        thread = ThreadViewOptions()
        textTarget = ReadingTarget(block: localPosition.block, offset: localPosition.offset)
        showRemoteResumeBanner = false
        // The viewport may still point at the remote block until TextKit
        // finishes rebuilding. Do not let a pending write save that instead.
        atTextEnd = false
        report(block: localPosition.block, offset: localPosition.offset)
    }

    private(set) var translation: TranslationView?
    private(set) var summary: SummaryView?
    private(set) var translating = false
    private(set) var summarizing = false
    private(set) var summaryFailure: String?
    private(set) var canGenerateSummary = false
    private(set) var canGenerateTranslation = false
    private(set) var translationRevision = 0
    var showsPDF: Bool { pdf != nil && !reflow }
    var hasText: Bool { document?.blocks.isEmpty == false }
    var isMedia: Bool { isMediaLink || mediaSet != nil }
    var hasMedia: Bool { mediaSet?.items.isEmpty == false }
    var canTranslate: Bool { hasText && (canGenerateTranslation || translation?.segments.isEmpty == false) }
    var canSummarize: Bool { summary != nil || (hasText && canGenerateSummary) }
    var sourceURL: URL? {
        guard let url = itemURL, BrowserLink(url) != nil else { return nil }
        return url
    }

    enum FullTextAction: String {
        case showFullText = "Show Full Text"
        case showFeed = "Show Feed Text"
        case refresh = "Refresh Full Text"
    }

    var fullTextAction: FullTextAction? {
        guard isFeed, !isPDF, sourceURL != nil, hasText else { return nil }
        guard document?.origin == .extracted else { return .showFullText }
        return emptyFeedVersion ? .refresh : .showFeed
    }

    private let itemURL: URL?
    private let isPDF: Bool
    private let isFeed: Bool
    private let isMediaLink: Bool
    @ObservationIgnored private var active = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var translationRun = 0
    @ObservationIgnored private var runSegments: [String: String] = [:]
    @ObservationIgnored private var batchUpdate: Task<Void, Never>?
    @ObservationIgnored private var targetLanguage = ""
    @ObservationIgnored private var translationCache: MobileModel.TranslationCache?
    @ObservationIgnored private var summaryCache: MobileModel.SummaryCache?
    @ObservationIgnored private var translationFocus: String?
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var lastBlock: (id: String, offset: Int, atEnd: Bool)?
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    @ObservationIgnored private var positionChanged = false
    @ObservationIgnored private var measuredInitialPage = false

    init(engine: EddyEngine, item: ItemView, changed: @escaping () -> Void) {
        self.engine = engine
        self.itemID = item.id
        self.itemURL = item.url.flatMap(URL.init(string:))
        self.isPDF = item.format == .pdf
        self.isFeed = item.kind == .feed
        self.isMediaLink = item.url.map(isMediaUrl(url:)) == true
        self.starred = item.starred
        self.readingState = item.readingState
        self.progress = item.progress
        self.changed = changed
    }

    // A compact list can cover the article before even its first load finishes.
    // Only the item's lifetime owns that load and the translations it starts.
    func setVisible(_ visible: Bool) {
        guard visible else { flush(); return }
        guard !active, opening == nil else { return }
        opening = Task {
            guard !Task.isCancelled else { return }
            await open()
            if !Task.isCancelled { opening = nil }
        }
    }

    func open() async {
        active = true
        guard !resolvingMedia else { return }
        generation += 1
        let visit = generation
        if isMedia {
            // A forced refresh may have been interrupted by closing the pane.
            loading = mediaSet == nil
            if mediaSet == nil { await loadMedia(force: false, visit: visit) }
            return
        }
        if document == nil && pdf == nil {
            loading = true
            failure = nil
            canRecoverFullText = false
            var file: PDFDocument?
            if isPDF, let path = try? await engine.contentFile(itemId: itemID) {
                guard current(visit) else { return }
                if let pages = PDFDocument(url: URL(fileURLWithPath: path)), !pages.isLocked, pages.pageCount > 0 {
                    file = pages
                }
            }
            var body: DocumentView?
            do {
                body = try await engine.document(itemId: itemID)
                guard current(visit) else { return }
                canRecoverFullText = isFeed && !isPDF && sourceURL != nil && body?.blocks.isEmpty != false
            } catch let EddyError.UpgradeRequired(message: reason) {
                guard current(visit) else { return }
                failure = reason
            } catch {
                guard current(visit) else { return }
                canRecoverFullText = isFeed && !isPDF && sourceURL != nil
                failure = "The document could not be loaded. Check your connection and try again."
            }
            pdf = file
            guard body?.blocks.isEmpty == false || file != nil else {
                // A link-only feed still has a valid version. Run its rules
                // before deciding there's nothing to read, even on older items.
                if canRecoverFullText {
                    loading = false
                    emptyFeedVersion = body?.origin == .feed
                    await applyRules()
                } else {
                    // A saved page may resolve to an album even when its URL
                    // isn't itself a recognizable media link.
                    if !isPDF { await loadMedia(force: false, visit: visit) }
                    guard current(visit), !isMedia else { return }
                    loading = false
                    if failure == nil { failure = "This item has no readable content on this device yet." }
                }
                return
            }
            loading = false
            install(body)
        } else {
            // A feed can have acquired a new version while the list was
            // covering it. Keep the exact viewport when the hash still matches.
            if fullTextRequest == nil, document?.origin == .feed || document?.origin == .extracted,
               let latest = try? await engine.document(itemId: itemID),
               !latest.blocks.isEmpty, latest.contentHash != document?.contentHash {
                guard current(visit) else { return }
                install(latest)
            } else {
                guard current(visit) else { return }
                refreshAI()
            }
        }
        guard current(visit) else { return }
        await applyRules()
    }

    func reloadMedia(force: Bool = true) async {
        guard active, isMedia, !resolvingMedia else { return }
        await loadMedia(force: force, visit: generation)
    }

    private func loadMedia(force: Bool, visit: Int) async {
        resolvingMedia = true
        loading = true
        defer {
            if generation == visit {
                resolvingMedia = false
                loading = false
            }
        }
        let resolved = try? await engine.resolveMedia(itemId: itemID, force: force)
        guard current(visit) else { return }
        guard let resolved, resolved.status == .ready, !resolved.items.isEmpty else {
            // Preserve document errors for unsuccessful speculative lookups.
            if isMedia {
                mediaSet = resolved ?? MediaSetView(status: .failed, items: [], thumbnail: nil)
            }
            return
        }
        mediaSet = resolved
        failure = nil
        loading = false
        if !finished { _ = await markRead() }
    }

    func applyRules() async {
        guard active, !isPDF, !isMedia, hasText || canRecoverFullText, !manualSwitch else { return }
        let visit = generation
        let hash = document?.contentHash
        // This hint only controls the spinner. A background fetch could
        // already have finished between reading the document and checking it.
        if fullTextRequest == nil, !hasText || (try? engine.fullTextOnOpen(itemId: itemID)) == true {
            fullTextRequest = Task { [engine, itemID] in
                try? await engine.applyReaderRules(itemId: itemID, shown: hash)
            }
        }
        let applied: RulesOnOpenView?
        if let fullTextRequest {
            applied = await fullTextRequest.value
            guard current(visit) else { return }
            self.fullTextRequest = nil
        } else {
            applied = try? await engine.applyReaderRules(itemId: itemID, shown: hash)
        }
        guard current(visit), !switching, document?.contentHash == hash else { return }
        guard let rules = applied else {
            if !hasText { failure = Self.fetchFailed }
            return
        }
        if let full = rules.document, !full.blocks.isEmpty, full.contentHash != hash {
            install(full)
            changed()
        } else if !hasText {
            if rules.fullTextError != nil { failure = Self.fetchFailed }
            return
        }
        guard current(visit) else { return }
        if rules.translate, manual == nil, canTranslate, language == .original { choose(preferred, automatic: true) }
        if rules.summarize, canSummarize, summary == nil { summarize(automatic: true) }
    }

    private func current(_ visit: Int) -> Bool {
        active && visit == generation && !Task.isCancelled
    }

    func close(erased: Bool = false) {
        active = false
        resolvingMedia = false
        opening?.cancel()
        opening = nil
        pull = nil
        generation += 1
        if erased {
            pendingWrite?.cancel()
            fullTextRequest?.cancel()
            translationTask?.cancel()
            translating = false
        } else {
            flush()
        }
        stopTranslation(leaving: true)
        stopSummary()
    }

    private func install(_ body: DocumentView?) {
        // The engine has switched content hashes. Never write the old
        // document's pending offset against the newly installed version.
        pendingWrite?.cancel()
        pendingWrite = nil
        positionChanged = false
        lastBlock = nil
        pull = nil
        atTextEnd = false
        canRecoverFullText = false
        measuredInitialPage = false
        failure = nil
        thread = ThreadViewOptions()
        language = .original
        cancelProviderChange()
        document = body
        if body?.origin == .feed {
            emptyFeedVersion = body?.blocks.isEmpty == true
        } else if isFeed, body?.origin == .extracted {
            // On reopen or after sync we may never have seen the feed version.
            // Never offer to replace a readable article with an empty one.
            emptyFeedVersion = (try? engine.hasFeedContent(itemId: itemID)) != true
        }
        let resume = try? engine.resumePoint(itemId: itemID)
        showRemoteResumeBanner = pdf == nil && resume?.fromOtherDevice == true && resume?.blockId != nil
        localPosition = resume?.localBlockId.flatMap { id in
            guard body?.blocks.contains(where: { $0.id == id }) == true else { return nil }
            return ReadingTarget(block: id, offset: Int(resume?.localOffset ?? 0))
        }
        if let pdf {
            page = min(pdf.pageCount - 1, Int(resume?.page ?? 0))
            pageTarget = PageTarget(page: page)
            progress = pageFraction(page, count: pdf.pageCount)
            if pdf.pageCount == 1 && !finished { write(force: true) }
        } else if let block = resume?.blockId {
            textTarget = ReadingTarget(block: block, offset: Int(resume?.offset ?? 0))
        } else {
            textTarget = nil
        }
        refreshAI()
    }

    // A late initial library snapshot must not interrupt an already matching run.
    func refreshTranslationCache(_ next: MobileModel.TranslationCache?) {
        guard active, !loading, let next, next != translationCache else { return }
        refreshAI(role: .translation)
    }

    func refreshSummaryCache(_ next: MobileModel.SummaryCache?) {
        guard active, !loading, let next, next != summaryCache else { return }
        refreshAI(role: .summary)
    }

    // Saving one provider while the other is generating must not cancel it.
    func refreshAI(role: AiRoleView? = nil) {
        paired = (try? engine.status().mode) == .server
        let ai = try? engine.aiSettings()
        if role != .translation {
            summaryCache = ai.map { .init(language: $0.summaryLanguage, paired: paired) }
            stopSummary()
            summaryFailure = nil
            localSummaryAvailable = ai?.localSummaryEnabled == true && ai?.summaryProvider != nil && engine.hasAiRoleKey(role: .summary)
            canGenerateSummary = paired || localSummaryAvailable
            summary = try? engine.cachedSummary(itemId: itemID)
        }
        guard role != .summary else { return }
        translationCache = ai.map { .init(language: $0.targetLanguage, glossary: $0.glossary, paired: paired) }
        stopTranslation(leaving: true)
        targetLanguage = ai?.targetLanguage ?? ""
        localTranslationAvailable = ai?.localTranslationEnabled == true && ai?.translationProvider != nil && engine.hasAiRoleKey(role: .translation)
        canGenerateTranslation = paired || localTranslationAvailable
        let cached = try? engine.cachedTranslation(itemId: itemID)
        // The latest complete translation can be in a previous target
        // language. Keep it readable when this device has no provider.
        let matchesTarget = !canGenerateTranslation || cached?.targetLanguage == targetLanguage
        let matching = matchesTarget && cached?.contentHash == document?.contentHash ? cached : nil
        if matching != translation {
            translation = matching
            translationRevision += 1
        }
        if translation?.segments.isEmpty != false { language = .original }
        else if let manual { language = manual }
    }

    private static let fetchFailed = "Couldn’t load the full article. Try again or open the original page."

    /// Explicitly retry even if the automatic attempt already ran this
    /// session. Prefer a previous extraction when returning from feed text.
    func loadFullText() async {
        guard active, canRecoverFullText, !switching, !loading else { return }
        manualSwitch = true
        let visit = generation
        let body: DocumentView?
        if emptyFeedVersion && failure == nil {
            body = try? await engine.setFullText(itemId: itemID, on: true)
        } else {
            body = try? await engine.fetchFullText(itemId: itemID)
        }
        manualSwitch = false
        guard current(visit) else { return }
        guard let body, !body.blocks.isEmpty else {
            failure = Self.fetchFailed
            return
        }
        install(body)
        changed()
        if current(visit) { await applyRules() }
    }

    func switchVersion() async {
        guard active, !switching, let action = fullTextAction else { return }
        manualSwitch = true
        let visit = generation
        flush()
        do {
            let next: DocumentView
            if action == .refresh {
                next = try await engine.fetchFullText(itemId: itemID)
            } else {
                next = try await engine.setFullText(itemId: itemID, on: action == .showFullText)
            }
            manualSwitch = false
            guard current(visit) else { return }
            // Keep the viewport and any running translation on an unchanged refresh.
            if action == .refresh {
                guard !next.blocks.isEmpty else {
                    message = Self.fetchFailed
                    return
                }
                if next.contentHash == document?.contentHash { return }
            }
            if next.blocks.isEmpty {
                // The feed may have changed since the article was installed.
                emptyFeedVersion = next.origin == .feed
                install(nil)
                canRecoverFullText = sourceURL != nil && isFeed
            } else {
                install(next)
            }
            changed()
            if next.origin == .extracted { await applyRules() }
        } catch {
            manualSwitch = false
            guard current(visit) else { return }
            message = action == .refresh
                ? "Could not refresh the full text. The current article is still available."
                : "Could not switch the article version. The current text is still available."
        }
    }

    func toggleStar() async {
        guard active, !savingStar else { return }
        savingStar = true
        defer { savingStar = false }
        let target = !starred
        do {
            try await engine.setStarred(itemId: itemID, starred: target)
            starred = target
            if active { Haptics.light() }
            changed()
        } catch {
            if active { message = "Could not update the star." }
        }
    }

    func markRead() async -> Bool {
        await mark(.read)
    }

    func markUnread() async -> Bool {
        await mark(.unread)
    }

    // Preserve a pending locator on completion. A reset must run after all
    // older writes and discard any still-debounced position.
    private func mark(_ state: ReadingState) async -> Bool {
        guard active, !savingRead else { return false }
        savingRead = true
        defer { savingRead = false }
        if state == .read {
            flush()
        } else {
            pendingWrite?.cancel()
            pendingWrite = nil
            positionChanged = false
            lastBlock = nil
        }
        await writing?.value
        do {
            try await Task.detached(priority: .userInitiated) { [engine, itemID] in
                if state == .read { try engine.markRead(itemIds: [itemID]) }
                else { try engine.markUnread(itemIds: [itemID]) }
            }.value
            readingState = state
            progress = state == .read ? 1 : 0
            if state == .unread {
                showRemoteResumeBanner = false
                localPosition = nil
                if showsPDF {
                    page = 0
                    pageTarget = PageTarget(page: 0)
                } else if let first = document?.blocks.first {
                    textTarget = ReadingTarget(block: first.id, resetting: true)
                }
            }
            changed()
            return true
        } catch {
            if active { message = "Could not update the read status." }
            return false
        }
    }

    func jump(to block: String) {
        if let blocks = document?.blocks, thread.project(blocks).fallback[block] != nil { thread = ThreadViewOptions() }
        if pdf != nil { reflow = true }
        textTarget = ReadingTarget(block: block)
    }

    func showPage(_ index: Int) {
        guard let pdf, index >= 0, index < pdf.pageCount else { return }
        reflow = false
        pageTarget = PageTarget(page: index)
        report(page: index)
    }

    func toggleReflow() {
        if showsPDF {
            if let pages = document?.pages, pages.indices.contains(page) {
                textTarget = ReadingTarget(block: pages[page])
            }
            reflow = true
        } else {
            showPage(page)
        }
    }

    private func pageFraction(_ page: Int, count: Int) -> Double {
        page == count - 1 ? 1 : Double(page) / Double(count)
    }

    func report(page index: Int) {
        guard active, !savingRead, let pdf, index >= 0, index < pdf.pageCount else { return }
        progress = pageFraction(index, count: pdf.pageCount)
        guard index != page else { return }
        page = index
        scheduleWrite(atEnd: index == pdf.pageCount - 1)
    }

    // Reflow, late illustrations and rotation can move the end of the text
    // without the reader scrolling. Update the ring without writing a locator.
    func updateViewport(offset: CGFloat, limit: CGFloat) {
        let end = limit <= 0 || offset >= limit - 1
        let fraction = end ? 1 : Double(max(0, offset) / limit)
        if atTextEnd != end { atTextEnd = end }
        if progress != fraction { progress = fraction }
    }

    // Only the initial viewport can finish an article without a gesture.
    // Reflowing a finished page or resetting it to unread is not a new visit.
    func reportInitialViewport() {
        guard !measuredInitialPage, !switching, let first = document?.blocks.first else { return }
        measuredInitialPage = true
        if atTextEnd && !finished {
            report(block: textTarget?.block ?? first.id, offset: textTarget?.offset ?? 0)
        }
    }

    func report(block: String, offset: Int) {
        guard active else { return }
        if translating, translationFocus != block {
            translationFocus = block
            engine.setTranslationFocus(itemId: itemID, blockId: block)
        }
        // The original PDF page is authoritative. Reading reflowed text must
        // never overwrite a page locator with an article position.
        guard !isPDF, !switching, !savingRead else { return }
        // Reaching the last source block also finishes an item in the engine.
        // A collapsed view can put it on screen before any of the replies are read.
        if (thread.opOnly || !thread.collapsed.isEmpty) && (atTextEnd || block == document?.blocks.last?.id) { return }
        if lastBlock?.id == block, lastBlock?.offset == offset, lastBlock?.atEnd == atTextEnd { return }
        lastBlock = (block, offset, atTextEnd)
        scheduleWrite(atEnd: atTextEnd)
    }

    private func scheduleWrite(atEnd: Bool) {
        positionChanged = true
        if atEnd && !finished {
            flush()
            return
        }
        guard pendingWrite == nil else { return }
        pendingWrite = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.pendingWrite = nil
            self.write(force: false)
        }
    }

    func flush() {
        pendingWrite?.cancel()
        pendingWrite = nil
        guard positionChanged else { return }
        positionChanged = false
        write(force: true)
    }

    // Snapshot UIKit state here. Serialize the immutable writes off the UI
    // thread so a delayed scroll sample cannot overtake the final position.
    @ObservationIgnored private(set) var writing: Task<Void, Never>?

    private func write(force: Bool) {
        let count = pdf?.pageCount
        let hash = document?.contentHash
        let previous = writing
        writing = Task { [engine, itemID, page, lastBlock] in
            await previous?.value
            do {
                let value = try await Task.detached(priority: .utility) { () throws -> Double? in
                    if let count {
                        return try engine.recordPageProgress(itemId: itemID, page: UInt32(page),
                                                             pageCount: UInt32(count), force: force)
                    }
                    guard let lastBlock, let hash else { return nil }
                    return try engine.recordProgressVersioned(itemId: itemID, expectedHash: hash, blockId: lastBlock.id,
                                                               offset: UInt32(clamping: lastBlock.offset),
                                                               atEnd: lastBlock.atEnd, force: force)
                }.value
                guard let value else { return }
                let old = readingState
                if !finished { readingState = value >= 1 ? .read : (value > 0 ? .reading : .unread) }
                if force || readingState != old { changed() }
            } catch {
                if active { message = "Unable to save your reading position." }
            }
        }
    }

    func choose(_ mode: ReadingLanguage, force: Bool = false, automatic: Bool = false, server: Bool? = nil, acceptChange: Bool = false) {
        guard active, mode == .original || (!switching && canTranslate) else { return }
        if showsPDF, mode != .original { toggleReflow() }
        if !automatic {
            remember(mode)
            if mode != .original { UserDefaults.standard.set(mode.rawValue, forKey: "reader.translationMode") }
        }
        cancelProviderChange()
        language = mode
        if mode == .original {
            stopTranslation()
            return
        }
        guard canGenerateTranslation, !translating, force || translation?.complete != true,
              let hash = document?.contentHash else { return }
        translating = true
        let visit = generation
        translationRun += 1
        let run = translationRun
        // Continue may keep a partial translation. A forced retry must not
        // mix paragraphs left by a previous model with the incoming batches.
        if force {
            translation = nil
            translationRevision += 1
        }
        runSegments = translation?.segments ?? [:]
        translationFocus = lastBlock?.id ?? textTarget?.block
        if let translationFocus { engine.setTranslationFocus(itemId: itemID, blockId: translationFocus) }
        let batches = ReadingBatches { [weak self] segments in
            guard let self, current(visit), run == translationRun, translating else { return }
            runSegments.merge(segments) { _, new in new }
            // Cached batches can arrive all at once. Avoid rebuilding the
            // TextKit document once per batch, especially for a long book.
            if batchUpdate == nil {
                batchUpdate = Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard self.current(visit), run == self.translationRun, self.translating else { return }
                    self.displayBatches(hash: hash)
                }
            }
        }
        let previous = translationTask
        translationTask = Task {
            await previous?.value
            defer {
                if current(visit), run == translationRun {
                    translating = false
                    translationTask = nil
                    clearBatches()
                }
            }
            do {
                guard current(visit), run == translationRun else { return }
                let result = try await engine.translateRouted(itemId: itemID, force: force, automatic: automatic,
                                                              server: server, acceptChange: acceptChange, listener: batches)
                guard current(visit), run == translationRun, result.contentHash == document?.contentHash else { return }
                translation = result
                translationRevision += 1
            } catch {
                guard current(visit), run == translationRun else { return }
                displayBatches(hash: hash)
                if translation?.segments.isEmpty != false { language = .original }
                guard !automatic else { return }
                if case let EddyError.ProviderChanged(targetServer: targetServer, message: _) = error {
                    pendingTargetServer = targetServer
                    message = "The model changed. Continue with the new model or translate again from the beginning?"
                    return
                }
                message = "Translation stopped. Check your provider and connection, then try again from Translate."
            }
        }
    }

    private func displayBatches(hash: String) {
        batchUpdate = nil
        guard !runSegments.isEmpty, hash == document?.contentHash else { return }
        translation = TranslationView(contentHash: hash, targetLanguage: targetLanguage,
                                      segments: runSegments, cached: false, complete: false)
        translationRevision += 1
    }

    private func clearBatches() {
        batchUpdate?.cancel()
        batchUpdate = nil
        runSegments.removeAll()
    }

    func summarize(force: Bool = false, automatic: Bool = false, server: Bool? = nil) {
        guard active, !switching, hasText, canGenerateSummary, !summarizing, force || summary == nil else { return }
        summaryFailure = nil
        summarizing = true
        let visit = generation
        summaryTask = Task {
            defer { if current(visit) { summarizing = false } }
            do {
                guard current(visit) else { return }
                let result = try await engine.summarizeRouted(itemId: itemID, force: force, automatic: automatic, server: server)
                guard current(visit) else { return }
                summary = result
            } catch {
                if current(visit) { summaryFailure = "Couldn’t generate a summary. Check your provider and connection." }
            }
        }
    }

    private func stopTranslation(leaving: Bool = false) {
        cancelProviderChange()
        translationRun += 1
        clearBatches()
        // Keep the UniFFI future alive until it sends the explicit Stop
        // and persists the last batch. Leaving a paired job never sends Stop.
        if leaving { translationTask = nil }
        if translating {
            if leaving { engine.leaveTranslation(itemId: itemID) }
            else { engine.cancelTranslation(itemId: itemID) }
            if translation == nil { language = .original }
        }
        translating = false
    }

    private func stopSummary() {
        summaryTask?.cancel()
        summaryTask = nil
        summarizing = false
    }
}
