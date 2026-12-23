import EddyKit
import SwiftUI
import UIKit

struct MobileReader: View {
    let engine: EddyEngine
    let reading: MobileReading
    var item: ItemView { reading.item }
    var contents: [ItemView] { reading.contents }
    let visible: Bool
    let track: PaneTrack?
    var cover: CGFloat { track?.cover ?? 0 }
    let back: (() -> Void)?
    let navigate: (String) -> Void
    let changed: () -> Void
    @State private var motion = ReaderMotion()
    @AppStorage("reader.appearance") private var appearance = ReaderAppearance.auto
    @Environment(\.colorScheme) private var appScheme

    var body: some View {
        OpenReader(input: self, motion: motion, appScheme: appScheme)
            .environment(\.readerPalette, appearance.palette(for: appScheme))
            .environment(\.colorScheme, appearance.scheme ?? appScheme)
            .id(item.id)
            .id(ObjectIdentifier(engine))
    }
}

/// Keep just the outgoing viewport across the item ID change. Its session
/// can flush immediately, and the scroll view's bounce cannot undo a turn.
@MainActor
@Observable
private final class ReaderMotion {
    struct Turn {
        let id = UUID()
        let target: String
        let next: Bool
        let expanded: Bool
        let snapshot: UIView?
    }

    @ObservationIgnored weak var viewport: UIView?
    var turn: Turn?
}

private struct ReaderSnapshot: UIViewRepresentable {
    let snapshot: UIView
    func makeUIView(context: Context) -> UIView { snapshot }
    func updateUIView(_ view: UIView, context: Context) {}
}

private enum ReaderSheet: String, Identifiable {
    case contents, summary, typography, tags, code
    var id: String { rawValue }
}

private struct ProgressSlot: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct DismissOnCover: ViewModifier {
    let track: PaneTrack?
    let visible: Bool
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: !visible || (track?.cover ?? 0) > 0) { _, covered in
            if covered { dismiss() }
        }
    }
}

private struct OpenReader: View {
    let appScheme: ColorScheme
    let input: MobileReader
    let motion: ReaderMotion
    let previous: ItemView?
    let next: ItemView?
    @Environment(\.paneInsets) private var insets
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(MobileModel.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.readerPalette) private var palette
    private var typographyPreferences = ReaderTypographyPreferences()

    @Environment(\.readerBar) private var readerBar
    @Environment(\.readerFocus) private var focus
    @Environment(\.readerBarPinned) private var pinned
    @Environment(\.duoStatusWidth) private var statusWidth
    private var compactHeader: Bool { statusWidth > 0 && !trackpad }
    private var topPadding: CGFloat {
        compactHeader ? max(6, (insets.top - Theme.paneControlSize) / 2) : insets.top + 2
    }
    private var topClearance: CGFloat {
        readerBar == nil && !trackpad ? topPadding + Theme.paneControlSize + 8 : insets.top + 10
    }
    @Environment(\.readerInlineBrowser) private var inlineBrowser
    @Environment(\.readerTrackpad) private var trackpad
    @State private var page: (browser: BrowserPage, articleSize: CGSize)?
    @State private var browserSheet: BrowserLink?
    @State private var imageGallery: ArticleImageGallery?
    @State private var playableMedia: PlayableMediaURL?
    @State private var session: ReadingSession
    @State private var arrived = false
    @State private var expanded = true
    private enum Completion { case idle, confirming, checked }
    @State private var completion = Completion.idle
    @State private var sheet: ReaderSheet?
    @State private var setup: MobileAIPage?
    @State private var summarySettings = false
    @State private var reload = 0

    init(input: MobileReader, motion: ReaderMotion, appScheme: ColorScheme) {
        self.appScheme = appScheme
        self.input = input
        self.motion = motion
        if let turn = motion.turn, turn.target == input.item.id {
            _expanded = State(initialValue: turn.expanded)
        }
        let index = input.contents.firstIndex { $0.id == input.item.id }
        previous = index.flatMap { $0 > 0 ? input.contents[$0 - 1] : nil }
        next = index.flatMap { $0 + 1 < input.contents.count ? input.contents[$0 + 1] : nil }
        _session = State(initialValue: ReadingSession(engine: input.engine, item: input.item, changed: input.changed))
    }

    private var animation: Animation? { reduceMotion ? nil : .snappy(duration: 0.26) }

    private func setExpanded(_ show: Bool) {
        if completion != .idle { completion = .idle }
        if !trackpad && !pinned && !voiceOver && expanded != show { withAnimation(animation) { expanded = show } }
    }

    private func toggleControls() {
        if completion == .confirming {
            completion = .idle
            return
        }
        if !trackpad && !pinned { withAnimation(animation) { expanded.toggle() } }
    }

    private func askToFinish() {
        guard input.visible, input.cover == 0, !session.loading, !session.savingRead else { return }
        Haptics.medium()
        completion = .confirming
    }

    private func finishReading() {
        guard completion == .confirming, input.visible, input.cover == 0 else { return }
        Task {
            let marked = await session.markRead()
            guard marked, completion == .confirming else { completion = .idle; return }
            Haptics.success()
            completion = .checked
        }
    }

    private var turn: ReaderMotion.Turn? {
        guard input.visible, motion.turn?.target == input.item.id else { return nil }
        return motion.turn
    }

    private func navigate(_ id: String) {
        guard input.visible, turn == nil || arrived,
              let from = input.contents.firstIndex(where: { $0.id == input.item.id }),
              let to = input.contents.firstIndex(where: { $0.id == id }), from != to else { return }
        completion = .idle
        motion.turn = ReaderMotion.Turn(target: id, next: to > from, expanded: expanded,
                                        snapshot: motion.viewport?.snapshotView(afterScreenUpdates: false))
        input.navigate(id)
    }

    private func positioned(_ view: UIView) {
        motion.viewport = view
        arrive()
    }

