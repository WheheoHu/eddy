import EddyKit
import SwiftUI

private extension EnvironmentValues {
    @Entry var readerPalette = ReaderPalette.standard
}

/// What a swipe to the right leads back to from the reader: something
/// that comes in over it, following the fingers.
struct ReaderBack {
    /// How far the fingers move before letting go goes back.
    var commit: CGFloat
    /// The fingers have moved this far; nil when they let go short of that.
    var follow: (CGFloat?) -> Void
    var go: () -> Void
}

/// One item, read: renderer choice, reading mode, translation, summary,
/// typography, progress and resume. Used by both app modes.
struct ReaderPane: View {
    @Environment(AppModel.self) private var model
    let itemID: String
    @Binding var scrollTarget: ScrollTarget?
    /// A page to show in a PDF (outline jumps from the contents column).
    var pageTarget: PageTarget?
    /// Opens another item (a chapter a book link points to).
    var openItem: ((String) -> Void)?
    /// Shows or hides a contents panel beside the reader; the toggle leads
    /// the reader's toolbar.
    var showContents: Binding<Bool>?
    /// The chapters, articles or shelf items around this one.
    var neighbors: Neighbors?
    /// Open at the end of the text instead of the resume point: a previous
    /// chapter, reached by reading backwards.
    var startAtEnd = false
    /// The side the text comes in from: where this item lies from the one
    /// read before it.
    var arrival: ArrivalSide = .below
    /// Left in the text goes back a column, as Esc does, instead of up a
    /// page: Three-Pane's columns are levels the arrows move between.
    var leftLeaves = false
    /// Esc in the text: focus goes back a column.
    var onEscape: (() -> Void)?
    /// Keyboard focus belongs in the reader; its view takes it.
    var focused = false
    /// The reader's view took focus, by a click or by `focused`.
    var onFocus: (() -> Void)?
    /// What lies behind the reader, for a swipe to the right where the
    /// reader has nothing of its own that way; nil where nothing does.
    var onBack: ReaderBack?
    /// The reader's strip leads the window: it leaves room for the window's
    /// buttons.
    var stripLeads = false
    /// What comes first in the reader's strip: the way back, or the button
    /// that closes what is open.
    var stripLeading: AnyView?

    @State private var document: DocumentView?
    @State private var pdfURL: URL?
    @State private var resumePage: PageTarget?
    @State private var lastPage: (page: Int, count: Int)?
    @State private var readerActive = false
    @State private var readerGeneration: Int?
    @State private var loading = true
    @State private var loadError: String?
    @State private var needsUpgrade = false
    @State private var switchingFullText = false
    /// The rules are fetching the full text the item opened without.
    @State private var fetchingFullText = false
    @State private var rulesRevision = 0
    /// The summary and translation the rules opened for this item; the
    /// next one gets its own.
    @State private var summaryByRule = false
    @State private var translationByRule = false
    @State private var rendererID = RendererRegistry.article.id
    @State private var mode: ReadingMode = .original
    /// What "Translate" (⌥A) turns on: the way it was last shown.
    @AppStorage("reader.translationMode") private var lastTranslationMode: ReadingMode = .bilingual
    @State private var translations: [String: String] = [:]
    /// The whole text is translated; otherwise translating resumes.
    @State private var translationComplete = false
    @State private var translating = false
    /// A translation was cancelled or failed part-way; it can continue.
    @State private var translationStopped = false
    @State private var pauseBannerDismissed = false
    /// nil means no confirmation is pending. false explicitly means Local.
    private var providerChanged: Bool { pendingServer != nil }
    @State private var pendingServer: Bool?
    @State private var summaryServer: Bool?
    private var paired: Bool { model.status?.mode == .server }
    private var rememberedMode: ReadingMode? {
        guard let hash = document?.contentHash, let raw = model.engine?.readingMode(itemId: itemID, hash: hash) else { return nil }
        return ReadingMode(rawValue: raw)
    }

    private func remember(_ value: ReadingMode) {
        translationByRule = false
        guard !showingWeb, let hash = document?.contentHash else { return }
        try? model.engine?.rememberMode(itemId: itemID, hash: hash, mode: value.rawValue)
    }

    private var manualMode: Binding<ReadingMode> {
        Binding(get: { showingWeb ? webMode : mode }, set: { value in
            if showingWeb {
                showWebTranslation(value)
                return
            }
            // Restoring another article must leave the device's default layout alone.
            if value != .original { lastTranslationMode = value }
            remember(value)
            mode = value
        })
    }
    /// Batches wait here so the text is rebuilt at most every 0.6 s.
    @State private var pendingTranslations: [String: String] = [:]
    @State private var flushScheduled = false
    @State private var translationRun: Task<Void, Never>?
    /// Bumped by each start and cancel; a run finishing late leaves the
    /// banner to the newer one.
    @State private var translationGeneration = 0
    /// Bumped whenever `translations` changes so the article cache rebuilds
    /// even when a retry produces the same segment count.
    @State private var translationRevision = 0
    /// Translates the web page in place; the reflowed text has its own.
    @State private var webTranslator: WebTranslator?
    @State private var webMode: ReadingMode = .original
    @State private var showSummary = false
    /// Bumped to force-regenerate the current item's summary.
    @State private var summaryRegenerateToken = 0
    @State private var showType = false
    @State private var resumeNote: ResumePointView?
    @State private var localResumePosition: ScrollTarget?
    @State private var lastPosition: (hash: String, block: String, offset: Int, atEnd: Bool)?
    /// A pending scroll report or reflow must not undo Mark as Unread.
    @State private var progressReset = false
    @State private var cache = ArticleCache()
    /// The item's text has yet to arrive (`ReaderMotion`).
    @State private var arriving = Arriving()
    /// Bumped when a code block's language is changed, so the text is
    /// rebuilt from the re-highlighted document.
    @State private var codeEdits = 0
    /// Discussion threads: show only main post + OP's replies.
    @State private var showTags = false
    @State private var opOnly = false
    /// Discussion threads: block IDs of collapsed `CommentHeader`s.
    @State private var collapsedComments: Set<String> = []
    @State private var paneHeight: CGFloat = 600
    @State private var paneWidth: CGFloat = 800
    /// Where the next renderer slides in from.
    @State private var rendererArrival: Edge = .trailing
    /// Pages links led to, over the item; the last is on screen.
    @State private var links: [LinkedPage] = []
    @AppStorage("reader.openLinksInApp") private var openLinksInApp = true

    @AppStorage("reader.fontSize") private var fontSize = 17.0
    @AppStorage(ReaderFonts.latinKey) private var latinFont = ReaderFonts.systemSans
    @AppStorage(ReaderFonts.cjkKey) private var cjkFont = ReaderFonts.systemSans
    @AppStorage(ReaderFonts.spacingKey) private var cjkLatinSpacing = true
    @AppStorage(ReaderFonts.justifyKey) private var justify = false
    @AppStorage(ReaderPageMargin.storageKey) private var pageMargin: ReaderPageMargin = .defaultPreset
    @AppStorage("reader.lineHeight") private var lineHeight = 1.45
    @AppStorage("reader.appearance") private var appearance: ReaderAppearance = .app
    @AppStorage("viewer.muted") private var muted = true
    @Environment(\.colorScheme) private var appScheme
    @Environment(\.openURL) private var openURL

    private var style: ReaderStyle {
        ReaderStyle(fontSize: fontSize, fonts: ReaderFonts(latin: latinFont, cjk: cjkFont, spacing: cjkLatinSpacing), justify: justify, lineHeight: lineHeight, pageMargin: pageMargin)
    }

    /// The content's own scheme; the toolbar keeps the app's.
    private var scheme: ColorScheme { appearance.scheme(in: appScheme) }
    private var palette: ReaderPalette { appearance.palette(in: appScheme) }
    private var appPalette: ReaderPalette { ReaderAppearance.app.palette(in: appScheme) }
    private var showsWebSurface: Bool { covered || showingWeb }

