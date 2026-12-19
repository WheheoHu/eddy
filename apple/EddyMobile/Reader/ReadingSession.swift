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
    let token = UUID()
}

struct PageTarget {
    let page: Int
    let token = UUID()
}

private final class ReadingBatches: TranslationListener {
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
    private(set) var page = 0
    private(set) var pageTarget: PageTarget?
    private(set) var textTarget: ReadingTarget?
    private(set) var loading = true
    private var manualSwitch = false
    private var fullTextRequest: Task<RulesOnOpenView?, Never>?
    var switching: Bool { manualSwitch || fullTextRequest != nil }
    private(set) var failure: String?
    private(set) var savingStar = false
    private(set) var savingRead = false
    var starred: Bool
    var read: Bool
    var message: String?
    var progress: Double
    var finished: Bool { progress >= 1 }
    var pull: ReadingPull?
    var atTextEnd = false
    var reflow = false
    var language = ReadingLanguage.original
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
    var canTranslate: Bool { hasText && (canGenerateTranslation || translation?.segments.isEmpty == false) }
    var canSummarize: Bool { summary != nil || (hasText && canGenerateSummary) }
    var sourceURL: URL? {
        guard let url = itemURL, ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    private let itemURL: URL?
    private let isPDF: Bool
    @ObservationIgnored private var active = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var translationTask: Task<Void, Never>?
    @ObservationIgnored private var translationRun = 0
    @ObservationIgnored private var runSegments: [String: String] = [:]
    @ObservationIgnored private var batchUpdate: Task<Void, Never>?
    @ObservationIgnored private var targetLanguage = ""
    @ObservationIgnored private var translationFocus: String?
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var lastBlock: (id: String, offset: Int, atEnd: Bool)?
    @ObservationIgnored private var pendingWrite: Task<Void, Never>?
    @ObservationIgnored private var positionChanged = false

    init(engine: EddyEngine, item: ItemView, changed: @escaping () -> Void) {
        self.engine = engine
        self.itemID = item.id
        self.itemURL = item.url.flatMap(URL.init(string:))
        self.isPDF = item.format == .pdf
        self.starred = item.starred
        self.read = item.read
        self.progress = item.progress
        self.changed = changed
    }

    func open() async {
        active = true
        generation += 1
        let visit = generation
        if document == nil && pdf == nil {
            loading = true
            failure = nil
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
            } catch let EddyError.UpgradeRequired(reason) {
                guard current(visit) else { return }
                failure = reason
            } catch {
                guard current(visit) else { return }
                failure = "The document could not be loaded. Check your connection and try again."
            }
            guard current(visit) else { return }
            loading = false
            pdf = file
            install(body)
            guard hasText || file != nil else {
                document = nil
                if failure == nil { failure = "This item has no readable content on this device yet." }
                return
            }
        } else {
            // A feed can have acquired a new version while the list was
            // covering it. Keep the exact viewport when the hash still matches.
            if fullTextRequest == nil, document?.origin == .feed || document?.origin == .extracted,
               let latest = try? await engine.document(itemId: itemID),
               latest.contentHash != document?.contentHash {
                guard current(visit) else { return }
                install(latest)
            } else {
                guard current(visit) else { return }
                refreshAI()
            }
        }
        if !read && !savingRead { await setRead(true) }
        guard current(visit) else { return }
        await applyRules()
    }

    func applyRules(onlyFullText: Bool = false) async {
        guard active, !isPDF, hasText, !manualSwitch else { return }
        let fetch = fullTextRequest == nil && (try? engine.fullTextOnOpen(itemId: itemID)) == true
        if onlyFullText && !fetch { return }
        let visit = generation
        let hash = document?.contentHash
        // The core finishes a fetch even after SwiftUI cancels the visit.
        // Keep a single result for the next visit instead of requesting a
        // second fetch or translating an excerpt that's about to be replaced.
        if fetch {
            fullTextRequest = Task { [engine, itemID] in try? await engine.applyRules(itemId: itemID) }
        }
        let applied: RulesOnOpenView?
        if let fullTextRequest {
            applied = await fullTextRequest.value
            guard current(visit) else { return }
            self.fullTextRequest = nil
        } else {
            applied = try? await engine.applyRules(itemId: itemID)
        }
        guard let rules = applied, current(visit), !switching, document?.contentHash == hash else { return }
        if let full = rules.document, full.contentHash != hash {
            install(full)
            changed()
        }
        guard !onlyFullText else { return }
        if rules.translate, canTranslate, language == .original { choose(.bilingual) }
        if rules.summarize, canSummarize, summary == nil { summarize() }
    }

    private func current(_ visit: Int) -> Bool {
        active && visit == generation && !Task.isCancelled
    }

    func close() {
        active = false
        pull = nil
        generation += 1
        flush()
        stopTranslation()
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
        document = body
        let resume = try? engine.resumePoint(itemId: itemID)
        if let pdf {
            page = min(pdf.pageCount - 1, Int(resume?.page ?? 0))
            pageTarget = PageTarget(page: page)
            progress = Double(page + 1) / Double(pdf.pageCount)
        } else if let block = resume?.blockId {
            textTarget = ReadingTarget(block: block, offset: Int(resume?.offset ?? 0))
        } else {
            textTarget = nil
        }
        refreshAI()
    }

