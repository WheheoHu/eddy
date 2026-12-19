import EddyKit
import SwiftUI
import UIKit

enum ReaderAppearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct MobileReader: View {
    let engine: EddyEngine
    let reading: MobileReading
    var item: ItemView { reading.item }
    var contents: [ItemView] { reading.contents }
    let visible: Bool
    let back: (() -> Void)?
    let navigate: (String) -> Void
    let changed: () -> Void
    @State private var motion = ReaderMotion()
    @AppStorage("reader.appearance") private var appearance = ReaderAppearance.system
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        OpenReader(input: self, motion: motion)
            .environment(\.colorScheme, appearance.scheme ?? systemScheme)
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
    case contents, summary, typography
    var id: String { rawValue }
}

private struct OpenReader: View {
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
    @AppStorage("reader.fontSize") private var fontSize = 17.0
    @AppStorage("reader.lineHeight") private var lineHeight = 1.38
    @AppStorage("reader.serif") private var serif = true
    @AppStorage("reader.wenKai") private var wenKai = true
    @AppStorage("reader.weight") private var weight = ReaderWeight.regular
    @AppStorage("reader.tracking") private var tracking = 0.0
    @AppStorage("reader.paragraphSpacing") private var paragraphSpacing = 0.8
    @AppStorage("reader.cjkLatinSpacing") private var mixedSpacing = true

    private var typography: ReaderTypography {
        ReaderTypography(size: fontSize, lineHeight: lineHeight, serif: serif, wenKai: wenKai,
                         weight: weight, tracking: tracking, paragraphSpacing: paragraphSpacing,
                         mixedSpacing: mixedSpacing)
    }

    @State private var session: ReadingSession
    @State private var arrived = false
    @State private var expanded = true
    @State private var sheet: ReaderSheet?
    @State private var setup: MobileAIPage?
    @State private var summarySettings = false
    @State private var reload = 0

    init(input: MobileReader, motion: ReaderMotion) {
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
        if !voiceOver && expanded != show { withAnimation(animation) { expanded = show } }
    }

    private func toggleControls() {
        withAnimation(animation) { expanded.toggle() }
    }

    private var turn: ReaderMotion.Turn? {
        guard input.visible, motion.turn?.target == input.item.id else { return nil }
        return motion.turn
    }