    private var item: ItemView? { model.item(itemID) }
    private var inGallery: Bool { item.map(model.inGallery) ?? false }
    private var showingMedia: Bool { rendererID == RendererRegistry.media.id }
    /// The web page is on screen: chosen, or standing in for text there
    /// isn't any of.
    private var showingWeb: Bool {
        guard !showingMedia, rendererID != RendererRegistry.pdf.id, item?.webURL != nil else { return false }
        return rendererID == RendererRegistry.web.id || (document == nil && !loading && item?.kind != .feed && !needsUpgrade)
    }
    var body: some View {
        VStack(spacing: 0) {
            strip
            pane
        }
        .task(id: itemID) {
            guard !Task.isCancelled else { return }
            readerGeneration = model.profileGeneration
            readerActive = true
            await load()
        }
        .onDisappear(perform: flush)
        // Marked unread while open: where it was read to until then is
        // forgotten, so leaving doesn't put that position back. Reading on
        // from here is a position again.
        .onChange(of: model.unreadMark) { _, mark in
            guard mark?.items.contains(itemID) == true else { return }
            resumeNote = nil
            localResumePosition = nil
            lastPosition = nil
            lastPage = nil
            progressReset = true
        }
        .onChange(of: scrollTarget) { progressReset = false }
        .onChange(of: model.readerCommand) { _, request in
            guard let command = request?.value, command.itemID == itemID else { return }
            model.readerCommand = nil
            perform(command.action)
        }
        .onChange(of: model.fullTextRulesVersion) {
            guard model.fullTextRulesSourceID == nil || model.fullTextRulesSourceID == item?.sourceId else { return }
            Task { await applyRules() }
        }
        .onChange(of: model.translationRulesVersion) {
            guard model.translationRulesSourceID == nil || model.translationRulesSourceID == item?.sourceId else { return }
            Task { await applyRules(refreshTranslation: true) }
        }
        .onChange(of: model.translationCacheKey) {
            resetTranslation(preserveMode: true)
        }
        .onChange(of: model.summaryCacheKey) { old, new in
            summaryByRule = false
            summaryServer = nil
            if old.language != new.language {
                for index in links.indices { links[index].summary = nil }
            }
        }
        .onChange(of: mode) { _, new in
            guard !showingWeb else { return }
            guard new != .original else {
                cancelTranslation()
                return
            }
            // Translations show in the reflowed text.
            if rendererID == RendererRegistry.pdf.id {
                guard document?.blocks.isEmpty == false else {
                    model.message = "This PDF has no text to translate."
                    mode = .original
                    return
                }
                rendererID = RendererRegistry.article.id
            }
            if !translationComplete, !translating, !translationStopped { startTranslation() }
        }
        // Live pages require their own explicit request. The article keeps
        // its layout and pause state while its web page is visible.
        .onChange(of: rendererID) { old, new in
            // Lists wait for the slide between text and page to finish.
            model.holdLists(for: 0.4)
            if new == RendererRegistry.web.id {
                if translating {
                    remember(mode)
                    leaveTranslation()
                    translationStopped = true
                }
                webMode = .original
            } else if old == RendererRegistry.web.id {
                webTranslator?.cancel()
                webMode = .original
                if new == RendererRegistry.article.id, mode != .original,
                   !translationComplete, !translating, !translationStopped { startTranslation() }
            }
        }
        // A PDF's outline names pages; the reflowed text goes to the entry's
        // own heading, or else to where the page starts.
        .onChange(of: pageTarget) { _, target in
            guard let target, rendererID == RendererRegistry.article.id else { return }
            if let block = target.block {
                scrollTarget = ScrollTarget(blockID: block)
            } else if let pages = document?.pages, pages.indices.contains(target.page) {
                scrollTarget = ScrollTarget(blockID: pages[target.page])
            }
        }
    }

