import EddyKit
import UniformTypeIdentifiers
import SwiftUI
import UIKit

/// Layered panes
/// Brings macOS Eddy's spatial model ("columns slide over what lies to their right,
/// covered layers subtly scale down and dim") to iPhone and iPad with zero bottom tab bar.
///
/// - Phone / Narrow Split (< 700pt): 1 active layer at a time (Sidebar -> List -> Reader),
///   horizontal drags reveal the adjacent pane without unloading its scroll view.
/// - iPad Portrait (700...1019pt): Full-width Reader with List/Sidebar sliding in over it.
/// - iPad Landscape (>= 1020pt): Side-by-side 2-column (List + Reader) or 3-column
///   (Sidebar + List + Reader) with smooth rotation & resize preservation.
struct MobilePanes: View {
    private enum ListFilter: String, CaseIterable {
        case starred = "Starred"
        case unread = "Unread"
        case reading = "Reading"
        case all = "All"

        var symbol: String {
            switch self {
            case .starred: "star"
            case .unread: "circle.inset.filled"
            case .reading: "circle.lefthalf.filled"
            case .all: "line.3.horizontal"
            }
        }
    }

    private struct SubscriptionRules: Identifiable {
        let source: SourceView
        var id: String { source.id }
    }

    @Environment(MobileModel.self) private var store
    @Environment(MobileLibrary.self) private var library
    @AppStorage("app.appearance") private var appAppearance = MobileAppearance.system
    @AppStorage("reader.appearance") private var readerAppearance = ReaderAppearance.auto
    @Environment(\.colorScheme) private var inheritedScheme
    @State private var systemScheme: ColorScheme?
    @State private var settledReaderStatus = false
    @State private var browserActive = false
    private var resolvedAppScheme: ColorScheme { appAppearance.scheme ?? systemScheme ?? inheritedScheme }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("threePane.collapsedFolders") private var folderFolds = MobileFolderFolds()

    @State private var browsing = PaneBrowsing()
    @State private var galleryBrowser = GalleryBrowser()
    @State private var galleryHeight: CGFloat = 154
    private var surfaceMode: PaneMode { browsing.mode }
    private var scope: PaneScope { browsing.scope }
    private var canRead: Bool { selectedItemID != nil }
    @State private var filter: ListFilter = .all
    @State private var readHere = Set<String>()
    @State private var markAllRequest: MobileMarkAllRequest?
    @State private var markingAll = false
    @State private var searching = false
    @State private var searchState = MobileSearchState()
    @State private var reading: MobileReading?
    @State private var lastItemID: String?
    private var selectedItemID: String? { reading?.item.id }

    // Layer state for compact / portrait
    @State private var place: PaneTrack.Place = .list
    @State private var readerBar: ReaderBarRegion?
    @State private var knownDuo = false
    @State private var focus = false
    @State private var sources = false
    @AppStorage("reader.duoListWidth") private var listWidth: Double = 0
    @AppStorage("reader.duoSidebarWidth") private var duoSidebarWidth: Double = 336
    @AppStorage("reader.duoPadListFraction") private var padFraction: Double = 0.5
    @State private var padActive = false
    @State private var padDrag = PaneDrag()
    @State private var padSidebar = false
    @State private var padShowsContents = true
    @State private var chapters = false
    @State private var sidebarOpenWide: Bool = true
    @State private var drag = PaneDrag()

    @State private var action: MobileAction?
    @State private var translationRules: SubscriptionRules?
    @State private var showImport = false
    @State private var importing = false
    @State private var opening: Task<Void, Never>?

    init(initialReading: MobileReading? = nil) {
        _reading = State(initialValue: initialReading)
        _place = State(initialValue: initialReading == nil ? .list : .reader)
    }

    @State private var browser: BrowserLink?

    static func readerVisible(split: Bool, docked: Bool, place: PaneTrack.Place, sources: Bool, mode: PaneMode) -> Bool {
        if split { return !sources && mode != .gallery }
        return docked || place == .reader
    }