    private func arrive() {
        guard let turn, !arrived else { return }
        let slide = Animation.timingCurve(0.22, 0.72, 0.24, 1, duration: 0.42)
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : slide, completionCriteria: .removed) {
            arrived = true
            expanded = true
        } completion: {
            if motion.turn?.id == turn.id { motion.turn = nil }
        }
    }

    private func pages(size: CGSize) -> some View {
        let turn = turn
        let waiting = turn != nil && !arrived
        let travel = reduceMotion ? 0 : size.height * (turn?.next == true ? 1 : -1)
        return ZStack {
            canvas(width: size.width)
                .frame(width: size.width, height: size.height)
                // Slide the panes and clip the page as usual. TextKit needs
                // the final width when it restores the first visible line.
                .animation(nil, value: focus == nil ? nil : size.width)
                .offset(y: waiting ? travel : 0)
                .opacity(waiting && (reduceMotion || turn?.snapshot == nil) ? 0 : 1)
            if let snapshot = turn?.snapshot {
                ReaderSnapshot(snapshot: snapshot)
                    .frame(width: size.width, height: size.height)
                    .offset(y: arrived ? -travel : 0)
                    .opacity(arrived && reduceMotion ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .clipped()
        // A second swipe can begin while the first slide is settling.
        .allowsHitTesting(!waiting)
    }

    private var readingSurface: some View {
        GeometryReader { geo in
            ZStack {
                Color(uiColor: palette.page)
                // Changing panes while browsing should only reflow the web page.
                // Restore the article at its final width when the browser closes.
                pages(size: page?.articleSize ?? geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)
                if input.visible && session.hasText && !session.showsPDF && (!trackpad || session.pull != nil) {
                    ReadingFeedback(session: session, reading: input.reading, previous: previous, next: next)
                        .opacity(turn == nil || arrived ? 1 : 0)
                        .allowsHitTesting(false)
                }
                if session.showRemoteResumeBanner && expanded && !session.showsPDF {
                    VStack {
                        HStack(spacing: 10) {
                            Text("Continued from another device.").font(.footnote)
                            if session.localPosition != nil {
                                Button("Go Back") { session.returnToLocalPosition() }
                            }
                            Button("Dismiss", systemImage: "xmark") { session.showRemoteResumeBanner = false }
                                .labelStyle(.iconOnly)
                        }
                        .padding(10)
                        .background(Color(uiColor: palette.codeBackground), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.top, topClearance)
                        Spacer()
                    }
                }
                if readerBar == nil && !trackpad {
                    let mediaSurface = session.mediaSet != nil
                    controls(width: geo.size.width)
                        .environment(\.colorScheme, mediaSurface ? .dark : scheme)
                        .foregroundStyle(mediaSurface ? Color.white : palette.text)
                        .tint(mediaSurface ? Theme.accent : palette.tint)
                        .allowsHitTesting(input.visible)
                        .accessibilityHidden(!input.visible)
                }
            }
            .onChange(of: session.browser?.id) {
                guard let link = session.browser else { return }
                session.browser = nil
                completion = .idle
                if inlineBrowser {
                    session.flush()
                    page = (BrowserPage(url: link.url, engine: session.engine), geo.size)
                } else { browserSheet = link }
            }
        }
        .allowsHitTesting(page == nil)
        .accessibilityHidden(page != nil)
        .preference(key: ReaderBarContent.self, value: barContent)
        .preference(key: ReaderBrowserActive.self, value: page != nil && input.visible)
        .overlay {
            if let page {
                InAppBrowser(page: page.browser, visible: input.visible) { self.page = nil }
                    .background(Theme.page)
                    .foregroundStyle(Theme.text1)
                    .tint(Theme.accent)
                    .environment(\.colorScheme, appScheme)
            }
        }
        .transformPreference(ReaderBarContent.self) { buttons in
            // Use the active surface's own actions, including the browser's.
            guard trackpad, input.visible, let actions = buttons else { return }
            buttons = AnyView(DuoTrackpad(session: session, web: page?.browser,
                                          viewport: { motion.viewport }, actions: actions,
                                          previousID: previous?.id, nextID: next?.id,
                                          turn: { forward in
                                              if let item = forward ? next : previous { navigate(item.id) }
                                          },
                                          confirming: completion == .confirming, checked: completion == .checked,
                                          hold: askToFinish, confirm: finishReading, cancel: { completion = .idle })
                .id(input.item.id))
        }
        .onChange(of: trackpad) {
            completion = .idle
            expanded = true
        }
        .onChange(of: pinned) { if pinned { expanded = true } }
        .onChange(of: readerBar) { completion = .idle }
        .task(id: session.showRemoteResumeBanner) {
            guard session.showRemoteResumeBanner else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { session.showRemoteResumeBanner = false }
        }
        .task(id: turn?.id) {
            // Normally positioning starts the slide. If a fetch is slow,
            // slide to the loading state instead of freezing the old page.
            guard turn != nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { arrive() }
        }
        // Show the check before using the same turn as a pull at the end.
        // The item owns this task, so a new selection cannot turn the old list.
        .task(id: completion) {
            guard completion == .checked, let next else { return }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 320 : 620))
            if !Task.isCancelled, completion == .checked { navigate(next.id) }
        }
        .modifier(DismissOnCover(track: input.track, visible: input.visible) { completion = .idle })
        .onChange(of: sheet) {
            completion = .idle
            if sheet == nil { session.codeMenu = nil }
        }
        .onChange(of: session.readingState) { if !session.finished && completion == .checked { completion = .idle } }
    }

    var body: some View {
        readingSurface
        .onChange(of: input.visible, initial: true) {
            // An iPad list selection can supersede a turn while its item loads.
            if let target = motion.turn?.target, target != input.item.id || !input.visible {
                motion.turn = nil
            }
            if !input.visible { store.deferPendingReload() }
            session.setVisible(input.visible)
            if input.visible && !session.loading { session.reportInitialViewport() }
        }
        .onChange(of: session.switching) {
            if input.visible && !session.switching && session.atTextEnd { session.reportInitialViewport() }
        }
        .task(id: reload) { if reload > 0 { await session.open() } }
        .onChange(of: store.erased) {
            guard store.erased else { return }
            page = nil
            browserSheet = nil
            imageGallery = nil
            playableMedia = nil
            sheet = nil
            setup = nil
            summarySettings = false
            session.close(erased: true)
        }
        .onDisappear { session.close(erased: store.erased) }
        .onChange(of: phase) { _, phase in
            if phase != .active {
                completion = .idle
                session.flush()
            }
        }
        .onChange(of: input.item.starred) { _, value in session.starred = value }
        .onChange(of: input.item.readingState) { _, value in session.readingState = value }
        .onChange(of: store.aiSettingsChange) { _, change in
            guard !session.loading else { return }
            session.refreshAI(role: change?.role)
        }
        .onChange(of: store.translationCache) { _, next in session.refreshTranslationCache(next) }
        .onChange(of: store.summaryCache) { _, next in session.refreshSummaryCache(next) }
        .onChange(of: store.readingRules(for: input.item.sourceId)) {
            guard input.visible, !session.loading else { return }
            Task { await session.applyRules() }
        }
        .onChange(of: session.codeMenu) { _, id in
            if id != nil { sheet = .code }
        }
        .fullScreenCover(item: $imageGallery) { gallery in
            ArticleImageViewer(engine: input.engine, gallery: gallery)
        }
        .fullScreenCover(item: $playableMedia) { target in
            ArticleVideoPlayer(engine: input.engine, url: target.url)
        }
        .sheet(item: $browserSheet) {
            InAppBrowser(url: $0.url, engine: session.engine)
                .environment(\.colorScheme, appScheme)
                .preferredColorScheme(appScheme)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = BrowserLink(url) else { return .discarded }
            session.browser = link
            return .handled
        })
        .sheet(item: $setup) { $0.preferredColorScheme(scheme) }
        .sheet(item: $sheet) { panel in
            readerPanel(panel)
                .preferredColorScheme(scheme)
                .presentationDetents(panel == .typography ? [.fraction(0.8), .large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("Reader", isPresented: Binding(get: { session.message != nil && sheet == nil }, set: {
            if !$0 { session.message = nil }
        })) {
            if session.needsConfirmation {
                Button("Continue with New Model") { session.confirmContinuation() }
                Button("Translate Again") { session.translateAgain() }
                Button("Cancel", role: .cancel) { session.cancelProviderChange() }
            } else {
                Button("OK") { session.message = nil }
            }
        } message: {
            Text(session.message ?? "")
        }
    }

    @ViewBuilder private func canvas(width: CGFloat) -> some View {
        let top = topClearance
        let bottom = trackpad ? 10 : insets.bottom + (readerBar == nil ? ReaderDockLayout.clearance : 10)
        if session.loading || session.resolvingMedia || (!session.hasText && session.switching) {
            ProgressView(session.switching ? "Loading Full Text…" : "Loading…")
        } else if session.showsPDF, let pdf = session.pdf {
            PageReader(document: pdf, target: session.pageTarget, visible: input.visible && page == nil,
                       top: top, bottom: bottom, onPage: { session.report(page: $0) },
                       onTap: toggleControls, onScroll: setExpanded, onPositioned: positioned)
        } else if let media = session.mediaSet {
            MobileMediaView(engine: input.engine, item: input.item, media: media, topInset: top, bottomInset: bottom,
                            onReload: { Task { await session.reloadMedia(force: true) } },
                            onTapChrome: toggleControls, onOpenImage: { imageGallery = $0 })
        } else if let doc = session.document, !doc.blocks.isEmpty {
            let compactLayout = width < 640 || trackpad
            let edge = typographyPreferences.style.margin.horizontalInset(containerWidth: width, compactLayout: compactLayout)
            let clearance: CGFloat = next == nil && !trackpad ? 48 : 0
            let style = MobileTextStyle(typography: typographyPreferences.style, language: session.language,
                                        translationRevision: session.translationRevision, palette: palette, thread: session.thread,
                                        appearance: scheme == .dark ? .dark : .light)
            ArticleTextView(session: session, item: input.item, document: doc, style: style,
                            target: session.textTarget, findRequest: session.findRequest, visible: input.visible && page == nil,
                            trackpad: trackpad, width: width,
                            insets: UIEdgeInsets(top: top, left: edge, bottom: bottom + clearance, right: edge),
                            previous: previous, next: next, navigate: navigate,
                            onTap: toggleControls, onScroll: setExpanded, onPositioned: positioned,
                            onOpenImage: { imageGallery = $0 },
                            onOpenMedia: { url in
                                if isDirectPlayableMedia(url) {
                                    playableMedia = PlayableMediaURL(url: url)
                                } else if let link = BrowserLink(url) {
                                    session.browser = link
                                }
                            })
        } else if session.canRecoverFullText {
            ContentUnavailableView {
                Label(input.item.title, systemImage: "doc.text")
            } description: {
                Text(session.failure ?? (session.emptyFeedVersion
                    ? "This subscription includes a link without the article text."
                    : "The article text isn’t available on this device."))
            } actions: {
                Button("Load Full Text") { Task { await session.loadFullText() } }
                    .paneAction(prominent: true)
                if session.isMedia {
                Button("Reload Media", systemImage: "arrow.clockwise") {
                    Task { await session.reloadMedia(force: true) }
                }.disabled(session.resolvingMedia)
            }
            if let url = session.sourceURL { Link("Open in Eddy", destination: url) }
            }
        } else {
            ContentUnavailableView {
                Label("Unable to open this item", systemImage: "doc.text")
            } description: {
                Text(session.failure ?? "The text is unavailable.")
            } actions: {
                Button("Retry") { reload += 1 }.paneAction()
                if session.isMedia {
                Button("Reload Media", systemImage: "arrow.clockwise") {
                    Task { await session.reloadMedia(force: true) }
                }.disabled(session.resolvingMedia)
            }
            if let url = session.sourceURL { Link("Open in Eddy", destination: url) }
            }
        }
    }

    private var hasContents: Bool {
        session.pdf != nil || input.contents.count > 1 || session.hasText
    }

    private var contentsTitle: String {
        if input.reading.isBook { return "Chapters" }
        if input.item.kind == .feed, input.contents.count > 1,
           input.contents.allSatisfy({ $0.sourceId == input.item.sourceId }) { return "Articles" }
        return "Contents"
    }

    private func more(_ layout: ReaderDockLayout) -> some View {
        Menu {
            if (readerBar != nil || trackpad) && hasContents {
                Button(contentsTitle, systemImage: "list.bullet") { sheet = .contents }
            }
            if readerBar != nil && !trackpad {
                Button(session.starred ? "Unstar" : "Star", systemImage: "star") { Task { await session.toggleStar() } }
            }
            Button("Tags", systemImage: "tag") { sheet = .tags }
            if !session.showsPDF, let doc = session.document {
                Button("Find in Article", systemImage: "magnifyingglass") { session.findRequest += 1 }
                if doc.blocks.contains(where: { $0.commentDepth > 0 }) {
                    threadMenu(doc)
                }
                if session.localPosition != nil {
                    Button("Back to This Device’s Position", systemImage: "arrow.uturn.backward") {
                        session.returnToLocalPosition()
                    }
                }
            }
            if !trackpad && !layout.translate && session.hasText && !session.switching {
                if session.canTranslate {
                    Menu("Translate", systemImage: "translate") { languageMenu }
                } else {
                    Button("Translate", systemImage: "translate") { setup = MobileAIPage(id: .translation) }
                }
            }
            if !trackpad && !layout.summary && !session.switching && (session.hasText || session.summary != nil) {
                Button("Summary", systemImage: "sparkles", action: showSummaryPanel)
            }
            if !session.showsPDF && session.hasText { styleButton }
            if session.pdf != nil && session.hasText {
                Button(session.showsPDF ? "Reflow Text" : "Show PDF", systemImage: "doc.richtext") {
                    session.toggleReflow()
                }
            }
            if session.isMedia {
                Button("Reload Media", systemImage: "arrow.clockwise") {
                    Task { await session.reloadMedia(force: true) }
                }.disabled(session.resolvingMedia)
            }
            if let url = session.sourceURL {
                if layout.overflowFullText, let action = session.fullTextAction {
                    Button(action.rawValue, systemImage: "text.page", action: switchVersion)
                        .disabled(session.switching)
                }
                // The vertical menu is hosted outside this reader's openURL environment.
                Button("Open in Eddy", systemImage: "safari") { session.browser = BrowserLink(url) }
                ShareLink(item: url)
            }
            if !session.finished {
                Button("Mark as Read", systemImage: "checkmark.circle") {
                    Task { _ = await session.markRead() }
                }.disabled(session.savingRead)
            }
            if session.readingState != .unread {
                Button("Mark as Unread", systemImage: "circle.inset.filled") {
                    Task { _ = await session.markUnread() }
                }.disabled(session.savingRead)
            }
            if let previous {
                Button("Previous", systemImage: "arrow.up") { navigate(previous.id) }
            }
            if let next {
                Button("Next", systemImage: "arrow.down") { navigate(next.id) }
            }
        } label: {
            Label("More actions", systemImage: "ellipsis")
        }
        .labelStyle(.iconOnly)
        .paneButton()
    }

    private var barContent: AnyView? {
        guard input.visible, page == nil else { return nil }
        if trackpad { return AnyView(padActions) }
        guard let readerBar else { return nil }
        return AnyView(verticalControls(height: readerBar.frame.height)
            .environment(\.readerPalette, palette)
            .environment(\.colorScheme, scheme)
            .foregroundStyle(palette.text)
            .tint(palette.tint))
    }

    private var translationButton: some View {
        let original = session.language == .original || session.showsPDF
        return Button(session.translating ? "Stop Translation" : "Translate",
               systemImage: session.translating ? "stop.circle" : "translate") {
            if session.canTranslate { session.toggleTranslation() }
            else { setup = MobileAIPage(id: .translation) }
        }
        .paneButton()
        .foregroundStyle(trackpad ? (original ? Theme.text1 : Theme.accent) : (original ? palette.text : palette.tint))
        .contextMenu { languageMenu }
        .accessibilityValue(session.showsPDF ? ReadingLanguage.original.rawValue : session.language.rawValue)
        .disabled(session.switching)
    }

    private var starButton: some View {
        Button(session.starred ? "Unstar" : "Star", systemImage: session.starred ? "star.fill" : "star") {
            Task { await session.toggleStar() }
        }.paneButton().disabled(session.savingStar)
    }

    private var padActions: some View {
        HStack(spacing: 0) {
            if let back = input.back {
                Button("Back to list", systemImage: "chevron.backward", action: back).paneButton()
                Spacer(minLength: 0)
            }
            if session.hasText {
                translationButton
                Spacer(minLength: 0)
            }
            if session.hasText || session.summary != nil {
                Button("Summary", systemImage: "sparkles", action: showSummaryPanel).paneButton()
                    .disabled(session.switching)
                Spacer(minLength: 0)
            }
            starButton
            Spacer(minLength: 0)
            more(ReaderDockLayout(width: 0, hasContents: hasContents, hasText: session.hasText,
                                  fullText: session.fullTextAction != nil, hasSummary: session.summary != nil))
        }
    }

    private func verticalControls(height: CGFloat) -> some View {
        let available = max(0, height - 8)
        let spacing: CGFloat = 6
        let slots = Int((available - spacing) / (Theme.paneControlSize + spacing))
        let extras = (pinned || expanded) ? slots - 3 - (input.back == nil ? 0 : 1) - (focus == nil ? 0 : 1) : 0
        let layout = ReaderDockLayout(width: 0, hasContents: hasContents, hasText: session.hasText,
                                      fullText: session.fullTextAction != nil, hasSummary: session.summary != nil)
        return ScrollView(.vertical) {
            VStack(spacing: spacing) {
                if let back = input.back {
                    Button("Back to list", systemImage: "chevron.backward", action: back).paneButton()
                }
                if let focus {
                    Button(focus.wrappedValue ? "Show list" : "Focus", systemImage: focus.wrappedValue ?
                           "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right") {
                        withAnimation(animation) { focus.wrappedValue.toggle() }
                    }.paneButton()
                }
                Spacer(minLength: 0)
                if session.hasText {
                    translationButton
                }
                if extras > 0 && session.hasText {
                    Button("Summary", systemImage: "sparkles", action: showSummaryPanel).paneButton()
                }
                if extras > 1 {
                    starButton
                }
                if extras > 2 && hasContents {
                    Button(contentsTitle, systemImage: "list.bullet") { sheet = .contents }.paneButton()
                }
                Spacer(minLength: 0)
                Color.clear.frame(width: Theme.paneControlSize, height: Theme.paneControlSize)
                    .anchorPreference(key: ProgressSlot.self, value: .bounds) { $0 }
                more(layout)
            }
            .frame(maxWidth: .infinity, minHeight: available)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .labelStyle(.iconOnly)
        .padding(.vertical, 4)
        // The expanded capsule extends beyond the narrow scroll view. Follow
        // its slot, keeping the outer end fixed on either system edge.
        .overlayPreferenceValue(ProgressSlot.self) { slot in
            if let slot {
                GeometryReader { proxy in
                    let rect = proxy[slot]
                    let left = readerBar?.edge == .leading
                    let confirming = completion == .confirming
                    let width = confirming ? 154 : rect.width
                    ZStack(alignment: left ? .leading : .trailing) {
                        if confirming {
                            ReadConfirmation(title: "Mark as Read", confirm: finishReading, cancel: { completion = .idle })
                                .frame(width: width, height: rect.height)
                                .transition(.opacity)
                        } else {
                            ReadingProgress(session: session, expanded: expanded, width: rect.width,
                                            checked: completion == .checked, confirming: false,
                                            toggle: toggleControls, hold: askToFinish, vertical: true)
                                .frame(width: rect.width, height: rect.height)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: width, height: rect.height, alignment: left ? .leading : .trailing)
                    .clipShape(Capsule())
                    .paneGlass(interactive: true)
                    .position(x: left ? rect.minX + width / 2 : rect.maxX - width / 2, y: rect.midY)
                    .animation(animation, value: confirming)
                }
            }
        }
    }

    private func controls(width: CGFloat) -> some View {
        let layout = ReaderDockLayout(width: width, hasContents: hasContents, hasText: session.hasText,
                                      fullText: session.fullTextAction != nil,
                                      hasSummary: session.summary != nil)
        return ZStack(alignment: .topTrailing) {
            if expanded {
                HStack {
                    if let back = input.back {
                        Button("Back to list", systemImage: "chevron.backward", action: back)
                            .labelStyle(.iconOnly)
                            .paneButton()
                    }
                    if let focus {
                        Button(focus.wrappedValue ? "Show list" : "Focus", systemImage: "rectangle.split.2x1") {
                            focus.wrappedValue.toggle()
                        }.labelStyle(.iconOnly).paneButton()
                    }
                    Spacer()
                    if session.translating || session.switching || session.summarizing { ProgressView().padding(.trailing, 8) }
                    more(layout)
                }
                .padding(.top, topPadding)
                .padding(.trailing, compactHeader ? statusWidth - ReaderDockLayout.margin : 0)
                .transition(.opacity)
                .modifier(SlidingControls(track: input.track, surface: .reader, top: true))
            }
            readerDock(layout)
                .modifier(SlidingControls(track: input.track, surface: .reader))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, insets.bottom + 6)
        }
        .padding(.horizontal, ReaderDockLayout.margin)
    }

    private func threadMenu(_ doc: DocumentView) -> some View {
        Menu("Thread", systemImage: "bubble.left.and.bubble.right") {
            let opCount = doc.blocks.reduce(0) { count, block in
                if case let .commentHeader(_, isOp, _, _, _) = block.kind, isOp { return count + 1 }
                return count
            }
            if opCount > 0 {
                Toggle("OP Only (\(opCount))", isOn: $session.thread.opOnly)
            }
            Button("Collapse All Replies") { session.thread.collapse(doc.blocks, nestedOnly: false) }
            if doc.blocks.contains(where: { $0.commentDepth > 1 }) {
                Button("Collapse Nested Replies") { session.thread.collapse(doc.blocks, nestedOnly: true) }
            }
            Button("Expand All Replies") { session.thread.collapsed.removeAll() }
                .disabled(session.thread.collapsed.isEmpty)
        }
    }

    private func switchVersion() {
        Task { await session.switchVersion() }
    }

    private func readerDock(_ layout: ReaderDockLayout) -> some View {
        let step = layout.step
        let confirming = completion == .confirming
        let showTools = expanded && !confirming
        let end = showTools ? step : ReaderDockLayout.height
        let leftWidth = confirming ? min(154, max(0, layout.available - end - 12)) : end
        return HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                ReadingProgress(session: session, expanded: showTools, width: end,
                                checked: completion == .checked, confirming: confirming,
                                toggle: toggleControls, hold: askToFinish)
                    .opacity(confirming ? 0 : 1)
                    .allowsHitTesting(!confirming)
                    .accessibilityHidden(confirming)
                if confirming {
                    ReadConfirmation(title: "Mark as Read", confirm: finishReading, cancel: { completion = .idle })
                        .transition(.opacity)
                }
            }
            .frame(width: leftWidth, alignment: .leading)
            HStack(spacing: 0) {
                if layout.summary {
                    Button(action: showSummaryPanel) {
                        ReaderSymbol("Summary", "sparkles", width: step)
                            .foregroundStyle(session.summary == nil ? palette.text : palette.tint)
                    }
                    .disabled(session.switching)
                }
                if layout.translate {
                    if session.canTranslate {
                        Button(action: session.toggleTranslation) {
                            ReaderSymbol("Translate", "translate", width: step)
                                .foregroundStyle(session.language == .original || session.showsPDF ? palette.text : palette.tint)
                        }
                        .contextMenu { languageMenu }
                        .accessibilityValue(session.showsPDF ? ReadingLanguage.original.rawValue : session.language.rawValue)
                        .disabled(session.switching)
                    } else {
                        Button { setup = MobileAIPage(id: .translation) } label: {
                            ReaderSymbol("Translate", "translate", width: step)
                        }
                    }
                }
                if layout.fullText, let action = session.fullTextAction {
                    Button(action: switchVersion) {
                        ReaderSymbol(action.rawValue, "text.page", width: step)
                            .foregroundStyle(session.document?.origin == .extracted ? palette.tint : palette.text)
                    }
                    .accessibilityIdentifier("Reader.fullText")
                    .disabled(session.switching)
                }
            }
            .modifier(ReaderExtras(expanded: showTools, width: layout.toolsWidth, alignment: .leading))

            Spacer(minLength: 0)

            Button { Task { await session.toggleStar() } } label: {
                ReaderSymbol(session.starred ? "Unstar" : "Star", session.starred ? "star.fill" : "star", width: step)
                    .foregroundStyle(session.starred ? Theme.star : palette.text)
            }
            .disabled(session.savingStar)
            .modifier(ReaderExtras(expanded: showTools, width: step, alignment: .trailing))
            if hasContents {
                Button { sheet = .contents } label: {
                    ReaderSymbol(contentsTitle, "list.bullet", width: end)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .padding(.horizontal, showTools ? ReaderDockLayout.padding : 0)
        .frame(width: showTools ? layout.expandedWidth : layout.available, height: ReaderDockLayout.height)
        .background {
            ReaderGlass(layout: layout, expanded: showTools, hasContents: hasContents, leftWidth: leftWidth)
                .allowsHitTesting(false)
        }
        .animation(animation, value: confirming)
    }

    @ViewBuilder private var languageMenu: some View {
        Picker("Reading language", selection: Binding(get: { session.showsPDF ? .original : session.language },
                                                     set: { session.choose($0) })) {
            ForEach(ReadingLanguage.allCases, id: \.self) { language in Text(language.rawValue).tag(language) }
        }
        if session.translating {
            Button("Stop Translation", systemImage: "stop.circle") { session.pauseTranslation() }
        }
        if session.canGenerateTranslation && !session.translating {
            if session.needsConfirmation {
                Button("Continue with New Model") { session.confirmContinuation() }
            }
            if session.paired && session.localTranslationAvailable {
                Button("Use Local") { session.choose(session.preferred, server: false) }
                Button("Use Server") { session.choose(session.preferred, server: true) }
            }
            if session.translation?.complete == false && !session.needsConfirmation {
                Button("Continue Translation", systemImage: "play.circle") {
                    session.choose(session.language == .original ? session.preferred : session.language)
                }
            }
            Button("Translate Again", systemImage: "arrow.clockwise") {
                session.translateAgain()
            }
        }
        Button("Translation Settings", systemImage: "gearshape") { setup = MobileAIPage(id: .translation) }
    }

    private func showSummaryPanel() {
        if session.canSummarize { sheet = .summary }
        else { setup = MobileAIPage(id: .summary) }
    }

    private var styleButton: some View {
        Button("Typography", systemImage: "textformat.size") { sheet = .typography }
    }

    private func readerPanel(_ panel: ReaderSheet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(panel == .contents ? contentsTitle : panel.rawValue.capitalized).font(.title2.bold())
                Spacer()
                Button("Done") { sheet = nil }.paneAction()
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            switch panel {
            case .tags:
                ReaderTags(engine: input.engine, itemID: input.item.id, changed: store.changed)
            case .code:
                if let id = session.codeMenu, let block = session.document?.blocks.first(where: { $0.id == id }),
                   case let .code(language, text, _) = block.kind {
                    List {
                        Button("Copy Code", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = text
                            sheet = nil
                        }
                        Button("Automatic") {
                            sheet = nil
                            Task { await session.setLanguage(nil, for: id) }
                        }
                        ForEach(session.engine.highlightLanguages(), id: \.self) { choice in
                            Button {
                                sheet = nil
                                Task { await session.setLanguage(choice, for: id) }
                            } label: {
                                HStack { Text(choice); Spacer(); if choice == language { Image(systemName: "checkmark") } }
                            }
                        }
                    }.listStyle(.plain)
                }
            case .contents:
                contents
            case .summary:
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if session.summarizing { ProgressView("Summarizing…") }
                        if let summary = session.summary {
                            Text(summary.tldr).font(.headline)
                            ForEach(summary.points.indices, id: \.self) { index in Text("•  " + summary.points[index]) }
                        }
                        if let failure = session.summaryFailure {
                            if session.paired && session.localSummaryAvailable {
                                Button("Try Local") { session.summarize(force: true, server: false) }
                                Button("Try Server") { session.summarize(force: true, server: true) }
                            }
                            Text(failure).foregroundStyle(Theme.danger)
                        } else if session.summary == nil && !session.summarizing {
                            Text("A summary is not available yet.")
                        }
                        if !session.summarizing {
                            HStack {
                                if session.canGenerateSummary && session.hasText {
                                    Button(session.summary == nil ? "Retry" : "Regenerate") {
                                        session.summarize(force: true)
                                    }.paneAction()
                                }
                                Button("Summary Settings", systemImage: "gearshape") {
                                    summarySettings = true
                                }.paneAction().labelStyle(.iconOnly)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .textSelection(.enabled)
                }
                .onAppear { session.summarize() }
                .sheet(isPresented: $summarySettings) {
                    MobileAIPage(id: .summary).preferredColorScheme(scheme)
                }
            case .typography:
                TypographySettings(appScheme: appScheme)
            }
        }
        .foregroundStyle(Theme.text1)
    }

    private var contents: some View {
        let headings = session.document?.blocks.filter { block in
            if case .heading = block.kind { return true }
            return false
        } ?? []
        return List {
            if !headings.isEmpty {
                Section("In This Document") {
                    ForEach(headings, id: \.id) { block in
                        Button(block.kind.plainText) {
                            sheet = nil
                            session.jump(to: block.id)
                        }
                    }
                }
            }
            if let pdf = session.pdf {
                Section("Pages") {
                    ForEach(0..<pdf.pageCount, id: \.self) { page in
                        Button {
                            sheet = nil
                            session.showPage(page)
                        } label: {
                            HStack {
                                Text("Page \(page + 1)")
                                Spacer()
                                if page == session.page { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
            }
            if input.contents.count > 1 {
                Section(input.reading.isBook ? "Chapters" : "Reading List") {
                    ForEach(input.contents, id: \.id) { entry in
                        Button {
                            sheet = nil
                            if entry.id != input.item.id { navigate(entry.id) }
                        } label: {
                            HStack {
                                Text(entry.title).lineLimit(3)
                                Spacer()
                                if entry.id == input.item.id { Image(systemName: "checkmark") }
                            }
                            .padding(.leading, CGFloat(min(4, entry.chapterLevel)) * 12)
                        }
                    }
                }
            } else if headings.isEmpty && session.pdf == nil, let first = session.document?.blocks.first {
                Button("Beginning of Article") {
                    sheet = nil
                    session.jump(to: first.id)
                }
            }
        }
        .listStyle(.plain)
    }
}

/// Only this overlay observes the continuous pull. TextKit keeps its layout,
/// and the reading-position ring stays independent of the turn gesture.
private struct ReadingFeedback: View {
    @Environment(\.readerPalette) private var palette
    let session: ReadingSession
    @Environment(\.readerTrackpad) private var trackpad
    let reading: MobileReading
    let previous: ItemView?
    let next: ItemView?
    @Environment(\.paneInsets) private var insets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let pull = session.pull {
                capsule(pull)
                    .id(pull.next)
            } else if next == nil && session.atTextEnd {
                Text(reading.boundary(next: true))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.detail)
                    .accessibilityIdentifier("Reader.boundary")
                    .padding(.bottom, insets.bottom + ReaderDockLayout.clearance + 10)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: session.pull == nil)
    }

    private func capsule(_ pull: ReadingPull) -> some View {
        let target = pull.next ? next : previous
        let cue = pull.next ? "Release for next" : "Release for previous"
        let boundary = reading.boundary(next: pull.next)
        let arrow = pull.next ? "arrow.up" : "arrow.down"
        let stop = pull.next ? "arrow.down.to.line" : "arrow.up.to.line"
        let inset = pull.next
            ? (trackpad ? 12 : insets.bottom + ReaderDockLayout.clearance)
            : insets.top + (trackpad ? 8 : 62)
        let direction: CGFloat = pull.next ? 1 : -1
        // Move quickly out of the safe area, then slow down as the circle
        // grows. Only the change from circle to capsule gets a spring.
        let remaining = 1 - pull.progress
        let travel = direction * (inset + 40)
        let offset = travel * remaining * remaining * remaining
        let size: CGFloat = reduceMotion ? 50 : 22 + 30 * pull.progress
        let unfold: Animation? = reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.24)
        let retreat: AnyTransition = reduceMotion ? .opacity : .offset(y: travel).combined(with: .opacity)

        return HStack(spacing: 0) {
            Image(systemName: pull.armed ? "checkmark.circle.fill" : (target == nil ? stop : arrow))
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(target == nil ? palette.detail : palette.tint)
                .scaleEffect(size / 52)
                .frame(width: size, height: size)
            if pull.reachedThreshold {
                VStack(alignment: .leading, spacing: 1) {
                    Text(pull.armed ? cue : boundary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.text)
                    if let target {
                        Text(target.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.detail)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 8)
                .padding(.trailing, 22)
                .transition(.opacity)
            }
        }
        .clipShape(Capsule())
        .paneGlass()
        .animation(unfold, value: pull.reachedThreshold)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(target == nil ? boundary : (pull.armed ? cue : (pull.next ? "Next" : "Previous")))
        .accessibilityValue(target?.title ?? "")
        .accessibilityIdentifier(target == nil ? "Reader.boundary" : "Reader.turn")
        .frame(maxWidth: 340)
        .padding(.horizontal, 20)
        .padding(pull.next ? .bottom : .top, inset)
        .frame(maxHeight: .infinity, alignment: pull.next ? .bottom : .top)
        .offset(y: reduceMotion ? 0 : offset)
        .transition(.asymmetric(insertion: .identity, removal: retreat))
    }
}

private struct ReaderSymbol: View {
    let title: String
    let icon: String
    let width: CGFloat

    init(_ title: String, _ icon: String, width: CGFloat) {
        self.title = title
        self.icon = icon
        self.width = width
    }

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 21, weight: .medium))
            .frame(width: width, height: ReaderDockLayout.height)
            .contentShape(Rectangle())
            .accessibilityLabel(Text(title))
    }
}

struct ReaderDockLayout {
    static let margin: CGFloat = 14
    static let height: CGFloat = 58
    static let clearance = height + 22
    static let padding: CGFloat = 6

    let fullText: Bool
    let overflowFullText: Bool
    let translate: Bool
    let summary: Bool
    let available: CGFloat
    let step: CGFloat
    let expandedWidth: CGFloat
    let toolsWidth: CGFloat

    init(width: CGFloat, hasContents: Bool, hasText: Bool, fullText: Bool, hasSummary: Bool) {
        available = max(0, width - Self.margin * 2)
        let space = max(0, available - Self.padding * 2)
        let fixed = hasContents ? 3 : 2 // Contents, star and progress
        let capacity = max(0, Int(space / 44) - fixed)
        translate = hasText && capacity > 0
        self.fullText = fullText && capacity > (translate ? 1 : 0)
        overflowFullText = fullText && !self.fullText
        let other = (self.fullText ? 1 : 0) + (translate ? 1 : 0)
        summary = (hasText || hasSummary) && capacity > other
        let tools = other + (summary ? 1 : 0)
        let count = CGFloat(fixed + tools)
        // The center spacer only opens as the two ends pull apart.
        step = min(70, space / count)
        toolsWidth = step * CGFloat(tools)
        expandedWidth = min(available, step * count + Self.padding * 2)
    }
}

/// Keep the two end buttons mounted. The inner tools fold toward their
/// respective button without shrinking glyphs or leaving invisible targets.
private struct ReaderExtras: ViewModifier {
    let expanded: Bool
    let width: CGFloat
    let alignment: Alignment

    func body(content: Content) -> some View {
        // Reinsert the tools with their hit regions. Keeping a hidden group
        // at zero width can leave its buttons untappable after expansion.
        ZStack {
            if expanded {
                content.fixedSize().transition(.opacity)
            }
        }
        .frame(width: expanded ? width : 0, alignment: alignment)
        .clipped()
    }
}

private struct ReaderGlass: View {
    let layout: ReaderDockLayout
    let expanded: Bool
    let hasContents: Bool
    let leftWidth: CGFloat

    var body: some View {
        let diameter = ReaderDockLayout.height
        if #available(iOS 26, *) {
            // Overlap the two inner caps in the expanded position. The system
            // joins their glass and separates it as the controls move apart.
            let right = layout.step * 2 + ReaderDockLayout.padding
            GlassEffectContainer(spacing: 26) {
                ZStack {
                    Color.clear.frame(width: expanded ? layout.expandedWidth - (hasContents ? right - diameter / 2 : 0) : leftWidth)
                        .paneGlass()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if hasContents {
                        Color.clear.frame(width: expanded ? right + diameter / 2 : diameter)
                            .paneGlass()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        } else if expanded {
            Color.clear.paneGlass()
        } else {
            HStack(spacing: 0) {
                Color.clear.frame(width: leftWidth).paneGlass()
                Spacer()
                if hasContents { Color.clear.frame(width: diameter).paneGlass() }
            }
        }
    }
}

private struct ReadingProgress: View {
    @Environment(\.readerPalette) private var palette
    let session: ReadingSession
    let expanded: Bool
    let width: CGFloat
    let checked: Bool
    let confirming: Bool
    let toggle: () -> Void
    let hold: () -> Void
    var vertical = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.width * 0.24, y: rect.height * 0.52))
                path.addLine(to: CGPoint(x: rect.width * 0.43, y: rect.height * 0.71))
                path.addLine(to: CGPoint(x: rect.width * 0.77, y: rect.height * 0.32))
            }
        }
    }

    var body: some View {
        let done = !confirming && (checked || session.finished)
        let progress = checked ? 1 : min(1, max(0, session.progress))
        let diameter: CGFloat = vertical ? 23 : (expanded ? 29 : 36)
        let ring = ZStack {
            Circle().stroke(Color(uiColor: palette.muted).opacity(0.36), lineWidth: 4)
            Circle().trim(from: 0, to: progress)
                .stroke(done ? Theme.ok : palette.tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle().fill(Theme.ok)
                .scaleEffect(done || reduceMotion ? 1 : 0.45)
                .opacity(done ? 1 : 0)
            Tick().trim(from: 0, to: done || reduceMotion ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: expanded ? 3 : 3.6, lineCap: .round, lineJoin: .round))
                .opacity(done ? 1 : 0)
        }
        // Animate just the crossing, in either direction. Ordinary
        // changes in the fraction keep tracking the scroll view 1:1.
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.36, bounce: 0.14), value: done)
        .frame(width: diameter, height: diameter)
        let press = LongPressGesture(minimumDuration: 0.45)
        Group {
            if vertical {
                // The pinned rail has no tap action. Give the entire slot to
                // the hold so a button release cannot dismiss its confirmation.
                ring.frame(width: width, height: Theme.paneControlSize)
                    .contentShape(Circle())
                    .onLongPressGesture(minimumDuration: 0.45, perform: hold)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Reading progress")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, hold)
            } else {
                // A release after a hold cannot toggle the dock or confirm the action.
                ring.frame(width: width, height: ReaderDockLayout.height)
                    .contentShape(Rectangle())
                    .gesture(press.exclusively(before: TapGesture()).onEnded { result in
                        switch result {
                        case .first: hold()
                        case .second: toggle()
                        }
                    })
                    .accessibilityLabel(expanded ? "Hide reading controls" : "Show reading controls")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, toggle)
            }
        }
        .accessibilityValue(done ? "Completed" : min(0.99, progress).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAction(named: "Mark as Read", hold)
        .accessibilityHint("Touch and hold to mark as read.")
        .accessibilityIdentifier("Reader.progress")
    }
}