    /// A link slides over the base renderer with its own appearance. Keep
    /// the article and its panels in the reader's colors behind it.
    private var pane: some View {
        let web = showingWeb
        let panePalette = web ? appPalette : palette
        return ZStack {
            VStack(spacing: 0) {
                if showSummary {
                    SummaryPanel(
                        id: "\(itemID)#\(document?.contentHash ?? "")",
                        maxHeight: paneHeight * 0.4,
                        regenerateToken: summaryRegenerateToken,
                        cached: { (try? model.engine?.cachedSummary(itemId: itemID)) ?? nil },
                        summarize: { force in
                            try await model.engine?.summarizeRouted(itemId: itemID, force: force,
                                automatic: summaryByRule && !force, server: summaryServer)
                        },
                        close: { toggleSummary(false) }
                    )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    Divider()
                }
                content.overlay(alignment: .top) { banners }
            }
            .offset(x: covered ? -paneWidth : 0)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            ForEach(Array(links.enumerated()), id: \.element.id) { index, page in
                linkedPage(page, onTop: index == links.count - 1)
            }
        }
        .clipped()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: panePalette.page))
        .foregroundStyle(Color(nsColor: panePalette.ink))
        .tint(Color(nsColor: panePalette.accent))
        .environment(\.readerPalette, panePalette)
        .environment(\.colorScheme, web ? appScheme : scheme)
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            paneHeight = $0.height
            paneWidth = $0.width
        }
    }

    @ViewBuilder
    private var content: some View {
        if let item {
            if showingMedia {
                MediaPane(item: item, neighbors: neighbors, onEscape: escape, focused: focused, onFocus: onFocus)
                    .transition(.push(from: rendererArrival))
            } else if rendererID == RendererRegistry.pdf.id {
                if let pdfURL {
                    PDFReaderView(url: pdfURL, target: pageTarget ?? resumePage, onPage: { page, count in
                        guard readerActive, readerGeneration == model.profileGeneration, !progressReset || count > 1 else { return }
                        progressReset = false
                        lastPage = (page, count)
                        model.recordPage(itemID, page: page, of: count)
                    }, focused: focused, onFocus: onFocus, onEscape: escape, appearance: appearance.nsAppearance, palette: palette)
                    .accessibilityLabel(Text("PDF: \(item.title)"))
                } else if loading {
                    LateProgress()
                } else {
                    ContentUnavailableView("PDF Unavailable", systemImage: "doc.richtext", description: Text("The file isn’t on this Mac and couldn’t be downloaded."))
                }
            } else if showingWeb, let url = item.webURL {
                WebPageView(
                    url: url, gestures: covered ? EdgeGestures() : gestures, onEscape: escape,
                    focused: focused && !covered, onFocus: onFocus, appearance: nil, palette: appPalette,
                    translator: webTranslator, onLink: openLinksInApp ? openLink : nil,
                    onNavigation: { _ in webMode = .original }
                )
                    .transition(.push(from: rendererArrival))
            } else if item.kind == .feed, !hasText, !needsUpgrade {
                if loading || fetchingFullText || switchingFullText {
                    LateProgress()
                } else {
                    ContentUnavailableView {
                        Label("Article Text Unavailable", systemImage: "doc.text")
                    } description: {
                        Text(loadError ?? "This subscription didn’t include the article text.")
                    } actions: {
                        if item.webURL != nil {
                            Button("Load Full Text") { setFullText(true) }.buttonStyle(KeyButtonStyle())
                            Button("Show Web Page") { slide(to: RendererRegistry.web.id) }.buttonStyle(FlatButtonStyle())
                        } else {
                            Button("Retry") { Task { await load() } }.buttonStyle(KeyButtonStyle())
                        }
                    }
                }
            } else if let document {
                let threadKey = "\(opOnly)|\(collapsedComments.sorted().joined(separator: ","))"
                let version = "\(document.contentHash)|\(mode.rawValue)|\(translations.count)|\(translationRevision)|\(fontSize)|\(latinFont)|\(cjkFont)|\(cjkLatinSpacing)|\(justify)|\(lineHeight)|\(appearance.rawValue)|\(appScheme)|\(codeEdits)|\(threadKey)"
                let article = cache.article(version) {
                    // Formulas are images drawn now, in the content's colors.
                    var built: BuiltArticle!
                    scheme.drawingAppearance.performAsCurrentDrawingAppearance {
                        built = ArticleBuilder.build(
                            doc: document, item: item, translations: translations, mode: mode, style: style, palette: palette,
                            thread: ThreadViewOptions(opOnly: opOnly, collapsed: collapsedComments),
                            translatedRuns: { text in model.engine?.translatedRuns(text: text) ?? [RunView(text: text, style: 0, link: nil, math: false, image: nil)] }
                        )
                    }
                    return built
                }
                ArticleTextView(
                    article: article,
                    version: version,
                    style: style,
                    scrollTarget: scrollTarget,
                    loadImage: { [page = item.url] url, pixels in await model.image(url, page: page, maxPixelSize: pixels) },
                    // A short feed preview can be replaced by a long article.
                    reportsProgress: !fetchingFullText && !switchingFullText && !progressReset,
                    onPosition: { block, offset, atEnd in
                        guard readerActive, readerGeneration == model.profileGeneration, !progressReset else { return }
                        // A filter can make even the first reply look like the end of a long thread.
                        let filtered = opOnly || !collapsedComments.isEmpty
                        if filtered && (atEnd || block == document.blocks.last?.id) { return }
                        lastPosition = (document.contentHash, block, offset, atEnd)
                        model.recordProgress(itemID, hash: document.contentHash, blockID: block, offset: offset, atEnd: atEnd)
                        if translating { model.setTranslationFocus(itemID, blockID: block) }
                    },
                    onUserScroll: {
                        if progressReset { progressReset = false }
                        if resumeNote != nil { resumeNote = nil }
                    },
                    openPicture: { [pictures = article.pictures] in model.showPictures(pictures, at: $0, in: item) },
                    onBookLink: { url in
                        guard let target = model.item(forLink: url) else { return }
                        if let openItem { openItem(target) } else { model.currentItemID = target }
                    },
                    onMediaLink: { url in model.play(link: url, in: item) },
                    onWebLink: openLinksInApp ? openLink : nil,
                    gestures: covered ? EdgeGestures() : gestures,
                    onStep: neighbors.map { neighbors in { neighbors.go($0) } },
                    onEscape: escape,
                    onLeft: leftLeaves ? escape : nil,
                    focused: focused && !covered,
                    onFocus: onFocus,
                    appearance: appearance.nsAppearance, palette: palette,
                    codeLanguages: model.codeLanguages,
                    onCodeLanguage: setCodeLanguage,
                    onSaveSelection: { text in
                        Task {
                            do {
                                guard let engine = model.engine else { return }
                                _ = try await engine.saveSelection(body: text, sourceUrl: item.url)
                                model.reloadSoon()
                                model.message = "Selection saved as note."
                            } catch { model.report(error) }
                        }
                    },
                    onToggleComment: toggleComment,
                    arrival: arrival,
                    arriving: arriving
                )
                .id(itemID)
                .transition(.push(from: rendererArrival))
                .background(Color(nsColor: palette.page))
                .accessibilityLabel(Text("Article: \(item.title)"))
            } else if loading {
                LateProgress()
            } else if needsUpgrade {
                ContentUnavailableView(
                    "Update Eddy to Read This Item",
                    systemImage: "arrow.down.circle",
                    description: Text(loadError ?? "This item was created by a newer version of Eddy.")
                )
            } else {
                ContentUnavailableView {
                    Label("Content Unavailable", systemImage: "doc.text")
                } description: {
                    Text(loadError ?? "This item’s text isn’t on this Mac and couldn’t be downloaded.")
                } actions: {
                    Button("Retry") { Task { await load() } }
                        .buttonStyle(KeyButtonStyle())
                }
            }
        } else {
            ContentUnavailableView("Not Found", systemImage: "doc")
        }
    }

    /// A link's page, slid in from the right over the item; the ones under
    /// the top wait off to the left, still loaded.
    private func linkedPage(_ page: LinkedPage, onTop: Bool) -> some View {
        VStack(spacing: 0) {
            if page.showSummary {
                SummaryPanel(
                    id: "\(page.id.uuidString)#\(page.revision)",
                    maxHeight: paneHeight * 0.4,
                    livePage: true,
                    regenerateToken: page.summaryRegenerateToken,
                    cached: { links.first { $0.id == page.id && $0.revision == page.revision }?.summary },
                    summarize: { _ in try await summarizeLink(page) },
                    close: { toggleLinkSummary(false) }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                Divider()
            }
            WebPageView(
                url: page.url,
                gestures: onTop ? linkGestures : EdgeGestures(),
                onEscape: {
                    if page.translator.translating { page.translator.cancel() } else { closeLink() }
                },
                focused: focused && onTop,
                onFocus: onFocus,
                appearance: nil, palette: appPalette,
                translator: page.translator,
                onLink: openLinksInApp ? openLink : nil,
                onPage: { url, title in
                    guard let index = links.firstIndex(where: { $0.id == page.id }) else { return }
                    if let url, url.isWebLink { links[index].current = url }
                    links[index].title = title.flatMap { $0.isEmpty ? nil : $0 }
                },
                onNavigation: { ready in
                    guard let index = links.firstIndex(where: { $0.id == page.id }) else { return }
                    links[index].navigate(ready: ready)
                }
            )
            .overlay(alignment: .top) { linkBanners(page) }
        }
        .background(Theme.page)
        .foregroundStyle(Theme.text1)
        .tint(Color.accentColor)
        .environment(\.readerPalette, appPalette)
        .environment(\.colorScheme, appScheme)
        .clipped()
        .offset(x: onTop ? 0 : -paneWidth)
        .allowsHitTesting(onTop)
        .accessibilityHidden(!onTop)
        .transition(.move(edge: .trailing))
    }

    private var covered: Bool { !links.isEmpty }

    @ViewBuilder
    private func linkBanners(_ page: LinkedPage) -> some View {
        let translator = page.translator
        VStack {
            if translator.translating {
                Banner(icon: "character.bubble", text: "Translating the page…") {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { translator.cancel() }.help("Stop translating (Esc); what is translated stays")
                }
            } else if translator.stopped, page.mode != .original {
                Banner(icon: "pause.circle", text: "Translation stopped") {
                    Button("Continue") { translator.show(page.mode) }
                    Button("Retry") { retryLinkTranslation() }
                    Button { setLinkMode(.original) } label: { Image(systemName: "xmark") }
                }
            }
        }
        .padding(.top, 10)
    }

    private func openLink(_ url: URL) {
        guard url.isWebLink else { return }
        withAnimation(.easeInOut(duration: 0.25)) { links.append(LinkedPage(url: url, model: model)) }
    }

    private func closeLink() {
        guard let page = links.last else { return }
        page.translator.cancel()
        withAnimation(.easeInOut(duration: 0.25)) { _ = links.removeLast() }
    }

    /// Translates the page on top as `mode` asks, once Translation is set up.
    private func setLinkMode(_ mode: ReadingMode) {
        guard let top = links.indices.last, links[top].ready else { return }
        if mode != .original, !model.translationConfigured {
            model.message = "Add a provider in Settings → Translation to translate."
            return
        }
        if mode != .original { lastTranslationMode = mode }
        links[top].mode = mode
        links[top].translator.show(mode)
    }

    private func toggleLinkSummary(_ show: Bool) {
        guard let top = links.indices.last, links[top].ready else { return }
        if !show { links[top].summaryRegenerateToken = 0 }
        withAnimation(.easeInOut(duration: 0.2)) { links[top].showSummary = show }
    }

    private func regenerateLinkSummary() {
        guard let top = links.indices.last, links[top].ready else { return }
        links[top].summaryRegenerateToken += 1
        if !links[top].showSummary {
            withAnimation(.easeInOut(duration: 0.2)) { links[top].showSummary = true }
        }
    }

    private func retryLinkTranslation() {
        guard let top = links.indices.last, links[top].ready else { return }
        guard model.translationConfigured else {
            model.message = "Add a provider in Settings → Translation to translate."
            return
        }
        let target = links[top].mode == .original ? lastTranslationMode : links[top].mode
        lastTranslationMode = target
        links[top].mode = target
        links[top].translator.retry(target)
    }

    /// Summarizes the page as it is now, without the translations written
    /// into it; the summary stays with the page.
    private func summarizeLink(_ page: LinkedPage) async throws -> SummaryView? {
        guard let view = page.translator.webView, page.ready, model.localSummaryConfigured else { return nil }
        let language = model.summaryCacheKey.language
        func currentIndex() -> Int? {
            guard !Task.isCancelled, language == model.summaryCacheKey.language,
                  page.address == view.url, page.address.isWebLink else { return nil }
            return links.firstIndex { $0.id == page.id && $0.revision == page.revision && $0.showSummary }
        }
        guard currentIndex() != nil else { return nil }
        let script = "(() => { const d = document.documentElement.cloneNode(true); d.querySelectorAll('.eddy-tr').forEach(e => e.remove()); return '<!doctype html>\\n' + d.outerHTML })()"
        guard let html = try await view.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient) as? String,
              currentIndex() != nil else { return nil }
        let summary = try await model.engine?.summarizePage(url: page.address.absoluteString, html: html)
        guard let index = currentIndex() else { return nil }
        links[index].summary = summary
        return summary
    }

    /// Fingers moving right go back a page.
    private var linkGestures: EdgeGestures {
        EdgeGestures(
            swipeTarget: { fingers in
                fingers == .right ? .item(String(localized: "Back"), release: String(localized: "Release to go back")) : .none
            },
            commit: { _ in closeLink() }
        )
    }

    @ViewBuilder
    private var localResumeButton: some View {
        if let position = localResumePosition {
            Button("Back to This Mac’s Position") {
                opOnly = false
                collapsedComments.removeAll()
                if rendererID != RendererRegistry.article.id { slide(to: RendererRegistry.article.id) }
                scrollTarget = position
                resumeNote = nil
                localResumePosition = nil
            }
        }
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 8) {
            if fetchingFullText, rendererID == RendererRegistry.article.id {
                Banner(icon: "doc.text.magnifyingglass", text: "Fetching the full text…") {
                    ProgressView().controlSize(.small)
                }
            }
            if let item, rendererID == RendererRegistry.article.id, item.url.map(isMediaUrl(url:)) == true {
                Banner(icon: "play.rectangle", text: "This post is a video or pictures.") {
                    if let rawURL = item.url, isVideoUrl(url: rawURL) {
                        Button("Convert to Book…") { model.requestVideoConvert(source: rawURL, title: item.title) }
                    }
                    Button("Play") { model.play(item) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Show it in the media viewer (⌘Return)")
                }
            }
            if let note = resumeNote, note.fromOtherDevice {
                Banner(icon: "arrow.triangle.2.circlepath", text: "Continued where you left off on another device.") {
                    localResumeButton
                    Button { resumeNote = nil } label: { Image(systemName: "xmark") }
                }
                .task(id: note) {
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled else { return }
                    resumeNote = nil
                }
            }
            if showingWeb, let webTranslator {
                if webTranslator.translating {
                    Banner(icon: "character.bubble", text: "Translating the page…") {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { webTranslator.cancel() }.help("Stop translating (Esc); what is translated stays")
                    }
                } else if webTranslator.stopped, webMode != .original {
                    Banner(icon: "pause.circle", text: "Translation stopped") {
                        Button("Continue") { webTranslator.show(webMode) }
                        Button("Retry") { retryTranslation() }
                        Button { showWebTranslation(.original) } label: { Image(systemName: "xmark") }
                    }
                }
            } else if translating {
                Banner(icon: "character.bubble", text: "Translating…") {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { remember(mode); cancelTranslation() }.help("Stop translating (Esc); what is translated stays")
                }
            } else if translationStopped, !pauseBannerDismissed, mode != .original {
                Banner(icon: "pause.circle", text: "Translation stopped") {
                    Button(providerChanged ? "Continue with New Model" : "Continue") { resumeTranslation(acceptChange: providerChanged) }
                    Button(providerChanged ? "Translate Again" : "Retry") { retryTranslation() }
                    Button { pauseBannerDismissed = true } label: { Image(systemName: "xmark") }
                }
            }
        }
        .padding(.top, 10)
    }

    /// The reader's controls, along its top. Where they don't all fit, the
    /// ones used least go into a menu.
    ///
    /// Which set shows goes by the reader's width, not by `ViewThatFits`:
    /// that builds every candidate afresh to measure it whenever layout
    /// runs, pop-up buttons and all, and layout runs with every frame of a
    /// column sliding past.
    private var strip: some View {
        VStack(spacing: 0) {
            ColumnStrip(leads: stripLeads) {
                if let stripLeading { stripLeading }
            } trailing: {
                // The same set whether or not the strip leads the window:
                // going to the reader and back must not rebuild it.
                HStack(spacing: 4) { controls(compact: paneWidth < 620) }
                    .popover(isPresented: $showType, arrowEdge: .bottom) { typography }
            }
            Hairline()
        }
        .background(Theme.page)
    }

    @ViewBuilder
    private func controls(compact: Bool) -> some View {
        if let showContents {
            Button(action: toggleContents) {
                Label("Contents", systemImage: "list.bullet.indent")
            }
            .buttonStyle(FlatButtonStyle(on: showContents.wrappedValue))
            .help(showContents.wrappedValue ? "Hide contents (⌘B)" : "Show contents (⌘B)")
        }
        if let page = links.last {
            Button(action: closeLink) { Label("Back", systemImage: "chevron.left") }
                .help("Back (Esc)")
            if !compact {
                Text(page.title ?? page.address.host() ?? page.address.absoluteString)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220)
                    .foregroundStyle(Theme.text2)
            }
            languageMenu(Binding(get: { page.mode }, set: setLinkMode), onRetry: retryLinkTranslation, canRetry: page.ready)
                .disabled(!page.ready)
            Button { toggleLinkSummary(!page.showSummary) } label: { Label("Summary", systemImage: "sparkles") }
                .buttonStyle(FlatButtonStyle(on: page.showSummary))
                .disabled(!page.ready)
                .help(page.showSummary ? "Hide the AI summary" : "AI summary")
            Button { Task { await model.save(url: page.address.absoluteString) } } label: {
                Label("Save Page", systemImage: "square.and.arrow.down")
            }
            .disabled(model.busy)
            .help("Save this page to read later")
            openInBrowser(page.address)
        } else if let item {
            let context = RenderContext(item: item, document: document, inGallery: inGallery)
            let renderers = RendererRegistry.available(for: context)
            if renderers.count > 1 {
                SwitchBar(selection: $rendererID, options: renderers.map { .symbol($0.id, $0.icon, help: $0.title) }, segment: 34)
                    .padding(.horizontal, 4)
            }
            if showingMedia {
                // Nothing to translate, summarize or set type for.
                Button { muted.toggle() } label: {
                    Label(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .help(muted ? "Unmute (M)" : "Mute (M)")
                Button { model.play(item) } label: { Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .help("Show it over the whole window")
                if let rawURL = item.url, isVideoUrl(url: rawURL) {
                    Button {
                        model.requestVideoConvert(source: rawURL, title: item.title)
                    } label: {
                        Label("Convert to Book…", systemImage: "book.pages")
                    }
                    .help("Convert this presentation video into an illustrated multi-chapter book")
                }
            } else if compact {
                languageMenu(manualMode, onRetry: retryTranslation, canRetry: showingWeb || document != nil)
            } else {
                if hasComments, rendererID == RendererRegistry.article.id {
                    threadMenu
                }
                languageMenu(manualMode, onRetry: retryTranslation, canRetry: showingWeb || document != nil)
                Button { toggleSummary(!showSummary) } label: { Label("Summary", systemImage: "sparkles") }
                    .buttonStyle(FlatButtonStyle(on: showSummary))
                    .help(showSummary ? "Hide the AI summary" : "AI summary")
                    .contextMenu {
                        if paired {
                            Button("Summarize Locally") { retrySummary(server: false) }
                            Button("Summarize on Server") { retrySummary(server: true) }
                        }
                    }
                Button { showType.toggle() } label: { Label("Text Style", systemImage: "textformat.size") }
                    .buttonStyle(FlatButtonStyle(on: showType))
                    .help("Text style")
                if item.kind == .feed {
                    Button { setFullText(!showingFullText) } label: {
                        Label("Full Text", systemImage: "doc.text.magnifyingglass")
                    }
                    .buttonStyle(FlatButtonStyle(on: showingFullText))
                    .disabled(switchingFullText || fetchingFullText || loading || needsUpgrade)
                    .help(showingFullText ? "Showing the full article from the original page; turn off for the feed’s version" : "Show the full article from the original page")
                }
            }
            Button { showTags.toggle() } label: { Label("Tags", systemImage: "tag") }
                .buttonStyle(FlatButtonStyle(on: showTags))
                .help("Tags")
                .popover(isPresented: $showTags) {
                    if let engine = model.engine {
                        ReaderTags(engine: engine, itemID: item.id, changed: model.reloadSoon)
                            .frame(width: 310, height: 350)
                    }
                }
            Button { model.setStarred(item, !item.starred) } label: {
                Label(item.starred ? "Unstar" : "Star", systemImage: item.starred ? "star.fill" : "star")
                    .foregroundStyle(item.starred ? Theme.star : Theme.text1)
            }
            .help(item.starred ? "Unstar (S)" : "Star (S)")
            Button { model.toggleRead(item.id) } label: {
                Label(item.isDone ? "Mark as Unread" : "Mark as Read", systemImage: item.isDone ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .help(item.isDone ? "Mark as unread and start over (⇧⌘U)" : "Mark as read and finished (⇧⌘U)")
            let exports = !showingMedia && model.canExport(item.id, fromReader: true)
            if !compact, exports {
                FlatMenu("Export", symbol: "arrow.down.doc", help: "Export as PDF or EPUB") { exportItems(item) }
            }
            if let url = item.webURL {
                openInBrowser(url)
            }
            if !compact, !showingMedia, localResumePosition != nil {
                FlatMenu("More", symbol: "ellipsis", help: "Reading position") { localResumeButton }
            }
            if compact, !showingMedia {
                FlatMenu("More", symbol: "ellipsis", help: "Translation, summary, text style and more") {
                    localResumeButton
                    if hasComments, rendererID == RendererRegistry.article.id {
                        threadMenuItems
                        Divider()
                    }
                    Picker("Language", selection: manualMode) {
                        ForEach(ReadingMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                    Button("Retranslate") { retryTranslation() }
                        .disabled(!showingWeb && document == nil)
                    Divider()
                    Toggle("Summary", isOn: Binding(get: { showSummary }, set: toggleSummary))
                    Button("Text Style…") { showType = true }
                    if item.kind == .feed {
                        Toggle("Full Text", isOn: Binding(get: { showingFullText }, set: setFullText))
                            .disabled(switchingFullText || fetchingFullText || loading || needsUpgrade)
                    }
                    if exports {
                        Divider()
                        exportItems(item)
                    }
                }
            }
        }
    }

    /// Discussion thread controls: OP-only filter and reply folding.
    private var hasComments: Bool {
        document?.blocks.contains { $0.commentDepth > 0 } == true
    }

    private var hasNestedComments: Bool {
        document?.blocks.contains { $0.commentDepth >= 2 } == true
    }

    private var opReplyCount: Int {
        guard let blocks = document?.blocks else { return 0 }
        return blocks.reduce(0) { count, block in
            if case let .commentHeader(_, isOp, _, _, _) = block.kind, isOp { return count + 1 }
            return count
        }
    }

    private var threadMenu: some View {
        FlatMenu(
            "Thread",
            symbol: "bubble.left.and.bubble.right",
            help: "Filter OP replies or collapse comment branches",
            on: opOnly || !collapsedComments.isEmpty
        ) {
            threadMenuItems
        }
    }

    @ViewBuilder
    private var threadMenuItems: some View {
        let opLabel = opReplyCount > 0 ? "OP Only (\(opReplyCount))" : "OP Only"
        Toggle(opLabel, isOn: $opOnly).disabled(opReplyCount == 0)
        Divider()
        if !collapsedComments.isEmpty {
            Button("Expand All Replies") { collapsedComments.removeAll() }
        }
        Button("Collapse All Replies") { collapseReplies(nestedOnly: false) }
        if hasNestedComments {
            Button("Collapse Nested Replies") { collapseReplies(nestedOnly: true) }
        }
    }

    private func toggleComment(_ blockID: String) {
        if collapsedComments.contains(blockID) {
            collapsedComments.remove(blockID)
        } else {
            collapsedComments.insert(blockID)
        }
    }

    private func collapseReplies(nestedOnly: Bool) {
        guard let blocks = document?.blocks else { return }
        var thread = ThreadViewOptions(opOnly: opOnly)
        thread.collapse(blocks, nestedOnly: nestedOnly)
        collapsedComments = thread.collapsed
    }

    /// Original, both, or the translation alone, plus a force-retranslate action.
    private func languageMenu(_ selection: Binding<ReadingMode>, onRetry: @escaping () -> Void, canRetry: Bool) -> some View {
        Button { toggleTranslation() } label: {
            Label("Translate", systemImage: "translate")
        }
        .buttonStyle(FlatButtonStyle(on: selection.wrappedValue != .original))
        .help("Translate, stop, continue or return to original. Right-click for layout.")
        .contextMenu {
            Picker("Language", selection: selection) {
                ForEach(ReadingMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            if !showsWebSurface, !translating {
                if translationStopped {
                    Button(providerChanged ? "Continue with New Model" : "Continue") {
                        resumeTranslation(acceptChange: providerChanged)
                    }
                }
                if paired {
                    Button("Use Local") { resumeTranslation(server: false) }
                    Button("Use Server") { resumeTranslation(server: true) }
                }
            }
            Button(providerChanged && !showsWebSurface ? "Translate Again" : "Retranslate", action: onRetry)
                .disabled(!canRetry)
        }
    }

    @ViewBuilder
    private func exportItems(_ item: ItemView) -> some View {
        Button("Export as PDF…") {
            model.beginExport(targetID: item.id, format: .pdf, fromReader: true, preferredMode: mode)
        }
        Button("Export as EPUB…") {
            model.beginExport(targetID: item.id, format: .epub, fromReader: true, preferredMode: mode)
        }
    }

    /// Opens the address in the default browser, under that browser's mark.
    /// A button, not a `Link`: a link's label takes the accent color, and
    /// the mark is drawn like the symbols beside it.
    private func openInBrowser(_ url: URL) -> some View {
        Button { if url.isWebLink { openURL(url) } } label: {
            Label { Text("Open in Browser") } icon: { BrowserIcon() }
        }
        .help("Open in Browser")
    }

    private var typography: some View {
        Form {
            Slider(value: $fontSize, in: 13...26, step: 1) { Text("Size") }
            SettingsChoice("Page margin", selection: $pageMargin, options: ReaderPageMargin.choices)
            Slider(value: $lineHeight, in: 1.2...1.9, step: 0.05) { Text("Line Spacing") }
            ReaderFontPicker(title: "Latin Font", selection: $latinFont, families: ReaderFonts.latinFamilies)
            ReaderFontPicker(title: "Chinese Font", selection: $cjkFont, families: ReaderFonts.cjkFamilies)
            Toggle("Space Chinese and Latin", isOn: $cjkLatinSpacing)
            Toggle("Justify Text", isOn: $justify)
            LabeledContent("Appearance") {
                SwitchBar(selection: $appearance, options: ReaderAppearance.allCases.map {
                    .text($0, String(localized: String.LocalizationValue($0.rawValue)))
                })
            }
        }
        .padding()
        .frame(width: 490)
    }

    private func load() async {
        rulesRevision += 1
        let revision = rulesRevision
        fetchingFullText = false
        switchingFullText = false
        loading = true
        loadError = nil
        needsUpgrade = false
        if summaryByRule { showSummary = false }
        mode = .original
        summaryServer = nil
        summaryByRule = false
        translationByRule = false
        summaryRegenerateToken = 0
        links.forEach { $0.translator.cancel() }
        links = []
        document = nil
        pdfURL = nil
        resumePage = nil
        resumeNote = nil
        localResumePosition = nil
        lastPosition = nil
        lastPage = nil
        progressReset = false
        scrollTarget = nil
        opOnly = false
        collapsedComments = []
        rendererID = RendererRegistry.preferred(for: item, inGallery: inGallery).id
        webTranslator?.cancel()
        webMode = .original
        webTranslator = WebTranslator(model: model, itemID: itemID)
        resetTranslation()
        if item?.format == .pdf {
            if let page = model.resume(itemID)?.page { resumePage = PageTarget(page: Int(page)) }
            let url = await model.contentFile(itemID)
            guard !Task.isCancelled, revision == rulesRevision else { return }
            pdfURL = url
        }
        await reloadDocument(revision)
        guard !Task.isCancelled, revision == rulesRevision, !needsUpgrade else { return }
        if startAtEnd, rendererID == RendererRegistry.article.id, document?.blocks.isEmpty == false {
            scrollTarget = .end
        } else if let resume = model.resume(itemID) {
            if resume.fromOtherDevice {
                resumeNote = resume
                localResumePosition = resume.localBlockId.map { ScrollTarget(blockID: $0, offset: Int(resume.localOffset)) }
            }
            if let block = resume.blockId, scrollTarget?.blockID != block {
                scrollTarget = ScrollTarget(blockID: block, offset: Int(resume.offset))
            }
        }
        await applyRules()
    }

    /// A rule edit can overtake the initial request. Only the latest visit
    /// can replace the displayed version or start its translation.
    private func applyRules(refreshTranslation: Bool = false) async {
        guard readerActive, !loading, !switchingFullText, !needsUpgrade else { return }
        rulesRevision += 1
        let revision = rulesRevision
        let shown = document?.contentHash
        let translationKey = model.translationCacheKey
        let summaryKey = model.summaryCacheKey
        fetchingFullText = model.fullTextOnOpen(itemID)
        let result = await model.applyRules(itemID, shown: shown)
        guard revision == rulesRevision, !Task.isCancelled else { return }
        fetchingFullText = false
        guard document?.contentHash == shown, !switchingFullText else { return }
        if let full = result?.document, !full.blocks.isEmpty, full.contentHash != shown {
            document = full
            lastPosition = nil
            loadError = nil
            resetTranslation()
        } else if refreshTranslation, !translating, !translationStopped {
            resetTranslation()
        }
        if let error = result?.fullTextError {
            if hasText { model.message = error }
            else { loadError = "Couldn’t load the full article. Try again or open the web page." }
        }
        guard hasText else { return }
        let sameTranslation = translationKey == model.translationCacheKey
        if sameTranslation, mode != .original, !translationComplete, !translationStopped, !translating, !showingWeb, !showingMedia {
            startTranslation()
        }
        guard let applied = result else { return }
        if !refreshTranslation, summaryKey == model.summaryCacheKey, applied.summarize, !showSummary {
            toggleSummary(true)
            summaryByRule = true
        }
        if sameTranslation, applied.translate, rememberedMode == nil, mode == .original, !showingWeb, !showingMedia, rendererID != RendererRegistry.pdf.id {
            translationByRule = true
            mode = lastTranslationMode
        }
    }

    /// Changing language, glossary or pairing only rechecks the cache.
    /// A miss leaves an active layout paused until the user asks to run.
    private func resetTranslation(preserveMode: Bool = false) {
        leaveTranslation()
        if !preserveMode {
            translationByRule = false
            mode = rememberedMode ?? .original
        }
        pendingServer = nil
        let cached = model.cachedTranslation(itemID, hash: document?.contentHash)
        translations = cached.segments
        translationComplete = cached.complete
        translationStopped = !cached.complete && mode != .original
        pauseBannerDismissed = false
        translationRevision += 1
    }

    /// Let the engine distinguish local work from a shared server job.
    /// Invalidate callbacks even when the old pane is still fading out.
    private func leaveTranslation() {
        translationGeneration += 1
        if translating, readerGeneration == model.profileGeneration { model.engine?.leaveTranslation(itemId: itemID) }
        translationRun?.cancel()
        translationRun = nil
        translating = false
        flushTranslations()
    }

    private func reloadDocument(_ revision: Int) async {
        let result = await model.loadDocument(itemID)
        guard revision == rulesRevision, !Task.isCancelled else { return }
        loadError = nil
        needsUpgrade = false
        switch result {
        case let .loaded(doc):
            document = doc
        case .missing:
            document = nil
        case let .upgradeRequired(message):
            document = nil
            needsUpgrade = true
            loadError = message
        case let .failed(message):
            document = nil
            loadError = message
        }
        resetTranslation()
        loading = false
    }

    /// Highlights a code block as the language picked from its label, from
    /// now on; the text keeps its place.
    private func setCodeLanguage(_ mark: CodeBlockMark, _ language: String?) {
        Task {
            do {
                try model.engine?.setCodeLanguage(itemId: itemID, blockId: mark.blockID, language: language)
            } catch {
                model.report(error)
                return
            }
            guard let fresh = await model.document(itemID), !Task.isCancelled else { return }
            let versionChanged = document?.contentHash != fresh.contentHash
            document = fresh
            if versionChanged {
                lastPosition = nil
                resetTranslation()
            }
            codeEdits += 1
        }
    }

    private func flush() {
        readerActive = false
        rulesRevision += 1
        leaveTranslation()
        guard readerGeneration == model.profileGeneration else { return }
        webTranslator?.cancel()
        links.forEach { $0.translator.cancel() }
        // A close can beat SwiftUI's unreadMark callback. Every position
        // below was already reported, so an unread item has since reset.
        guard item?.isUnread == false else { return }
        if let lastPosition { model.flushProgress(itemID, hash: lastPosition.hash, blockID: lastPosition.block, offset: lastPosition.offset, atEnd: lastPosition.atEnd) }
        if let lastPage { model.recordPage(itemID, page: lastPage.page, of: lastPage.count, force: true) }
    }

    private func toggleContents() {
        guard let showContents else { return }
        withAnimation(.easeInOut(duration: 0.2)) { showContents.wrappedValue.toggle() }
    }

    private func retrySummary(server: Bool) {
        summaryServer = server
        summaryRegenerateToken += 1
        toggleSummary(true)
    }

    private func toggleSummary(_ show: Bool) {
        summaryByRule = false
        if !show { summaryRegenerateToken = 0; summaryServer = nil }
        withAnimation(.easeInOut(duration: 0.2)) { showSummary = show }
    }

    private func perform(_ action: ReaderCommand.Action) {
        if !links.isEmpty {
            switch action {
            case .summary: toggleLinkSummary(true)
            case .regenerateSummary: regenerateLinkSummary()
            case let .readingMode(new): setLinkMode(new)
            case .toggleTranslation: toggleTranslation()
            case .retryTranslation: retryLinkTranslation()
            case .toggleContents: toggleContents()
            case .toggleWeb, .toggleFullText, .step, .export: break
            }
            return
        }
        switch action {
        case .toggleContents:
            toggleContents()
        case .summary:
            toggleSummary(true)
        case .regenerateSummary:
            guard !showingMedia else { return }
            summaryRegenerateToken += 1
            if !showSummary { toggleSummary(true) }
        case let .readingMode(new):
            manualMode.wrappedValue = new
        case .toggleTranslation:
            guard !showingMedia else { return }
            toggleTranslation()
        case .retryTranslation:
            retryTranslation()
        case .toggleWeb:
            if rendererID == RendererRegistry.web.id, hasText {
                slide(to: RendererRegistry.article.id)
            } else if rendererID != RendererRegistry.web.id, hasPage {
                slide(to: RendererRegistry.web.id)
            }
        case .toggleFullText:
            setFullText(!showingFullText)
        case let .step(direction):
            neighbors?.go(direction)
        case let .export(format):
            guard !showingMedia else { return }
            model.beginExport(targetID: itemID, format: format, fromReader: true, preferredMode: mode)
        }
    }

    private var hasPage: Bool {
        guard let item else { return false }
        return RendererRegistry.web.supports(RenderContext(item: item, document: document))
    }

    private var hasText: Bool { document?.blocks.isEmpty == false }

    private var showingFullText: Bool { hasText && document?.origin == .extracted }

    /// The article stays on the version picked here until switched again.
    private func setFullText(_ on: Bool) {
        guard on != showingFullText, !switchingFullText, !fetchingFullText, !loading, !needsUpgrade else { return }
        rulesRevision += 1
        let revision = rulesRevision
        switchingFullText = true
        Task {
            let changed = await model.setFullText(itemID, on)
            if changed { await reloadDocument(revision) }
            guard revision == rulesRevision else { return }
            switchingFullText = false
            guard changed, hasText else { return }
            lastPosition = nil
            await applyRules()
        }
    }

    /// The web page lies to the right of the reader: it slides in from the
    /// right, and the reader comes back from the left. The edge is set first
    /// so the outgoing view leaves the same way.
    private func slide(to renderer: String) {
        // Lists keep still from now, not from when the view hears of it.
        model.holdLists(for: 0.5)
        // From here on text comes in with the slide, not as an arrival.
        _ = arriving.claim()
        rendererArrival = renderer == RendererRegistry.web.id ? .trailing : .leading
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.25)) { rendererID = renderer }
        }
    }

    /// Gestures past the reader's edges: pulls to the chapters or articles
    /// around this one; fingers moving left to the web page and right back
    /// from it. An item without a page (a book's chapter) turns chapters with
    /// a swipe instead, left for the next one. PDFs don't swipe. Where
    /// something lies behind the reader (`onBack`), fingers moving right go
    /// there once the reader has nothing of its own that way: from the web
    /// page the first swipe is still back to the text.
    private var gestures: EdgeGestures {
        EdgeGestures(
            pullTarget: neighbors.map { neighbors in { neighbors.target($0) } },
            swipeTarget: { fingers in
                let back: EdgeTarget = onBack.map { .slide(commit: $0.commit) } ?? .none
                if rendererID == RendererRegistry.web.id {
                    guard fingers == .right else { return .none }
                    return hasText
                        ? .item(String(localized: "Reader"), release: String(localized: "Release for the reader")) : back
                }
                guard rendererID == RendererRegistry.article.id else { return .none }
                if fingers == .right, onBack != nil { return back }
                if hasPage {
                    return fingers == .left
                        ? .item(String(localized: "Web Page"), release: String(localized: "Release for the web page")) : .none
                }
                return neighbors?.target(fingers == .left ? .next : .previous) ?? .none
            },
            slide: onBack?.follow,
            commit: { kind in
                switch kind {
                case let .pull(direction):
                    neighbors?.go(direction)
                case let .swipe(fingers):
                    if rendererID == RendererRegistry.web.id {
                        if hasText { slide(to: RendererRegistry.article.id) } else { onBack?.go() }
                    } else if fingers == .right, let onBack {
                        onBack.go()
                    } else if hasPage {
                        slide(to: RendererRegistry.web.id)
                    } else {
                        neighbors?.go(fingers == .left ? .next : .previous)
                    }
                }
            }
        )
    }

    /// The block on screen: the last reported position, else where the
    /// text is about to open.
    private var readingBlock: String? {
        [lastPosition?.block, scrollTarget?.blockID].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// Translates what isn't yet; batches done before are reused unless
    /// `force` is true. A run still finishing its last batch after a cancel
    /// goes first.
    private func toggleTranslation() {
        if let page = links.last {
            if page.translator.translating { page.translator.cancel() }
            else { setLinkMode(page.mode == .original || page.translator.stopped ? lastTranslationMode : .original) }
        } else if showingWeb {
            if webTranslator?.translating == true { webTranslator?.cancel() }
            else if webTranslator?.stopped == true { showWebTranslation(lastTranslationMode) }
            else { showWebTranslation(webMode == .original ? lastTranslationMode : .original) }
        } else if translating {
            remember(mode)
            cancelTranslation()
        } else if providerChanged {
            if mode == .original { mode = lastTranslationMode }
            pauseBannerDismissed = false
        } else if translationStopped || mode == .original {
            resumeTranslation()
        } else {
            manualMode.wrappedValue = .original
        }
    }

    private func resumeTranslation(server: Bool? = nil, acceptChange: Bool = false) {
        let target = mode == .original ? lastTranslationMode : mode
        remember(target)
        mode = target
        if !translationComplete && !translating {
            startTranslation(server: acceptChange ? pendingServer : server, acceptChange: acceptChange)
        }
    }

    private func startTranslation(force: Bool = false, server: Bool? = nil, acceptChange: Bool = false) {
        guard readerActive, hasText, !fetchingFullText, !switchingFullText else { return }
        guard model.translationConfigured || paired else {
            model.message = "Add a provider in Settings → Translation to translate."
            mode = .original
            return
        }
        translationGeneration += 1
        let generation = translationGeneration
        let previous = translationRun
        translating = true
        translationStopped = false
        pauseBannerDismissed = false
        pendingServer = nil
        translationRun = Task {
            await previous?.value
            guard !Task.isCancelled, readerGeneration == model.profileGeneration, generation == translationGeneration else { return }
            if force {
                translations = [:]
                pendingTranslations = [:]
                translationRevision += 1
            }
            if let block = readingBlock { model.setTranslationFocus(itemID, blockID: block) }
            do {
                let result = try await model.translate(itemID, force: force, automatic: translationByRule, server: server, acceptChange: acceptChange) { batch in
                    guard generation == translationGeneration else { return }
                    queueTranslations(batch)
                }
                guard generation == translationGeneration else { return }
                flushTranslations()
                translations.merge(result.segments) { $1 }
                translationRevision += 1
                translationComplete = result.complete
                translationStopped = !result.complete
            } catch let EddyError.ProviderChanged(targetServer, message) {
                guard generation == translationGeneration else { return }
                flushTranslations()
                pendingServer = targetServer
                model.message = message
                translationStopped = true
            } catch {
                guard generation == translationGeneration else { return }
                flushTranslations()
                model.report(error)
                translationStopped = true
            }
            if generation == translationGeneration {
                translating = false
                translationRun = nil
            }
        }
    }

    /// Clears the item's cached translations (or the web page's injected
    /// translations) and translates from scratch.
    private func retryTranslation() {
        guard !showingMedia else { return }
        guard model.translationConfigured || (paired && !showingWeb) else {
            model.message = "Add a provider in Settings → Translation to translate."
            return
        }
        if showingWeb {
            let target = webMode == .original ? lastTranslationMode : webMode
            webMode = target
            webTranslator?.retry(target)
            return
        }
        if rendererID == RendererRegistry.pdf.id {
            guard document?.blocks.isEmpty == false else {
                model.message = "This PDF has no text to translate."
                return
            }
            rendererID = RendererRegistry.article.id
        }
        remember(mode == .original ? lastTranslationMode : mode)
        if translating { cancelTranslation() }
        translations = [:]
        pendingTranslations = [:]
        translationComplete = false
        translationStopped = false
        translationRevision += 1
        // Start before changing `mode` so `.onChange(of: mode)` sees
        // `translating == true` and does not kick off a second run.
        startTranslation(force: true, server: pendingServer, acceptChange: providerChanged)
        if mode == .original { mode = lastTranslationMode }
    }

    /// Stops at once on screen; the batch in flight still arrives and shows.
    private func cancelTranslation() {
        guard translating else { return }
        flushTranslations()
        model.cancelTranslation(itemID)
        translationGeneration += 1
        translating = false
        translationStopped = true
        pauseBannerDismissed = false
    }

    /// Esc in the reader cancels a translation first.
    private var escape: () -> Void {
        {
            if translating {
                remember(mode)
                cancelTranslation()
            } else if showingWeb, webTranslator?.translating == true {
                webTranslator?.cancel()
            } else {
                onEscape?()
            }
        }
    }

    /// Translates the web page as `mode` asks, once Translation is set up.
    private func showWebTranslation(_ mode: ReadingMode) {
        if mode != .original, !model.translationConfigured {
            model.message = "Add a provider in Settings → Translation to translate."
            return
        }
        if mode != .original { lastTranslationMode = mode }
        webMode = mode
        webTranslator?.show(mode)
    }

    /// The first batch shows at once; later ones together, every 0.6 s, so
    /// the text isn't rebuilt for each.
    private func queueTranslations(_ batch: [String: String]) {
        pendingTranslations.merge(batch) { $1 }
        if translations.isEmpty {
            flushTranslations()
            return
        }
        guard !flushScheduled else { return }
        flushScheduled = true
        let generation = translationGeneration
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if generation == translationGeneration { flushTranslations() }
        }
    }

    private func flushTranslations() {
        flushScheduled = false
        guard !pendingTranslations.isEmpty else { return }
        translations.merge(pendingTranslations) { $1 }
        pendingTranslations = [:]
        translationRevision += 1
    }
}

/// A page a link led to, shown over the item. Its translation and summary
/// are its own, and go with it.
struct LinkedPage: Identifiable {
    let id = UUID()
    /// The link's address; the view loads it once.
    let url: URL
    /// Where the page is now, after redirects.
    var current: URL?
    var title: String?
    let translator: WebTranslator
    var mode: ReadingMode = .original
    var showSummary = false
    var summaryRegenerateToken = 0
    var revision = 0
    var ready = false
    var summary: SummaryView?

    mutating func navigate(ready: Bool) {
        revision += 1
        self.ready = ready
        mode = .original
        showSummary = false
        summaryRegenerateToken = 0
        summary = nil
    }

    @MainActor
    init(url: URL, model: AppModel) {
        self.url = url
        translator = WebTranslator(model: model, key: "link:\(id.uuidString)")
    }

    var address: URL { current ?? url }
}

/// Keeps the last built article so redraws don't rebuild it.
final class ArticleCache {
    private var version: String?
    private var article: BuiltArticle?

    func article(_ version: String, build: () -> BuiltArticle) -> BuiltArticle {
        if version == self.version, let article { return article }
        let built = build()
        self.version = version
        article = built
        return built
    }
}

/// The AI summary across the top of the reader, above the text it pushes
/// down. Summarizes as soon as it opens when nothing is cached.
struct SummaryPanel: View {
    @Environment(\.readerPalette) private var palette
    @Environment(AppModel.self) private var model
    /// What is summarized; another one starts over.
    let id: String
    /// Longer summaries scroll within this height.
    let maxHeight: CGFloat
    var livePage = false
    private var configured: Bool { livePage ? model.localSummaryConfigured : model.summaryConfigured }
    /// Bumped by the reader (e.g. Command Palette) to force-regenerate.
    var regenerateToken = 0
    let cached: () -> SummaryView?
    let summarize: (_ force: Bool) async throws -> SummaryView?
    let close: () -> Void
    @State private var summary: SummaryView?
    @State private var loading = false
    @State private var errorText: String?
    @State private var detailsHeight: CGFloat = 20
    @State private var loadGeneration = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var handledRegenerateToken = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Summary", systemImage: "sparkles").font(.headline)
                if loading, summary != nil {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if (summary != nil || errorText != nil), configured {
                    Button { triggerLoad(force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .disabled(loading)
                        .help("Regenerate summary")
                        .accessibilityLabel("Regenerate Summary")
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Hide the summary")
                    .accessibilityLabel("Hide Summary")
            }
            ScrollView {
                details.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(detailsHeight, max(maxHeight, 80)))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: palette.codeBackground))
        .onChange(of: model.summaryCacheKey) { old, new in
            guard !livePage || old.language != new.language else { return }
            readCache(clearPage: livePage)
        }
        .task(id: id) {
            readCache()
            if regenerateToken != handledRegenerateToken {
                handledRegenerateToken = regenerateToken
                if configured { triggerLoad(force: true) }
            } else if summary == nil, configured {
                triggerLoad(force: false)
            }
        }
        .onChange(of: regenerateToken) { _, new in
            guard new != handledRegenerateToken else { return }
            handledRegenerateToken = new
            guard configured else { return }
            triggerLoad(force: true)
        }
        .onDisappear {
            loadTask?.cancel()
        }
    }

    @ViewBuilder
    private var details: some View {
        let bodySize = NSFont.preferredFont(forTextStyle: .body).pointSize
        VStack(alignment: .leading, spacing: 8) {
            if let errorText, summary != nil {
                HStack(spacing: 8) {
                    Text(errorText).foregroundStyle(Color(nsColor: palette.secondary))
                    Button("Try Again") { triggerLoad(force: true) }
                    Button { self.errorText = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Dismiss Error")
                }
                .font(.callout)
            }
            if let summary {
                VStack(alignment: .leading, spacing: 8) {
                    MathRichText(text: summary.tldr, font: .body.weight(.medium), pointSize: bodySize)
                    ForEach(Array(summary.points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•").foregroundStyle(Color(nsColor: palette.secondary))
                            MathRichText(text: point, font: .body, pointSize: bodySize)
                        }
                    }
                }
                .opacity(loading ? 0.55 : 1)
                .animation(.easeInOut(duration: 0.15), value: loading)
            } else if loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Summarizing…").foregroundStyle(Color(nsColor: palette.secondary))
                }
            } else if let errorText {
                HStack {
                    Text(errorText).foregroundStyle(Color(nsColor: palette.secondary))
                    Button("Try Again") { triggerLoad(force: true) }
                }
            } else if !configured {
                Text(livePage
                     ? "Set up a local provider and API key in Settings → Summaries to summarize this web page."
                     : "Add a provider in Settings → Summaries to summarize articles.").foregroundStyle(Color(nsColor: palette.secondary))
            } else {
                Button("Summarize") { triggerLoad(force: false) }
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func readCache(clearPage: Bool = false) {
        loadTask?.cancel()
        loadGeneration += 1
        loading = false
        summary = clearPage ? nil : cached()
        errorText = nil
    }

    private func triggerLoad(force: Bool) {
        guard configured else { return }
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        loading = true
        errorText = nil
        loadTask = Task {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            do {
                let result = try await summarize(force)
                guard !Task.isCancelled, generation == loadGeneration else { return }
                summary = result
            } catch {
                guard !Task.isCancelled, generation == loadGeneration else { return }
                errorText = (error as? EddyError)?.displayMessage ?? error.localizedDescription
            }
            if generation == loadGeneration { loading = false }
        }
    }
}

/// Prose that may contain LaTeX formulas (`$…$`, `$$…$$`, `\(…\)`, `\[…\]`),
/// rendered inline with baseline-aligned SwiftMath images and centered display
/// blocks while keeping surrounding text selectable.
private struct MathRichText: View {
    @Environment(\.readerPalette) private var palette
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let text: String
    let font: Font
    let pointSize: CGFloat

    var body: some View {
        let parts = model.richTextParts(text)
        if parts.count == 1, case let .inline(runs) = parts[0] {
            inlineText(runs).font(font)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case let .inline(runs):
                        inlineText(runs).font(font)
                    case let .displayMath(tex):
                        displayMath(tex)
                    }
                }
            }
        }
    }

    private func inlineText(_ runs: [RunView]) -> Text {
        let appearance = colorScheme.drawingAppearance
        var combined = Text(verbatim: "")
        for run in runs {
            if run.math {
                if let (img, descent) = MathRenderer.image(run.text, size: pointSize, display: false, appearance: appearance, color: palette.ink) {
                    combined = combined + Text(Image(nsImage: img)).baselineOffset(-descent)
                } else {
                    combined = combined + Text(verbatim: run.text)
                        .font(.system(size: pointSize * 0.88, design: .monospaced))
                        .foregroundStyle(Color(nsColor: palette.secondary))
                }
            } else {
                combined = combined + Text(verbatim: run.text)
            }
        }
        return combined
    }

    @ViewBuilder
    private func displayMath(_ tex: String) -> some View {
        let appearance = colorScheme.drawingAppearance
        if let (img, _) = MathRenderer.image(tex, size: pointSize * 1.15, display: true, appearance: appearance, color: palette.ink) {
            ScrollView(.horizontal, showsIndicators: false) {
                Image(nsImage: img)
                    .containerRelativeFrame(.horizontal, alignment: .center) { width, _ in
                        max(width, img.size.width)
                    }
            }
            .padding(.vertical, 2)
        } else {
            Text(verbatim: tex)
                .font(.system(size: pointSize * 0.9, design: .monospaced))
                .foregroundStyle(Color(nsColor: palette.secondary))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
        }
    }
}

struct Banner<Accessory: View>: View {
    @Environment(\.readerPalette) private var palette
    let icon: String
    let text: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
            Text(text).lineLimit(2)
            Spacer(minLength: 8)
            accessory
        }
        .font(.callout)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: palette.codeBackground), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.panel)
                .strokeBorder(Color(nsColor: palette.outline), lineWidth: 1)
        }
        .frame(maxWidth: 560)
    }
}

/// Previous/next through an ordered list (chapters, a feed's articles).
struct SequenceBar: View {
    let title: String
    let items: [ItemView]
    let current: String
    let open: (String) -> Void

    var body: some View {
        let index = items.firstIndex { $0.id == current } ?? 0
        HStack {
            Button { open(items[index - 1].id) } label: { Label("Previous", systemImage: "chevron.left") }
                .disabled(index == 0)
                .keyboardShortcut("[", modifiers: .command)
            Spacer()
            Text("\(title) · \(index + 1) of \(items.count)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button { open(items[index + 1].id) } label: { Label("Next", systemImage: "chevron.right") }
                .disabled(index + 1 >= items.count)
                .keyboardShortcut("]", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