    // Saving one provider while the other is generating must not cancel it.
    func refreshAI(role: AiRoleView? = nil) {
        let ai = try? engine.aiSettings()
        if role != .translation {
            stopSummary()
            summaryFailure = nil
            canGenerateSummary = ai?.summaryProvider != nil && engine.hasAiRoleKey(role: .summary)
            summary = try? engine.cachedSummary(itemId: itemID)
        }
        guard role != .summary else { return }
        stopTranslation()
        targetLanguage = ai?.targetLanguage ?? ""
        canGenerateTranslation = ai?.translationProvider != nil && engine.hasAiRoleKey(role: .translation)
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
    }

    func switchVersion() async {
        guard active, !switching else { return }
        manualSwitch = true
        defer { manualSwitch = false }
        let visit = generation
        flush()
        do {
            let next = try await engine.setFullText(itemId: itemID, on: document?.origin != .extracted)
            guard current(visit) else { return }
            install(next)
            changed()
        } catch {
            if current(visit) { message = "Could not switch the article version. The current text is still available." }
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

    func setRead(_ value: Bool) async {
        guard active, !savingRead, read != value else { return }
        savingRead = true
        defer { savingRead = false }
        do {
            try await engine.setRead(itemId: itemID, read: value)
            read = value
            changed()
        } catch {
            if active { message = "Could not update the read status." }
        }
    }

    func jump(to block: String) {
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

    func report(page index: Int) {
        guard active, let pdf, index >= 0, index < pdf.pageCount else { return }
        progress = Double(index + 1) / Double(pdf.pageCount)
        guard index != page else { return }
        page = index
        scheduleWrite()
    }

    // Reflow, late illustrations and rotation can move the end of the text
    // without the reader scrolling. Update the ring without writing a locator.
    func updateViewport(offset: CGFloat, limit: CGFloat) {
        let end = limit <= 0 || offset >= limit - 1
        let fraction = end ? 1 : Double(max(0, offset) / limit)
        if atTextEnd != end { atTextEnd = end }
        if progress != fraction { progress = fraction }
    }

    func report(block: String, offset: Int) {
        guard active else { return }
        if translating, translationFocus != block {
            translationFocus = block
            engine.setTranslationFocus(itemId: itemID, blockId: block)
        }
        // The original PDF page is authoritative. Reading reflowed text must
        // never overwrite a page locator with an article position.
        guard !isPDF, !switching else { return }
        if lastBlock?.id == block, lastBlock?.offset == offset, lastBlock?.atEnd == atTextEnd { return }
        lastBlock = (block, offset, atTextEnd)
        scheduleWrite()
    }

    private func scheduleWrite() {
        positionChanged = true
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
        write(force: true)
        positionChanged = false
        changed()
    }

    private func write(force: Bool) {
        do {
            if let pdf {
                _ = try engine.recordPageProgress(itemId: itemID, page: UInt32(page),
                                                  pageCount: UInt32(pdf.pageCount), force: force)
            } else if let lastBlock {
                _ = try engine.recordProgress(itemId: itemID, blockId: lastBlock.id,
                                              offset: UInt32(clamping: lastBlock.offset), atEnd: lastBlock.atEnd, force: force)
            }
        } catch {
            if active { message = "Unable to save your reading position." }
        }
    }

    func choose(_ mode: ReadingLanguage, force: Bool = false) {
        guard active, mode == .original || (!switching && canTranslate) else { return }
        if showsPDF, mode != .original { toggleReflow() }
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
        runSegments = force ? [:] : translation?.segments ?? [:]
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
        translationTask = Task {
            defer {
                if current(visit), run == translationRun {
                    translating = false
                    clearBatches()
                }
            }
            do {
                guard current(visit) else { return }
                let result = try await engine.translate(itemId: itemID, force: force, listener: batches)
                guard current(visit), run == translationRun, result.contentHash == document?.contentHash else { return }
                translation = result
                translationRevision += 1
            } catch {
                guard current(visit), run == translationRun else { return }
                displayBatches(hash: hash)
                if translation?.segments.isEmpty != false { language = .original }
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

    func summarize(force: Bool = false) {
        guard active, !switching, hasText, canGenerateSummary, !summarizing, force || summary == nil else { return }
        summaryFailure = nil
        summarizing = true
        let visit = generation
        summaryTask = Task {
            defer { if current(visit) { summarizing = false } }
            do {
                guard current(visit) else { return }
                let result = try await engine.summarize(itemId: itemID, force: force)
                guard current(visit) else { return }
                summary = result
            } catch {
                if current(visit) { summaryFailure = "Couldn’t generate a summary. Check your provider and connection." }
            }
        }
    }

    private func stopTranslation() {
        translationRun += 1
        clearBatches()
        translationTask?.cancel()
        translationTask = nil
        if translating {
            engine.cancelTranslation(itemId: itemID)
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