    private func navigate(_ id: String) {
        guard input.visible, turn == nil || arrived,
              let from = input.contents.firstIndex(where: { $0.id == input.item.id }),
              let to = input.contents.firstIndex(where: { $0.id == id }), from != to else { return }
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

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Theme.page
                pages(size: geo.size)
                if input.visible {
                    if session.hasText && !session.showsPDF {
                        ReadingFeedback(session: session, reading: input.reading, previous: previous, next: next)
                            .opacity(turn == nil || arrived ? 1 : 0)
                            .allowsHitTesting(false)
                    }
                    controls(width: geo.size.width)
                }
            }
        }
        .task(id: turn?.id) {
            // Normally positioning starts the slide. If a fetch is slow,
            // slide to the loading state instead of freezing the old page.
            guard turn != nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { arrive() }
        }
        .task(id: input.visible ? reload : nil) {
            guard !Task.isCancelled else { return }
            // An iPad list selection can supersede a turn while its item loads.
            if let target = motion.turn?.target, target != input.item.id || !input.visible {
                motion.turn = nil
            }
            if input.visible {
                await session.open()
            } else {
                session.close()
            }
        }
        .onDisappear { session.close() }
        .onChange(of: phase) { _, phase in if phase != .active { session.flush() } }
        .onChange(of: input.item.starred) { _, value in session.starred = value }
        .onChange(of: input.item.read) { _, value in session.read = value }
        .onChange(of: store.aiSettingsChange) { _, change in
            if input.visible, !session.loading { session.refreshAI(role: change?.role) }
        }
        .onChange(of: input.item.sourceId.flatMap { store.sourcesByID[$0]?.fullText }) {
            if input.visible { Task { await session.applyRules(onlyFullText: true) } }
        }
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
            Button("OK") { session.message = nil }
        } message: {
            Text(session.message ?? "")
        }
    }

    @ViewBuilder private func canvas(width: CGFloat) -> some View {
        let top = insets.top + Theme.paneControlSize + 10
        let bottom = insets.bottom + 72
        if session.loading {
            ProgressView("Loading…")
        } else if session.showsPDF, let pdf = session.pdf {
            PageReader(document: pdf, target: session.pageTarget, visible: input.visible,
                       top: top, bottom: bottom, onPage: { session.report(page: $0) },
                       onTap: toggleControls, onScroll: setExpanded, onPositioned: positioned)
        } else if let doc = session.document, !doc.blocks.isEmpty {
            let edge = max(20, (width - 680) / 2)
            let clearance: CGFloat = next == nil ? 48 : 0
            let style = MobileTextStyle(typography: typography,
                                        language: session.language, translationRevision: session.translationRevision)
            ArticleTextView(session: session, item: input.item, document: doc, style: style,
                            target: session.textTarget, visible: input.visible,
                            insets: UIEdgeInsets(top: top, left: edge, bottom: bottom + clearance, right: edge),
                            previous: previous, next: next, navigate: navigate,
                            onTap: toggleControls, onScroll: setExpanded, onPositioned: positioned)
        } else {
            ContentUnavailableView {
                Label("Unable to open this item", systemImage: "doc.text")
            } description: {
                Text(session.failure ?? "The text is unavailable.")
            } actions: {
                Button("Retry") { reload += 1 }.paneAction()
                if let url = session.sourceURL { Link("Open in Browser", destination: url) }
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

    private func controls(width: CGFloat) -> some View {
        let space = width - 34
        let showLanguage = space >= 4 * 44 && session.hasText
        let showSummary = space >= 5 * 44 && (session.hasText || session.summary != nil)
        let showTextControl = space >= 6 * 44 && session.hasText
        let count = 1 + [hasContents, showLanguage, showSummary, showTextControl].filter { $0 }.count
        let step = min(64, max(44, (space - 44) / CGFloat(count)))
        return ZStack(alignment: .topTrailing) {
            if expanded {
                HStack {
                    if let back = input.back {
                        Button("Back to list", systemImage: "chevron.backward", action: back)
                            .labelStyle(.iconOnly)
                            .paneButton()
                    }
                    Spacer()
                    if session.translating || session.switching || session.summarizing { ProgressView().padding(.trailing, 8) }
                    Menu {
                        if !showLanguage && session.hasText && !session.switching {
                            if session.canTranslate {
                                Menu("Translate", systemImage: "translate") { languageMenu }
                            } else {
                                Button("Translate", systemImage: "translate") { setup = MobileAIPage(id: .translation) }
                            }
                        }
                        if !showSummary && !session.switching && (session.hasText || session.summary != nil) {
                            Button("Summary", systemImage: "sparkles", action: showSummaryPanel)
                        }
                        if !showTextControl && !session.showsPDF && session.hasText { styleButton }
                        if session.pdf != nil && session.hasText {
                            Button(session.showsPDF ? "Reflow Text" : "Show PDF", systemImage: "doc.richtext") {
                                session.toggleReflow()
                            }
                        }
                        if let url = session.sourceURL {
                            if input.item.kind == .feed && session.document != nil {
                                Button(session.document?.origin == .extracted ? "Show Feed Text" : "Show Full Text", systemImage: "text.page") {
                                    Task { await session.switchVersion() }
                                }
                                .disabled(session.switching)
                            }
                            Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
                            ShareLink(item: url)
                        }
                        Button(session.read ? "Mark as Unread" : "Mark as Read",
                               systemImage: session.read ? "envelope" : "envelope.open") {
                            Task { await session.setRead(!session.read) }
                        }
                        .disabled(session.savingRead)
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
                .padding(.top, insets.top + 2)
                .transition(.opacity)
            }

            HStack(spacing: 0) {
                HStack(spacing: step - 44) {
                    if hasContents {
                        Button { sheet = .contents } label: { PaneSymbol(contentsTitle, "list.bullet") }
                    }
                    Button { Task { await session.toggleStar() } } label: {
                        PaneSymbol(session.starred ? "Unstar" : "Star", session.starred ? "star.fill" : "star")
                            .foregroundStyle(session.starred ? Theme.star : Theme.text1)
                    }
                    .disabled(session.savingStar)
                    if showLanguage {
                        if session.canTranslate {
                            Menu { languageMenu } label: {
                                PaneSymbol("Translate", "translate")
                                    .foregroundStyle(session.language == .original || session.showsPDF ? Theme.text1 : Theme.accent)
                            }
                            .accessibilityValue(session.showsPDF ? ReadingLanguage.original.rawValue : session.language.rawValue)
                            .disabled(session.switching)
                        } else {
                            Button { setup = MobileAIPage(id: .translation) } label: { PaneSymbol("Translate", "translate") }
                        }
                    }
                    if showSummary {
                        Button(action: showSummaryPanel) {
                            PaneSymbol("Summary", "sparkles")
                                .foregroundStyle(session.summary == nil ? Theme.text1 : Theme.accent)
                        }
                        .disabled(session.switching)
                    }
                    if showTextControl && !session.showsPDF {
                        Button { sheet = .typography } label: { PaneSymbol("Typography", "textformat.size") }
                    } else if showTextControl {
                        Button { session.toggleReflow() } label: { PaneSymbol("Reflow text", "text.alignleft") }
                    }
                }
                .fixedSize()
                .padding(.horizontal, (step - 44) / 2)
                .frame(width: expanded ? CGFloat(count) * step : 0, alignment: .trailing)
                .clipped()
                .opacity(expanded ? 1 : 0)
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
                ReadingProgress(session: session, expanded: expanded, toggle: toggleControls)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .contain)
            .padding(3)
            .paneGlass()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.bottom, insets.bottom + 6)
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder private var languageMenu: some View {
        Picker("Reading language", selection: Binding(get: { session.showsPDF ? .original : session.language },
                                                     set: { session.choose($0) })) {
            ForEach(ReadingLanguage.allCases, id: \.self) { language in Text(language.rawValue).tag(language) }
        }
        if session.translating {
            Button("Stop Translation", systemImage: "stop.circle") { session.choose(.original) }
        }
        if session.canGenerateTranslation && !session.translating && session.translation != nil {
            if session.translation?.complete == false {
                Button("Continue Translation", systemImage: "play.circle") {
                    session.choose(session.language == .original ? .bilingual : session.language)
                }
            }
            Button("Translate Again", systemImage: "arrow.clockwise") {
                session.choose(session.language == .original ? .bilingual : session.language, force: true)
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
                TypographyPanel(style: typography) { style in
                    fontSize = style.size
                    lineHeight = style.lineHeight
                    serif = style.serif
                    wenKai = style.wenKai
                    weight = style.weight
                    tracking = style.tracking
                    paragraphSpacing = style.paragraphSpacing
                    mixedSpacing = style.mixedSpacing
                }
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
    let session: ReadingSession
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
                    .foregroundStyle(Theme.text2)
                    .accessibilityIdentifier("Reader.boundary")
                    .padding(.bottom, insets.bottom + 82)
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
        let inset = pull.next ? insets.bottom + 72 : insets.top + 62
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
                .foregroundStyle(target == nil ? Theme.text2 : Theme.accent)
                .scaleEffect(size / 52)
                .frame(width: size, height: size)
            if pull.reachedThreshold {
                VStack(alignment: .leading, spacing: 1) {
                    Text(pull.armed ? cue : boundary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text1)
                    if let target {
                        Text(target.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.text2)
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

private struct ReadingProgress: View {
    let session: ReadingSession
    let expanded: Bool
    let toggle: () -> Void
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
        let done = session.finished
        let progress = min(1, max(0, session.progress))
        Button(action: toggle) {
            ZStack {
                Circle().stroke(Theme.text3.opacity(0.36), lineWidth: 4)
                Circle().trim(from: 0, to: progress)
                    .stroke(done ? Theme.ok : Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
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
            .frame(width: expanded ? 27 : 36, height: expanded ? 27 : 36)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .accessibilityLabel(expanded ? "Hide reading controls" : "Show reading controls")
            .accessibilityValue(done ? "Completed" : min(0.99, progress).formatted(.percent.precision(.fractionLength(0))))
        }
        .accessibilityIdentifier("Reader.progress")
    }
}