    var body: some View {
        @Bindable var galleryBrowser = galleryBrowser
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let columns = ReaderColumns(geo, edge: readerBar?.edge, preferred: listWidth, knownDuo: knownDuo)
            let folded = columns.horizontalFold != nil
            let tier = columns.split ? WidthTier.duo : (folded ? .compact : paneTier(for: width))
            let visible = folded || Self.readerVisible(split: columns.split, docked: tier == .wide && surfaceMode == .feeds,
                                                       place: place, sources: sources, mode: surfaceMode)
            let readerOwnsStatusBar = canRead && visible
                && (columns.split || tier == .compact || (tier == .medium && surfaceMode == .feeds))
            let readerUsesComfort = readerOwnsStatusBar && !browserActive

            ZStack(alignment: .leading) {
                PaneBackdrop(drag: drag, place: place)

                panes(tier: tier, columns: columns, visible: visible)
            }
            .frame(width: width)
            .environment(\.readerBar, readerBar)
            .environment(\.readerFocus, columns.split && surfaceMode != .gallery ? focusBinding : nil)
            .environment(\.readerBarPinned, readerBar != nil)
            .environment(\.readerInlineBrowser, columns.duo)
            .environment(\.duoSplit, columns.split)
            .environment(\.duoStatusWidth, columns.statusWidth(geo, bar: readerBar))
            // During an unfold the window can widen before the system reports
            // the new bar edge. Remember the device, never the old bar frame.
            .onChange(of: columns.duo, initial: true) { _, duo in
                if duo { knownDuo = true }
            }
            .clipped()
            // Move the whole pane, including the areas behind the status and home bars.
            .ignoresSafeArea(.container, edges: .vertical)
            .environment(\.paneInsets, geo.safeAreaInsets)
            // The full-screen reader can change the status bar contrast.
            // Keep the mounted columns in the app's scheme throughout a drag.
            .environment(\.colorScheme, resolvedAppScheme)
            .background(SceneAppearance(scheme: $systemScheme).allowsHitTesting(false))
            .onPreferenceChange(ReaderBrowserActive.self) { browserActive = $0 }
            .task(id: readerUsesComfort) {
                if !reduceMotion { try? await Task.sleep(for: .milliseconds(320)) }
                if !Task.isCancelled { settledReaderStatus = readerUsesComfort }
            }
            .preferredColorScheme(settledReaderStatus ? readerAppearance.scheme ?? appAppearance.scheme : appAppearance.scheme)
            // The rail and content must agree even when unfolding from the outer list.
            .backgroundPreferenceValue(ReaderBarContent.self) { controls in
                if readerOwnsStatusBar && browserActive {
                    Theme.page.environment(\.colorScheme, resolvedAppScheme).ignoresSafeArea(.container)
                } else if controls != nil {
                    (readerUsesComfort ? Color(uiColor: readerAppearance.palette(for: resolvedAppScheme).page) : Theme.list)
                        .environment(\.colorScheme, (readerUsesComfort ? readerAppearance.scheme : nil) ?? resolvedAppScheme)
                        .ignoresSafeArea(.container)
                }
            }
            .modifier(DuoPostureTransition(folded: folded))
            .onChange(of: folded, initial: true) { _, folded in
                padActive = folded
                setPadSidebar(folded && !canRead, animated: false)
            }
            .onChange(of: tier, initial: true) { _, tier in
                drag.distance = 0
                if tier == .duo {
                    if place == .sidebar { setDuoPlace(.sidebar, animated: false) }
                    return
                }
                sources = false
                if tier != .compact, place == .sidebar {
                    sidebarOpenWide = true
                    place = .list
                }
            }
        }
        .background {
            BarEdgeObserver(region: $readerBar).ignoresSafeArea(.container)
        }
        .overlayPreferenceValue(ReaderBarContent.self) { controls in
            if let controls, let readerBar {
                GeometryReader { _ in
                    controls
                        .frame(width: readerBar.frame.width, height: readerBar.frame.height)
                        .position(x: readerBar.frame.midX, y: readerBar.frame.midY)
                }
                .ignoresSafeArea(.container)
            }
        }
        .dismissReadConfirmationOnOutsideTap()
        .modifier(MobilePairingPresentation(enabled: action == nil && browser == nil && translationRules == nil
                                            && galleryBrowser.opened == nil && !showImport && store.message == nil))
        .onChange(of: filter) { readHere.removeAll(); cancelMarkAll() }
        .onChange(of: scope) { readHere.removeAll(); cancelMarkAll() }
        .onChange(of: surfaceMode) { cancelMarkAll(); focus = false; chapters = false; drag.distance = 0 }
        .onChange(of: place) { cancelMarkAll() }
        .onChange(of: phase) { cancelMarkAll() }
        .onChange(of: action) { cancelMarkAll() }
        .onChange(of: browsing.feeds) { readHere.removeAll() }
        .onChange(of: store.erased) { if store.erased { releaseLibrary() } }
        .onDisappear {
            if store.erased { releaseLibrary() }
        }
        .onChange(of: store.revision) {
            browsing.validateGallery(feeds: store.feeds, folders: store.galleryFolders)
        }
        .task(id: store.revision) {
            guard !store.erased, let id = selectedItemID else { return }
            let current = await Task.detached(priority: .userInitiated) { [engine = store.engine] in
                try? engine?.item(id: id)
            }.value
            if !store.erased, !Task.isCancelled, let current, id == selectedItemID, current != reading?.item {
                reading?.item = current
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = BrowserLink(url) else { return .discarded }
            browser = link
            return .handled
        })
        .sheet(item: $browser) { link in
            if let engine = store.engine {
                InAppBrowser(url: link.url, engine: engine)
                    .environment(\.colorScheme, resolvedAppScheme)
                    .preferredColorScheme(resolvedAppScheme)
            }
        }
        .fullScreenCover(item: $galleryBrowser.opened) { session in
            GalleryViewer(listing: session.listing, position: session.position)
        }
        .sheet(item: $action) { selected in
            if !store.erased {
                MobileActionSheet(action: selected, saved: openSaved, subscribed: { id in
                    Task {
                        await store.reload()
                        if surfaceMode == .gallery && !store.feeds.contains(where: { $0.id == id && store.included($0) }) {
                            store.message = "Subscribed. Use Manage Sources in the sidebar to show this feed in Gallery."
                            return
                        } else if surfaceMode == .library {
                            let folder = store.feeds.first { $0.id == id }?.category
                            choose(folder.map(PaneScope.folder) ?? .subscriptions)
                        } else {
                            choose(.feed(id))
                        }
                        place = .list
                    }
                })
                .presentationDetents(selected == .settings ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(appAppearance.scheme ?? systemScheme)
            }
        }
        .sheet(item: $translationRules) { target in
            NavigationStack {
                MobileRulesPage(kind: .translation, source: target.source)
                    .navigationTitle("Translation Rules")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDragIndicator(.visible)
            .preferredColorScheme(appAppearance.scheme ?? systemScheme)
        }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.epub, .pdf]) { result in
            switch result {
            case let .success(url): importDocument(url)
            case .failure: store.message = "Couldn’t open the selected document."
            }
        }
        .overlay {
            if importing {
                ZStack {
                    Theme.scrim.ignoresSafeArea()
                    ProgressView("Importing…").padding(24).background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    private func releaseLibrary() {
        action = nil
        browser = nil
        translationRules = nil
        showImport = false
        reading = nil
        opening?.cancel()
        opening = nil
        galleryBrowser.releaseLibrary()
    }

    private enum WidthTier { case compact, medium, wide, duo }

    // Leave 44 points per mode between the two 50-point glass buttons.
    private static let sidebarWidth: CGFloat = 276

    private func paneTier(for width: CGFloat) -> WidthTier {
        if width >= 1020 { return .wide }
        if width >= 700 { return .medium }
        return .compact
    }

    // The reader must occupy the same structural slot at every width. Moving it
    // between layout branches closes the session and cancels live translation.
    private func panes(tier: WidthTier, columns: ReaderColumns, visible: Bool) -> some View {
        let dockSidebar = !columns.split && (tier == .wide || (tier == .medium && surfaceMode != .feeds))
        let dockList = tier == .wide && surfaceMode == .feeds
        let duo = columns.split
        let sidebar = columns.clampedSidebarWidth(duoSidebarWidth) + (columns.locked ? columns.gap : 0)
        let track = PaneTrack(drag: drag, place: sources ? .sidebar : (focus && canRead ? .reader : .list),
                              width: columns.listWidth + columns.gap, sidebar: sidebar,
                              canRead: canRead)
        return HStack(spacing: 0) {
            if dockSidebar && sidebarOpenWide {
                sidebarColumn()
                    .overlay(alignment: .bottom) { sidebarDock }
                    .frame(width: Self.sidebarWidth)
                    .transition(.move(edge: .leading))
                Hairline(vertical: true)
            }
            if dockList {
                dockedCollection().frame(width: 330)
                Hairline(vertical: true)
            }
            GeometryReader { column in
                let pad = DuoPadLayout(fold: columns.horizontalFold, size: column.size, fraction: padFraction)
                layeredPanes(width: max(1, column.size.width), tier: tier, dockList: dockList || duo,
                             duo: duo, pad: pad, visible: visible)
                    .environment(\.readerTrackpad, pad != nil)
            }
            .modifier(DuoReaderDepth(track: duo ? track : nil))
            .accessibilityHidden(duo && sources)
            .allowsHitTesting(!duo || !sources)
            .gesture(duoSwipe(track, enabled: duo && track.place == .reader))
            .padding(.leading, duo && track.place != .reader ? track.width : 0)
        }
        .overlay(alignment: .leading) {
            if duo { duoColumns(columns, track: track) }
        }
        .overlay {
            if duo && !columns.locked && (sources || surfaceMode != .gallery) {
                DuoDivider(columns: columns, track: track) { width in
                    if sources {
                        duoSidebarWidth = width
                    } else if width < columns.range.lowerBound && canRead {
                        setDuoPlace(.reader, animated: false)
                    } else {
                        listWidth = max(columns.range.lowerBound, width)
                    }
                }
                .id(sources)
            }
        }
        .transformPreference(ReaderBarContent.self) { controls in
            if duo, let readerBar {
                controls = navigationRail(readerBar, reader: controls, track: track, split: true)
            }
        }
    }

    private var focusBinding: Binding<Bool> {
        Binding(get: { focus }, set: { setDuoPlace($0 ? .reader : .list) })
    }

    private func setDuoPlace(_ destination: PaneTrack.Place, animated: Bool = true) {
        cancelMarkAll()
        withAnimation(reduceMotion || !animated ? nil : .snappy(duration: 0.26)) {
            drag.distance = 0
            focus = destination == .reader && canRead
            sources = destination == .sidebar
            // The cover display inherits the foremost content pane. Keep the
            // article mounted behind the list when both navigation panes fill the screen.
            place = destination == .sidebar || !canRead ? .list : .reader
        }
    }

    private func duoSwipe(_ track: PaneTrack, enabled: Bool = true) -> PaneSwipe {
        PaneSwipe(enabled: enabled) { distance in
            if markAllRequest != nil { cancelMarkAll() }
            drag.distance = distance
        } finish: { distance, commit in
            let destination = commit ? track.duoDestination(for: distance) : track.place
            if destination != track.place { Haptics.light() }
            setDuoPlace(destination)
        }
    }

    private func duoColumns(_ columns: ReaderColumns, track: PaneTrack) -> some View {
        let hidden = track.place == .reader
        let gallery = surfaceMode == .gallery
        let onRail = readerBar != nil && (sources || gallery)
        return HStack(spacing: 0) {
            sidebarColumn(visible: sources) { setDuoPlace(.list) }
                .overlay(alignment: .bottom) { sidebarDock }
                .frame(width: track.sidebar - (columns.locked ? columns.gap : 0))
                .overlay(alignment: .trailing) { Hairline(vertical: true) }
                .padding(.trailing, columns.locked ? columns.gap : 0)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(!sources)
                .allowsHitTesting(sources)
            VStack(spacing: 0) {
                if surfaceMode == .library, let reading, reading.isBook {
                    Button(chapters ? "Bookshelf" : "Chapters", systemImage: chapters ? "books.vertical" : "list.bullet") {
                        chapters.toggle()
                    }.paneAction().padding(.top, 18)
                    if chapters {
                        readingList(reading)
                    } else { dockedCollection(duo: true, visible: !hidden, onRail: onRail) }
                } else { dockedCollection(duo: true, visible: !hidden, onRail: onRail) }
            }
            .modifier(DuoListSize(columns: columns, track: track, gallery: gallery))
            .accessibilityElement(children: .contain)
            .accessibilityHidden(hidden)
        }
        .background(Theme.list)
        .gesture(duoSwipe(track, enabled: !hidden))
        .allowsHitTesting(!hidden)
        .modifier(DuoLayer(track: track))
        .frame(width: columns.width, alignment: .leading)
    }

    // Volumes opened from the shelf carry their own chapter or issue order.
    private func readingList(_ reading: MobileReading) -> some View {
        ScrollViewReader { proxy in
            List(reading.contents, id: \.id) { chapter in
                Button { navigate(chapter.id) } label: {
                    HStack {
                        Text(chapter.title)
                        if chapter.id == selectedItemID { Image(systemName: "checkmark") }
                    }
                }
            }
            .listStyle(.plain)
            .onChange(of: reading.item.id, initial: true) { old, selected in
                proxy.scrollTo(selected, anchor: old == selected ? .center : nil)
            }
        }
    }

    private func layeredPanes(width: CGFloat, tier: WidthTier, dockList: Bool, duo: Bool,
                              pad: DuoPadLayout?, visible: Bool) -> some View {
        let compact = tier == .compact
        let drawer = !duo && tier == .medium && surfaceMode == .feeds
        let track = PaneTrack(drag: drag, place: place,
                              width: drawer ? min(width - 96, Self.sidebarWidth + 336) : width,
                              sidebar: compact ? min(width * 0.82, 300) : 0, canRead: canRead)
        let padTrack = PaneTrack(drag: padDrag, place: padSidebar ? .sidebar : .list,
                                 width: width, sidebar: pad?.sidebar ?? 0, canRead: false)
        let back: () -> Void = { withAnimation(.snappy(duration: 0.26)) { place = .list } }
        return ZStack(alignment: .leading) {
            readerPane(visible: visible, track: dockList || pad != nil ? nil : track,
                       onBack: dockList || pad != nil || (duo && focus) ? nil : back)
                .frame(height: pad?.top)
                .clipped()
                .frame(maxHeight: .infinity, alignment: .top)
                .accessibilityHidden(!visible)
                .modifier(ReaderDepth(track: pad == nil && (compact || drawer) ? track : nil, compact: compact))
                .overlay {
                    if drawer && !visible && canRead {
                        Color.clear.contentShape(Rectangle()).onTapGesture {
                            withAnimation(.snappy(duration: 0.24)) { place = .reader }
                        }
                    }
                }

            if let pad {
                padColumns(pad, track: padTrack)
            } else if compact {
                compactColumns(track: track)
                    .environment(\.paneControlsOnRail, readerBar != nil)
            } else if drawer {
                feedDrawer(track: track)
            } else if !dockList && !(duo && focus && surfaceMode != .gallery) {
                dockedCollection(track: track, duo: duo)
                    .frame(width: width)
                    .modifier(PaneOffset(track: track))
                    .accessibilityHidden(visible)
            }
        }
        .frame(width: width)
        .clipped()
        .contentShape(Rectangle())
        .gesture(paneSwipe(drawer: !compact, enabled: !dockList && !duo && pad == nil))
        .overlay(alignment: .bottom) {
            // Keep the dock outside the gesture and in screen coordinates.
            if compact && readerBar == nil && pad == nil {
                SharedDock(track: track) { listDock(side: $0) }
                    .modifier(SlidingControls(track: track, surface: .list))
                    .allowsHitTesting(!visible)
                    .accessibilityHidden(visible)
            }
        }
        .transformPreference(ReaderBarContent.self) { controls in
            if compact, pad == nil, let readerBar {
                controls = navigationRail(readerBar, reader: controls, track: track, split: false)
            }
        }
        .overlayPreferenceValue(ReaderBarContent.self) { controls in
            if let pad {
                padControls(pad, track: padTrack, controls: controls)
            }
        }
        .transformPreference(ReaderBarContent.self) { if pad != nil { $0 = nil } }
    }

    private func dockedCollection(track: PaneTrack? = nil, duo: Bool = false, visible: Bool = true,
                                  onRail: Bool = false) -> some View {
        collectionColumn(visible: visible) {
            if duo { setDuoPlace(sources ? .list : .sidebar) }
            else { withAnimation(.snappy(duration: 0.24)) { sidebarOpenWide.toggle() } }
        }
        .environment(\.paneControlsOnRail, onRail)
        .overlay(alignment: .bottom) {
            if !onRail {
                listDock().modifier(SlidingControls(track: track, surface: .list, drawer: true))
            }
        }
    }

    private func feedDrawer(track: PaneTrack) -> some View {
        let overlayOpen = place != .reader
        return HStack(spacing: 0) {
            sidebarColumn(visible: overlayOpen)
                .overlay(alignment: .bottom) {
                    sidebarDock.modifier(SlidingControls(track: track, surface: .list, drawer: true))
                }
                .frame(width: Self.sidebarWidth)
            Hairline(vertical: true)
            collectionColumn(visible: overlayOpen)
                .overlay(alignment: .bottom) {
                    listDock().modifier(SlidingControls(track: track, surface: .list, drawer: true))
                }
        }
        .frame(width: track.width)
        .accessibilityHidden(!overlayOpen)
        .background(Theme.list)
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .modifier(PaneOffset(track: track))
    }

    private func setPadSidebar(_ show: Bool, animated: Bool = true) {
        withAnimation(reduceMotion || !animated ? nil : .snappy(duration: 0.28)) {
            padDrag.distance = 0
            padSidebar = show
        }
    }

    private func togglePadSidebar() {
        Haptics.light()
        setPadSidebar(!padSidebar)
    }

    private func padSwipe(enabled: Bool) -> PaneSwipe {
        PaneSwipe(enabled: enabled) { distance in
            padDrag.distance = distance
        } finish: { distance, commit in
            if commit && (distance > 0) != padSidebar {
                togglePadSidebar()
            } else {
                setPadSidebar(padSidebar)
            }
        }
    }

    @ViewBuilder private func padColumns(_ pad: DuoPadLayout, track: PaneTrack) -> some View {
        sidebarColumn(visible: padSidebar)
            .overlay(alignment: .bottom) { sidebarDock }
            .overlay(alignment: .trailing) { Hairline(vertical: true) }
            .contentShape(Rectangle())
            .gesture(padSwipe(enabled: padSidebar))
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!padSidebar)
            .allowsHitTesting(padSidebar)
            .modifier(DuoPadLayer(pane: .sidebar, pad: pad, track: track))

        ZStack {
            if padShowsContents, !searching, let reading,
               reading.isBook || (reading.volumeID != nil && reading.item.kind == .feed) {
                readingList(reading)
                    .modifier(PaneColumnBars(title: reading.isBook ? "Chapters" : "Articles", visible: true,
                                             isList: true, onSidebar: togglePadSidebar, toggleSearch: toggleSearch))
            } else {
                ScrollViewReader { proxy in
                    collectionColumn(onSidebar: togglePadSidebar)
                        .onChange(of: selectedItemID) { _, selected in
                            if let selected { proxy.scrollTo(selected) }
                        }
                }
            }
        }
        .background(Theme.list)
        .contentShape(Rectangle())
        .gesture(padSwipe(enabled: true))
        .modifier(DuoPadLayer(pane: .middle, pad: pad, track: track))
    }

    private func padControls(_ pad: DuoPadLayout, track: PaneTrack, controls: AnyView?) -> some View {
        ZStack {
            Group {
                if let controls {
                    controls
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "hand.draw").font(.title)
                        Text("Select an Article").font(.subheadline)
                    }
                    .foregroundStyle(Theme.text3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.track, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                    .padding(12)
                    .background(Theme.page)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityHidden(padSidebar)
            .allowsHitTesting(!padSidebar)
            .modifier(DuoPadLayer(pane: .trackpad, pad: pad, track: track))

            if !padSidebar {
                DuoResizeGrip(leadingWidth: pad.list, gap: 0, label: "Article list width",
                              identifier: "Duo.padDivider", resize: { .bounded(pad.resized($0)) }) { value in
                    padFraction = value / pad.width
                }
                .modifier(DuoPadLayer(pane: .divider, pad: pad, track: track))
            }
        }
        .clipped()
    }

    @ViewBuilder private func compactColumns(track: PaneTrack) -> some View {
        // Layer 1 (middle): List or Library Shelf
        collectionColumn(visible: place == .list) {
            guard place == .list else { return }
            withAnimation(.snappy(duration: 0.26)) { place = .sidebar }
        }
        .frame(width: track.width)
        .modifier(ListDepth(track: track))
        .overlay {
            if place == .sidebar {
                Color.clear.contentShape(Rectangle()).onTapGesture {
                    withAnimation(.snappy(duration: 0.24)) { place = .list }
                }
            }
        }
        .modifier(PaneOffset(track: track))
        .frame(maxHeight: .infinity, alignment: .bottom)
        .accessibilityHidden(place != .list)
        .allowsHitTesting(place != .reader)

        // Layer 2 (top-left): Sidebar slides in beside the sinking list
        sidebarColumn(visible: place == .sidebar) {
            withAnimation(.snappy(duration: 0.24)) { place = .list }
        }
        .frame(width: track.sidebar)
        .accessibilityHidden(place != .sidebar)
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .modifier(PaneOffset(track: track, sidebar: true))
    }

    private func paneSwipe(drawer: Bool, enabled: Bool) -> PaneSwipe {
        PaneSwipe(enabled: enabled) { distance in
            if markAllRequest != nil { cancelMarkAll() }
            drag.distance = distance
        } finish: { distance, commit in
            var destination = place
            if commit {
                if distance > 0 {
                    if place == .reader { destination = .list }
                    else if !drawer { destination = .sidebar }
                } else if place == .sidebar && !drawer {
                    destination = .list
                } else if canRead {
                    destination = .reader
                }
            }
            if destination != place { Haptics.light() }
            withAnimation(.snappy(duration: 0.26)) {
                drag.distance = 0
                place = destination
            }
        }
    }

    // Keep the reader mounted once opened. Preloading it behind the initial list
    // would mark an article read before the user ever selected it.
    @ViewBuilder
    private func readerPane(visible: Bool = true, track: PaneTrack? = nil, onBack: (() -> Void)? = nil) -> some View {
        if canRead, let reading, let engine = store.engine {
            MobileReader(engine: engine, reading: reading,
                         visible: visible, track: track, back: onBack, navigate: navigate, changed: store.readerChanged)
        } else {
            Theme.page.overlay {
                if visible { ContentUnavailableView("Select an Article", systemImage: "doc.plaintext") }
            }
        }
    }

    // MARK: - Columns

    private func sidebarColumn(visible: Bool = true, onPick: @escaping () -> Void = {}) -> some View {
        let volumes = store.volumes
        let feeds = store.feeds
        let gallery = surfaceMode == .gallery
        let collections: [PaneScope] = [.books, .pdfs, .web, .media]
        let folders = store.folders.filter { !gallery || store.galleryFolders.contains($0) }
        let collapsed = folderFolds.collapsed

        func row(_ target: PaneScope, indent: CGFloat = 0) -> some View {
            let sourceID: String? = if case let .feed(id) = target { id } else { nil }
            let count: Int? = switch target {
            case _ where gallery: nil
            case .all where surfaceMode == .library: volumes.count
            default: store.counts[target]
            }
            return sidebarRow(title: target.title(in: surfaceMode, sources: store.sourcesByID),
                              symbol: target.symbol(in: surfaceMode), sourceID: sourceID,
                              count: count, chosen: !searching && scope == target, indent: indent) {
                choose(target)
                onPick()
            }
        }

        func feedRow(_ feed: SourceView, indent: CGFloat = 0) -> some View {
            row(.feed(feed.id), indent: indent)
                .contextMenu {
                    MobileSubscriptionMenu(feed: feed, translationRules: showTranslationRules)
                    galleryActions(.feed(feed.id))
                }
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 2) {
                    if !gallery {
                        sidebarRow(title: "Search & Tags", symbol: "magnifyingglass", count: nil,
                                   chosen: searching, indent: 0) {
                            cancelMarkAll()
                            searching = true
                            onPick()
                        }
                    }
                    row(.all)
                    if gallery {
                        row(.media)
                    } else {
                        if surfaceMode == .feeds {
                            row(.unread)
                            row(.starred)
                        }
                        row(.reading)
                        row(.saved)
                    }
                }
                if !gallery && store.counts[.saved, default: 0] > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        sideHeading("Collection")
                        ForEach(collections, id: \.self) { kind in
                            if store.counts[kind] != nil { row(kind) }
                        }
                    }
                }
                if !folders.isEmpty || surfaceMode == .library || (!gallery && !feeds.isEmpty) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        sideHeading(gallery ? "Folders" : "Subscriptions")
                        if surfaceMode == .library { row(.subscriptions) }
                        if surfaceMode == .feeds {
                            ForEach(store.groupedFeeds[nil] ?? [], id: \.id) { feed in
                                feedRow(feed)
                            }
                        }
                        ForEach(folders, id: \.self) { folder in
                            let expanded = !collapsed.contains(folder)
                            VStack(spacing: 2) {
                                HStack(spacing: 0) {
                                    row(.folder(folder))
                                        .contextMenu { galleryActions(.folder(folder)) }
                                    if surfaceMode == .feeds {
                                        Button {
                                            folderFolds.toggle(folder)
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundStyle(Theme.text2)
                                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(expanded ? Text("Collapse \(folder)") : Text("Expand \(folder)"))
                                    }
                                }
                                if surfaceMode == .feeds && expanded {
                                    LazyVStack(spacing: 2) {
                                        ForEach(store.groupedFeeds[folder] ?? [], id: \.id) { feed in
                                            feedRow(feed, indent: 14)
                                        }
                                    }
                                    .transition(.offset(y: -10).combined(with: .opacity))
                                }
                            }
                            .clipped()
                        }
                    }
                }
                if gallery {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        sideHeading("Subscriptions")
                        ForEach(feeds.filter(store.included), id: \.id) { feed in
                            feedRow(feed)
                        }
                        Menu {
                            ForEach(store.groupedFeeds[nil] ?? [], id: \.id) { feed in
                                galleryActions(.feed(feed.id), named: feed.title)
                            }
                            ForEach(store.folders, id: \.self) { folder in
                                Section(folder) {
                                    galleryActions(.folder(folder), named: folder)
                                    ForEach(store.groupedFeeds[folder] ?? [], id: \.id) { feed in
                                        galleryActions(.feed(feed.id), named: feed.title)
                                    }
                                }
                            }
                        } label: {
                            Label("Manage Sources", systemImage: "slider.horizontal.3")
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        .padding(.horizontal, 10)
                    }
                } else {
                    sidebarRow(title: "Video2Book Jobs", symbol: "film.stack", count: nil, chosen: false) {
                        action = .jobs
                    }
                }
                profileSwitcher
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
            }
            .padding(10)
            // Animate the resolved preference so the arrow, sources and rows
            // below the folder share one transition even after a defaults update.
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: collapsed)
        }
        .id(surfaceMode)
        .modifier(PaneColumnBars(title: surfaceMode.rawValue, visible: visible))
        .background(Theme.side)
    }

    private var profileSwitcher: some View {
        Menu {
            ForEach(library.profiles) { profile in
                Button {
                    Task {
                        do { try await library.switchProfile(to: profile.id) }
                        catch { store.message = "Couldn’t switch libraries." }
                    }
                } label: {
                    if profile.id == library.activeProfile.id {
                        Label(profile.displayName, systemImage: "checkmark")
                    } else { Text(profile.displayName) }
                }
            }
            Divider()
            if !library.profileStore.isSingleDirectoryOverride {
                Button("Add Server / Library…", systemImage: "plus") {
                    Task {
                        do { try await library.addProfileAndSwitch() }
                        catch { store.message = "Couldn’t add a library." }
                    }
                }
            }
            Button("Settings…", systemImage: "gearshape") { action = .settings }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: store.refreshing ? "arrow.triangle.2.circlepath" : "person.crop.circle")
                VStack(alignment: .leading, spacing: 3) {
                    Text(library.activeProfile.displayName).font(.subheadline.weight(.semibold))
                    Text(connectionTitle).font(.caption).foregroundStyle(Theme.text2)
                }.lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.footnote)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Switch Library")
        .accessibilityValue(library.activeProfile.displayName + ", " + connectionTitle)
    }

    private var connectionTitle: String {
        if store.refreshing { return "Refreshing…" }
        guard let status = store.status else { return "Settings" }
        switch status.mode {
        case .unconfigured: return "Connect an Account"
        case .standalone: return "FreshRSS"
        case .server:
            let state = MobileServerState(status)
            return state.title
        }
    }

    private func sideHeading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .heavy))
            .foregroundStyle(Theme.text3)
            .padding(.horizontal, 10)
    }

    @ViewBuilder private func galleryActions(_ target: PaneScope, named name: String? = nil) -> some View {
        if case let .feed(id) = target,
           let feed = store.sourcesByID[id],
           let folder = feed.category, store.galleryFolders.contains(folder) {
            Label(name ?? "Shown with \(folder)", systemImage: "folder.fill").disabled(true)
            if name == nil {
                Button("Remove Folder from Gallery", systemImage: "folder.badge.minus") {
                    store.toggleGallery(.folder(folder))
                }
            }
        } else {
            let included = switch target {
            case let .feed(id): store.sourcesByID[id]?.gallery == true
            case let .folder(folder): store.galleryFolders.contains(folder)
            default: false
            }
            let title = name ?? (included ? "Remove from Gallery" : "Show in Gallery")
            Button(title, systemImage: included ? "checkmark.circle.fill" : "plus.circle") {
                store.toggleGallery(target)
            }
        }
    }

    private func sidebarRow(title: String, symbol: String, sourceID: String? = nil, count: Int?,
                            chosen: Bool, indent: CGFloat = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                MobileFeedIcon(sourceID: sourceID, size: 18, fallback: symbol)
                    .font(.system(size: 15, weight: chosen ? .bold : .medium))
                    .foregroundStyle(chosen ? Theme.accent : Theme.text2)
                Text(title)
                    .font(.system(size: 15, weight: chosen ? .bold : .semibold))
                    .foregroundStyle(Theme.text1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.text3)
                }
            }
            .padding(.leading, 10 + indent)
            .padding(.trailing, 10)
            .frame(minHeight: 44)
            .background(chosen ? Theme.track : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(count.map { String($0) } ?? ""))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func showTranslationRules(_ feed: SourceView) {
        cancelMarkAll()
        translationRules = SubscriptionRules(source: feed)
    }

    private func collectionColumn(visible: Bool = true, onSidebar: (() -> Void)? = nil) -> some View {
        Group {
            if searching {
                MobileSearch(selectedID: selectedItemID, open: read, state: searchState)
            } else if surfaceMode == .gallery, let engine = store.engine {
                let session = galleryBrowser.session(engine: engine, scope: scope.galleryScope,
                                                     unreadOnly: browsing.galleryUnread, changed: store.changed)
                MobileGallery(browser: galleryBrowser, session: session, rowHeight: galleryHeight, revision: store.revision)
                    .id(session.id)
            } else if surfaceMode == .library || scope.isCollection || scope == .reading {
                MobileShelf(volumes: store.shelf(browsing, keep: readHere),
                            covers: surfaceMode == .library && browsing.layout == .covers,
                            selectedID: reading?.volumeID ?? reading?.item.sourceId, open: openVolume,
                            translationRules: showTranslationRules)
            } else {
                MobileArticles(scope: scope, starred: scope == .starred || (scope != .unread && filter == .starred),
                               readingState: articleState,
                               keep: readHere, selectedID: selectedItemID, open: read, translationRules: showTranslationRules,
                               settings: { action = .settings }, importFile: { showImport = true })
                    .id(filter)
            }
        }
        .refreshable { await store.refresh() }
        .id(scope)
        .id(surfaceMode)
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { cancelMarkAll() }
        }
        .modifier(PaneColumnBars(title: columnTitle, visible: visible, isList: true, onSidebar: onSidebar,
                                 searching: searching, toggleSearch: surfaceMode == .gallery ? nil : toggleSearch))
        .background(Theme.list)
    }

    private func toggleSearch() {
        cancelMarkAll()
        opening?.cancel()
        searching.toggle()
    }

    // MARK: - Floating controls

    private func navigationRail(_ bar: ReaderBarRegion, reader: AnyView?, track: PaneTrack, split: Bool) -> AnyView {
        AnyView(DuoRail(track: track, split: split, gallery: surfaceMode == .gallery, reader: reader) { sidebar in
            railButtons(bar, sidebar: sidebar, split: split)
        } add: {
            addMenu.paneButton(scale: railButtonSize(bar) / Theme.paneControlSize)
        }.environment(\.colorScheme, resolvedAppScheme))
    }

    // The rotated cover gives the rail just 342pt between the status
    // cluster and the bottom corners. Fit all eight targets without a scroll.
    private func railButtonSize(_ bar: ReaderBarRegion) -> CGFloat {
        bar.frame.height < 400 ? 40 : Theme.paneControlSize
    }

    private func railButtons(_ bar: ReaderBarRegion, sidebar: Bool, split: Bool) -> some View {
        let size = railButtonSize(bar)
        let showMark = !sidebar && markAllFilter != nil
        let alignment: Alignment = bar.edge == .trailing ? .trailing : .leading
        let remaining = max(0, bar.frame.height - 8 - (showMark ? 2 : 1) * (size + 6))
        let segments = !sidebar && surfaceMode == .feeds && !scope.isCollection && scope != .reading ? 4 : 3
        let compact = remaining < 2 * size + CGFloat(segments) * 46 + 4 * 6
        let scale = min(size, compact ? 44 : size) / Theme.paneControlSize
        let pickerLength = min(CGFloat(segments) * (compact ? 44 : 46), max(132, remaining - 2 * size - 8))
        return VStack(spacing: 6) {
            ScrollView(.vertical) {
                VStack(spacing: compact ? 4 : 6) {
                    Button(sidebar ? "Show list" : "Sidebar", systemImage: "sidebar.left") {
                        if split { setDuoPlace(sources ? .list : .sidebar) }
                        else {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) {
                                place = sidebar ? .list : .sidebar
                            }
                        }
                    }.paneButton(scale: scale)
                    if sidebar {
                        settingsButton.paneButton(scale: scale)
                    } else if surfaceMode != .gallery {
                        Button(searching ? "Close Search" : "Search",
                               systemImage: searching ? "xmark" : "magnifyingglass", action: toggleSearch)
                            .paneButton(scale: scale)
                    }
                    if !compact { Spacer(minLength: 0) }
                    if sidebar || hasListPicker {
                        Group {
                            if sidebar { modePicker } else { listPicker }
                        }
                        .frame(width: pickerLength, height: size)
                        .rotationEffect(.degrees(90))
                        .frame(width: size, height: pickerLength)
                        .paneGlass()
                    }
                    if !sidebar && surfaceMode == .gallery { thumbnailMenu.paneButton(scale: scale) }
                    if !compact { Spacer(minLength: 0) }
                }
                .frame(maxWidth: .infinity, minHeight: remaining)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            if showMark {
                markAllButton(expansion: markAllRequest == nil ? 0 : 1, alignment: alignment, size: size)
                    .buttonStyle(DockIconButtonStyle(size: size))
                    .paneGlass(interactive: true)
                    .frame(width: size, height: size, alignment: alignment)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: markAllRequest != nil)
            }
        }
    }

    private var modePicker: some View {
        PanePicker(
            selection: surfaceMode,
            options: PaneMode.allCases.map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol) }
        ) { mode in
            guard mode != surfaceMode else { return }
            // The mode switch lives in the sidebar. Keep it open while its rows change.
            opening?.cancel()
            leaveReadingList()
            searching = false
            browsing.switchMode(mode)
            sidebarOpenWide = true
        }
    }

    private var hasListPicker: Bool {
        !searching && (surfaceMode != .feeds || (scope != .unread && scope != .starred))
    }

    @ViewBuilder private var listPicker: some View {
        if surfaceMode == .gallery {
            PanePicker(selection: browsing.galleryUnread, options: [
                .init(value: true, title: "Unread", symbol: "circle.inset.filled"),
                .init(value: false, title: "All Media", symbol: "square.grid.2x2")
            ]) { browsing.galleryUnread = $0 }
        } else if scope == .reading {
            PanePicker(selection: browsing.readingScope, options: [
                .init(value: .all, title: "All", symbol: "line.3.horizontal"),
                .init(value: .subscriptions, title: "Subscriptions", symbol: "dot.radiowaves.up.forward"),
                .init(value: .collection, title: "Collection", symbol: "books.vertical")
            ]) { browsing.readingScope = $0 }
        } else if surfaceMode == .library {
            PanePicker(selection: browsing.layout, options: [
                .init(value: .covers, title: "Covers", symbol: "square.grid.2x2"),
                .init(value: .list, title: "List", symbol: "list.bullet")
            ]) { browsing.layout = $0 }
        } else if scope.isCollection {
            PanePicker(selection: browsing.sort, options: [
                .init(value: .recent, title: "Recently Added", symbol: "clock"),
                .init(value: .title, title: "Title", symbol: "textformat.abc"),
                .init(value: .progress, title: "Progress", symbol: "chart.bar")
            ]) { browsing.sort = $0 }
        } else if hasListPicker {
            PanePicker(
                selection: filter,
                options: ListFilter.allCases.map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol) }
            ) { filter = $0 }
        }
    }

    private var thumbnailMenu: some View {
        Menu {
            Picker("Thumbnail Size", selection: $galleryHeight) {
                Text("Small").tag(CGFloat(100))
                Text("Medium").tag(CGFloat(154))
                Text("Large").tag(CGFloat(238))
            }
            .pickerStyle(.inline)
        } label: {
            Label("Thumbnail Size", systemImage: "square.grid.3x3")
        }
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { action = .settings }
    }

    private var addMenu: some View {
        Menu {
            Button("Web URL", systemImage: "link") { action = .web }
            Button("Import EPUB or PDF", systemImage: "doc.badge.plus") { showImport = true }
            Button("RSS Feed", systemImage: "dot.radiowaves.up.forward") { action = .feed }
            Button("Video", systemImage: "play.rectangle") { action = .video }
            Button("Video2Book Jobs", systemImage: "film.stack") { action = .jobs }
        } label: {
            Label("Add", systemImage: "plus")
        }
    }

    private var articleState: ReadingState? {
        if scope == .unread { return .unread }
        if scope == .starred { return nil }
        return filter == .reading ? .reading : (filter == .unread ? .unread : nil)
    }

    private var markAllFilter: PaneBrowsing.ReadList? {
        if surfaceMode == .feeds && articleState == .reading { return nil }
        return searching ? nil : browsing.markAllReadFilter(starred: filter == .starred)
    }

    private func cancelMarkAll() {
        markAllRequest = nil
    }

    private func confirmMarkAll(_ request: MobileMarkAllRequest) {
        guard request == markAllRequest, !markingAll else { return }
        markAllRequest = nil
        markingAll = true
        Task {
            defer { markingAll = false }
            if await store.markAllRead(request) {
                readHere.removeAll()
                Haptics.success()
            }
        }
    }

    @ViewBuilder private func markAllButton(expansion: CGFloat, alignment: Alignment = .leading,
                                                   size: CGFloat = Theme.paneControlSize) -> some View {
        if let filter = markAllFilter {
            let width: CGFloat = 184
            let currentWidth = size + (width - size) * expansion
            ZStack(alignment: alignment) {
                Button("Mark All Read", systemImage: "checkmark.circle") {
                    guard !markingAll, let request = store.prepareMarkAllRead(filter) else { return }
                    Haptics.light()
                    markAllRequest = request
                }
                .accessibilityIdentifier("List.markAllRead")
                .disabled(markingAll)
                .allowsHitTesting(markAllRequest == nil && expansion == 0)
                .accessibilityHidden(markAllRequest != nil)
                .opacity(max(0, 1 - 2 * expansion))
                if let request = markAllRequest {
                    ReadConfirmation(title: "Mark All Read", count: request.count,
                                     confirm: { confirmMarkAll(request) }, cancel: cancelMarkAll)
                        .frame(width: width, height: size)
                        .scaleEffect(currentWidth / width, anchor: alignment == .trailing ? .trailing : .leading)
                        .opacity(max(0, 2 * expansion - 1))
                        .transition(.opacity.combined(with: .scale(scale: 0.65, anchor: alignment == .trailing ? .trailing : .leading))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.08)))
                }
            }
            .frame(width: currentWidth, height: size, alignment: alignment)
            .clipShape(Capsule())
        }
    }

    /// On the phone the list dock also carries the sidebar controls during a swipe.
    private func listDock(side: CGFloat? = nil) -> some View {
        let size = Theme.paneControlSize
        let shared = side != nil
        let confirming = markAllRequest != nil
        return PaneDock(side: side ?? 0) { progress in
            GeometryReader { bounds in
                let slot = size + 10
                let fullWidth = max(0, bounds.size.width - 2 * slot)
                let modeWidth = min(210, fullWidth)
                let thumbnailScale = surfaceMode == .gallery ? 1 - progress : 0
                let thumbnailWidth = slot * thumbnailScale
                let freedWidth = markAllFilter == nil ? slot * (1 - progress) : 0
                let pickerWidth = (hasListPicker ? fullWidth * (1 - progress) : 0) + modeWidth * progress + freedWidth - thumbnailWidth
                MarkAllHandoff(phase: confirming ? 1 : 0, hasPicker: hasListPicker) { expansion, pickerVisibility in
                    dockContents(at: progress, shared: shared) {
                        markAllButton(expansion: expansion)
                    } sidebar: {
                        settingsButton
                    }
                    .buttonStyle(DockIconButtonStyle())
                    .paneGlass(interactive: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Keep one continuous glass surface as the segment count changes.
                    if pickerWidth > 0 {
                        dockContents(at: progress, shared: shared) {
                            listPicker
                        } sidebar: {
                            modePicker
                        }
                        .frame(width: pickerWidth, height: hasListPicker ? size : size * progress)
                        // Fade the embedded UIKit control inside the glass. An
                        // opacity outside the effect only fades its material.
                        .opacity(pickerVisibility)
                        .paneGlass(visible: pickerVisibility > 0)
                        .scaleEffect(0.95 + 0.05 * pickerVisibility, anchor: .trailing)
                        .allowsHitTesting(!confirming && pickerVisibility > 0.9)
                        .accessibilityHidden(confirming || pickerVisibility == 0)
                        .offset(x: -(freedWidth + thumbnailWidth) / 2)
                    }

                    if thumbnailScale > 0 {
                        thumbnailMenu
                            .paneButton()
                            .scaleEffect(thumbnailScale, anchor: .trailing)
                            .opacity(thumbnailScale)
                            .accessibilityHidden(shared && place != .list)
                            .allowsHitTesting(!shared || place == .list)
                            .padding(.trailing, slot)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }

                    addMenu.paneButton()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(height: size)
                .animation(reduceMotion ? nil : .linear(duration: hasListPicker ? 0.29 : 0.19), value: confirming)
            }
        }
    }

    // Only mount both sets of controls during the brief overlap. An invisible
    // segmented control or menu can otherwise still intercept accessibility hits.
    private func dockContents<List: View, Sidebar: View>(
        at progress: CGFloat, shared: Bool, @ViewBuilder list: () -> List, @ViewBuilder sidebar: () -> Sidebar
    ) -> some View {
        let listOpacity = 1 - progress * 1.8
        let sidebarOpacity = 1 - (1 - progress) * 1.8
        return ZStack {
            if listOpacity > 0 {
                list().opacity(listOpacity).accessibilityHidden(shared && place != .list)
            }
            if sidebarOpacity > 0 {
                sidebar().opacity(sidebarOpacity).accessibilityHidden(place != .sidebar)
            }
        }
    }

    // On iPad both sets of controls can be visible at once.
    private var sidebarDock: some View {
        PaneDock { _ in
            HStack(spacing: 10) {
                settingsButton.paneButton()
                modePicker.paneGlass()
                addMenu.paneButton().accessibilityLabel("Add from Sidebar")
            }
        }
    }

    private var columnTitle: String {
        if searching { return "Search" }
        if scope == .all {
            switch surfaceMode {
            case .library: return "Library"
            case .gallery: return browsing.galleryUnread ? "Unread Media" : "Gallery"
            case .feeds: return filter == .all ? "All Articles" : filter.rawValue
            }
        }
        return scope.title(in: surfaceMode, sources: store.sourcesByID)
    }

    private func choose(_ next: PaneScope) {
        searching = false
        guard next != scope || (padActive && padShowsContents) else { return }
        browsing.choose(next, sources: store.feeds)
        opening?.cancel()
        leaveReadingList()
    }

    // Half-fold navigation changes only the lower panes, including when
    // leaving a volume's contents to browse another shelf or feed.
    private func leaveReadingList() {
        if padActive {
            padShowsContents = false
            return
        }
        reading = nil
        if place == .reader { place = .list }
    }

    private func openVolume(_ volume: MobileVolume) {
        opening?.cancel()
        let shelf = store.shelf(browsing, keep: readHere)
        opening = Task {
            do {
                guard let engine = store.engine else { return }
                let result = try await Task.detached(priority: .userInitiated) { [lastItemID] in
                    try MobileReading.open(volume, in: shelf, current: lastItemID, engine: engine)
                }.value
                guard !Task.isCancelled else { return }
                guard let result else {
                    store.message = "There’s nothing to read here yet. Pull down to refresh."
                    return
                }
                if surfaceMode == .library, let source = volume.source {
                    browsing.openedPeriodical(source.id)
                }
                read(result)
            } catch {
                if !Task.isCancelled { store.message = "Couldn’t open this title." }
            }
        }
    }

    private func navigate(_ id: String) {
        guard var next = reading, let item = next.contents.first(where: { $0.id == id }) else { return }
        // The directory is a snapshot. A previous visit may have changed this item.
        next.item = (try? store.engine?.item(id: id)) ?? item
        if !next.isBook && next.item.kind != .feed && next.volumeID != nil {
            next.volumeID = next.item.id
        }
        read(next)
    }

    private func read(_ next: MobileReading) {
        guard !store.erased else { return }
        cancelMarkAll()
        if !searching && scope == .reading {
            readHere.insert(next.volumeID ?? next.item.sourceId ?? next.item.id)
        } else if !searching && surfaceMode == .feeds && articleState != nil {
            readHere.insert(next.item.id)
        }
        lastItemID = next.item.id
        reading = next
        padShowsContents = true
        if padActive { setPadSidebar(false) }
        withAnimation(.snappy(duration: 0.26)) { place = .reader; sources = false }
    }

    private func importDocument(_ url: URL) {
        importing = true
        Task {
            let access = url.startAccessingSecurityScopedResource()
            defer {
                if access { url.stopAccessingSecurityScopedResource() }
                importing = false
            }
            do {
                guard let engine = store.engine else { return }
                let result = try await engine.importFile(path: url.path)
                openSaved(result.itemId)
            } catch { store.message = "Couldn’t import this file. Check that it is a readable EPUB or PDF." }
        }
    }

    private func openSaved(_ id: String) {
        Task {
            await store.reload()
            guard let item = try? store.engine?.item(id: id) else {
                store.message = "This item is not available yet. Refresh your library and try again."
                return
            }
            let volume = store.volumes.first { $0.id == (item.seriesId ?? item.id) }
            // Gallery fills both halves when unfolded. Keep its scope, but put
            // the new document beside its shelf before mounting the reader.
            if surfaceMode == .gallery && knownDuo { browsing.switchMode(.library) }
            if surfaceMode != .gallery { choose(volume?.entry?.kind.scope ?? .saved) }
            place = .list
            if let volume {
                lastItemID = id
                openVolume(volume)
            } else {
                read(MobileReading(item: item, contents: [item]))
            }
        }
    }
}

private struct SharedDock<Content: View>: View {
    let track: PaneTrack
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(track.side) }
}

private struct MarkAllHandoff<Content: View>: View, Animatable {
    var phase: CGFloat
    let hasPicker: Bool
    @ViewBuilder let content: (CGFloat, CGFloat) -> Content

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    var body: some View {
        let motion = MarkAllTransition(phase: phase, hasPicker: hasPicker)
        ZStack { content(motion.expansion, motion.pickerVisibility) }
    }
}

/// One reversible timeline for both confirmation and cancellation. At the
/// handoff the filter is fully hidden and the left button is still circular.
struct MarkAllTransition {
    let expansion: CGFloat
    let pickerVisibility: CGFloat

    init(phase: CGFloat, hasPicker: Bool) {
        func smooth(_ amount: CGFloat) -> CGFloat {
            let t = min(1, max(0, amount))
            return t * t * (3 - 2 * t)
        }
        let split: CGFloat = 0.36
        expansion = smooth(hasPicker ? (phase - split) / (1 - split) : phase)
        pickerVisibility = hasPicker ? smooth(1 - phase / split) : 1
    }
}
