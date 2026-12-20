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
        case all = "All"

        var symbol: String {
            switch self {
            case .starred: "star"
            case .unread: "circle.inset.filled"
            case .all: "line.3.horizontal"
            }
        }
    }

    private enum LayerPlace { case sidebar, list, reader }

    private struct SubscriptionRules: Identifiable {
        let source: SourceView
        var id: String { source.id }
    }

    @Environment(MobileModel.self) private var store
    @AppStorage("app.appearance") private var appAppearance = MobileAppearance.system
    @AppStorage("reader.appearance") private var readerAppearance = ReaderAppearance.auto
    @Environment(\.colorScheme) private var inheritedScheme
    @State private var systemScheme: ColorScheme?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("threePane.collapsedFolders") private var folderFolds = MobileFolderFolds()

    @State private var browsing = PaneBrowsing()
    @State private var galleryHeight: CGFloat = 154
    private var surfaceMode: PaneMode { browsing.mode }
    private var scope: PaneScope { browsing.scope }
    private var canRead: Bool { selectedItemID != nil }
    @State private var filter: ListFilter = .all
    @State private var readHere = Set<String>()
    @State private var markAllRequest: MobileMarkAllRequest?
    @State private var markingAll = false
    @State private var reading: MobileReading?
    @State private var lastItemID: String?
    private var selectedItemID: String? { reading?.item.id }

    // Layer state for compact / portrait
    @State private var place: LayerPlace = .list
    @State private var sidebarOpenWide: Bool = true
    @State private var dragX: CGFloat = 0

    @State private var action: MobileAction?
    @State private var translationRules: SubscriptionRules?
    @State private var showImport = false
    @State private var importing = false
    @State private var opening: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let tier = paneTier(for: width)
            let fullScreen = place == .reader && canRead &&
                (tier == .compact || (tier == .medium && surfaceMode == .feeds))

            ZStack(alignment: .leading) {
                (place == .reader && dragX == 0 ? Theme.page : (place == .list && dragX == 0 ? Theme.list : Theme.well))
                    .ignoresSafeArea()

                switch tier {
                case .wide:
                    wideLayout(width: width)
                case .medium:
                    if surfaceMode == .feeds {
                        mediumLayout(width: width)
                    } else {
                        wideLayout(width: width)
                    }
                case .compact:
                    compactLayeredLayout(width: width)
                }
            }
            .frame(width: width)
            .clipped()
            .dismissReadConfirmationOnOutsideTap()
            // Move the whole pane, including the areas behind the status and home bars.
            .ignoresSafeArea(.container, edges: .vertical)
            .environment(\.paneInsets, geo.safeAreaInsets)
            // The full-screen reader can change the status bar contrast.
            // Keep the mounted columns in the app's scheme throughout a drag.
            .environment(\.colorScheme, appAppearance.scheme ?? systemScheme ?? inheritedScheme)
            .background(SceneAppearance(scheme: $systemScheme).allowsHitTesting(false))
            .preferredColorScheme(fullScreen ? readerAppearance.scheme ?? appAppearance.scheme : appAppearance.scheme)
            .onChange(of: tier, initial: true) { _, tier in
                dragX = 0
                if tier != .compact, place == .sidebar {
                    sidebarOpenWide = true
                    place = .list
                }
            }
        }
        .onChange(of: filter) { readHere.removeAll(); cancelMarkAll() }
        .onChange(of: scope) { cancelMarkAll() }
        .onChange(of: surfaceMode) { cancelMarkAll() }
        .onChange(of: place) { cancelMarkAll() }
        .onChange(of: phase) { cancelMarkAll() }
        .onChange(of: action) { cancelMarkAll() }
        .onChange(of: browsing.feeds) { readHere.removeAll() }
        .onChange(of: store.revision) {
            browsing.validateGallery(feeds: store.feeds, folders: store.galleryFolders)
            if let id = selectedItemID, let current = try? store.engine.item(id: id), current != reading?.item {
                reading?.item = current
            }
        }
        .sheet(item: $action) { selected in
            MobileActionSheet(action: selected, engine: store.engine, status: store.status,
                              changed: store.changed, saved: openSaved, subscribed: { id in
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

    private enum WidthTier { case compact, medium, wide }

    // Leave 44 points per mode between the two 50-point glass buttons.
    private static let sidebarWidth: CGFloat = 276

    private func paneTier(for width: CGFloat) -> WidthTier {
        if width >= 1020 { return .wide }
        if width >= 700 { return .medium }
        return .compact
    }

    // MARK: - Wide iPad Landscape (3-pane or 2-pane + sliding sidebar)

    private func wideLayout(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            if sidebarOpenWide {
                sidebarColumn()
                    .overlay(alignment: .bottom) { sidebarDock }
                    .frame(width: Self.sidebarWidth)
                    .transition(.move(edge: .leading))
                Hairline(vertical: true)
            }

            if surfaceMode == .feeds {
                dockedCollection()
                    .frame(width: 330)
                Hairline(vertical: true)
                readerPane()
            } else {
                GeometryReader { column in
                    let width = max(1, column.size.width)
                    let offset = canRead ? min(0, max(-width, (place == .reader ? -width : 0) + dragX)) : 0
                    let cover = 1 + offset / width
                    ZStack(alignment: .leading) {
                        if canRead {
                            readerPane(visible: place == .reader, cover: cover) {
                                withAnimation(.snappy(duration: 0.26)) { place = .list }
                            }
                            .accessibilityHidden(place != .reader)
                        }
                        dockedCollection(cover: cover)
                            .frame(width: width)
                            .offset(x: offset)
                            .accessibilityHidden(place == .reader)
                    }
                    .clipped()
                    .gesture(paneSwipe(drawer: true))
                }
            }
        }
        .background(Theme.page)
    }

    private func dockedCollection(cover: CGFloat = 1) -> some View {
        collectionColumn {
            withAnimation(.snappy(duration: 0.24)) { sidebarOpenWide.toggle() }
        }
        .overlay(alignment: .bottom) {
            listDock().modifier(PaneControlTransition(cover: cover, surface: .list, drawer: true))
        }
    }

    // MARK: - Medium iPad Portrait (Reader full-width; List + Sidebar slide over it)

    private func mediumLayout(width: CGFloat) -> some View {
        let overlayOpen = place != .reader
        let drawerWidth = min(width - 96, Self.sidebarWidth + 336)
        let offset = min(0, max(-drawerWidth, (overlayOpen ? 0 : -drawerWidth) + dragX))
        let coverAmount = 1 + offset / drawerWidth

        return ZStack(alignment: .leading) {
            readerPane(visible: !overlayOpen, cover: coverAmount) {
                withAnimation(.snappy(duration: 0.26)) { place = .list }
            }
            .scaleEffect(1 - 0.03 * coverAmount)
            .clipShape(RoundedRectangle(cornerRadius: 12 * coverAmount, style: .continuous))
            .overlay(Theme.scrim.opacity(coverAmount).allowsHitTesting(false))
            .accessibilityHidden(overlayOpen)
            .overlay {
                if overlayOpen && selectedItemID != nil {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        withAnimation(.snappy(duration: 0.24)) { place = .reader }
                    }
                }
            }

            // Sliding List + Sidebar drawer
            HStack(spacing: 0) {
                sidebarColumn(visible: overlayOpen)
                    .overlay(alignment: .bottom) {
                        sidebarDock.modifier(PaneControlTransition(cover: coverAmount, surface: .list, drawer: true))
                    }
                    .frame(width: Self.sidebarWidth)
                Hairline(vertical: true)
                collectionColumn(visible: overlayOpen)
                    .overlay(alignment: .bottom) {
                        listDock().modifier(PaneControlTransition(cover: coverAmount, surface: .list, drawer: true))
                    }
            }
            .frame(width: drawerWidth)
            .accessibilityHidden(!overlayOpen)
            .background(Theme.list)
            .overlay(alignment: .trailing) { Hairline(vertical: true) }
            .shadow(color: .black.opacity(0.18 * coverAmount), radius: 16, x: 4)
            .offset(x: offset)
        }
        .contentShape(Rectangle())
        .gesture(paneSwipe(drawer: true))
    }

    // MARK: - Compact iPhone (3-Layer Horizontal Slide + Sinking Backdrop)

    private func compactLayeredLayout(width: CGFloat) -> some View {
        // One continuous horizontal track shared by all three mounted panes.
        let sidebarWidth = min(width * 0.82, 300)
        let origin: CGFloat = switch place {
        case .sidebar: sidebarWidth
        case .list: 0
        case .reader: -width
        }
        let lower: CGFloat = place == .sidebar || !canRead ? 0 : -width
        let upper: CGFloat = place == .reader ? 0 : sidebarWidth
        let listOffset = min(upper, max(lower, origin + dragX))
        let readerSink = 1 + min(0, listOffset) / width
        let listSink = max(0, listOffset) / sidebarWidth

        return ZStack(alignment: .leading) {
            // Layer 0 (deepest): Reader
            readerPane(visible: place == .reader, cover: readerSink) {
                withAnimation(.snappy(duration: 0.26)) { place = .list }
            }
            .accessibilityHidden(place != .reader)
            .scaleEffect(1 - 0.04 * readerSink)
            .clipShape(RoundedRectangle(cornerRadius: 14 * readerSink, style: .continuous))
            .overlay(Theme.scrim.opacity(readerSink).allowsHitTesting(false))

            // Layer 1 (middle): List or Library Shelf
            collectionColumn(visible: place == .list) {
                guard place == .list else { return }
                withAnimation(.snappy(duration: 0.26)) { place = .sidebar }
            }
            .frame(width: width)
            .scaleEffect(1 - 0.03 * listSink)
            .clipShape(RoundedRectangle(cornerRadius: 12 * listSink, style: .continuous))
            .overlay(Theme.scrim.opacity(listSink * 0.65).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.14 * readerSink), radius: 14, x: 4)
            // The gap beside a shrunken list must not reveal lines of the article behind it.
            .background(Theme.well)
            .overlay {
                if place == .sidebar {
                    Color.clear.contentShape(Rectangle()).onTapGesture {
                        withAnimation(.snappy(duration: 0.24)) { place = .list }
                    }
                }
            }
            .offset(x: listOffset)
            .accessibilityHidden(place != .list)
            .allowsHitTesting(place != .reader)

            // Layer 2 (top-left): Sidebar slides in beside the sinking list
            sidebarColumn(visible: place == .sidebar) {
                withAnimation(.snappy(duration: 0.24)) { place = .list }
            }
            .frame(width: sidebarWidth)
            .accessibilityHidden(place != .sidebar)
            .overlay(alignment: .trailing) { Hairline(vertical: true) }
            .offset(x: (listSink - 1) * sidebarWidth)
        }
        .contentShape(Rectangle())
        .gesture(paneSwipe(drawer: false))
        // Only the content slides. The dock stays in screen coordinates, outside
        // the pane gesture, and follows the same progress in either direction.
        .overlay(alignment: .bottom) {
            // Keep the dock mounted so a tap as the list comes to rest
            // reaches the same button the user saw during the swipe.
            listDock(side: listSink)
                .modifier(PaneControlTransition(cover: readerSink, surface: .list))
                .allowsHitTesting(place != .reader)
                .accessibilityHidden(place == .reader)
        }
    }

    private func paneSwipe(drawer: Bool) -> PaneSwipe {
        PaneSwipe { distance in
            if markAllRequest != nil { cancelMarkAll() }
            dragX = distance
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
                dragX = 0
                place = destination
            }
        }
    }

    // Keep the reader mounted once opened. Preloading it behind the initial list
    // would mark an article read before the user ever selected it.
    @ViewBuilder
    private func readerPane(visible: Bool = true, cover: CGFloat = 0, onBack: (() -> Void)? = nil) -> some View {
        if canRead, let reading {
            MobileReader(engine: store.engine, reading: reading,
                         visible: visible, cover: cover, back: onBack, navigate: navigate, changed: store.changed)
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
                              count: count, chosen: scope == target, indent: indent) {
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
                    VStack(alignment: .leading, spacing: 2) {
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
                                    VStack(spacing: 2) {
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
                    VStack(alignment: .leading, spacing: 2) {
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
                Button {
                    action = .settings
                } label: {
                    Label(connectionTitle, systemImage: store.refreshing ? "arrow.triangle.2.circlepath" : "person.crop.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                }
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

    private var connectionTitle: String {
        if store.refreshing { return "Refreshing…" }
        guard let status = store.status else { return "Settings" }
        switch status.mode {
        case .unconfigured: return "Connect an Account"
        case .standalone: return "FreshRSS"
        case .server: return status.serverOnline ? "Eddy Server" : "Server Offline"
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
           let feed = store.feeds.first(where: { $0.id == id }),
           let folder = feed.category, store.galleryFolders.contains(folder) {
            Label(name ?? "Shown with \(folder)", systemImage: "folder.fill").disabled(true)
            if name == nil {
                Button("Remove Folder from Gallery", systemImage: "folder.badge.minus") {
                    store.toggleGallery(.folder(folder))
                }
            }
        } else {
            let included = switch target {
            case let .feed(id): store.feeds.contains { $0.id == id && $0.gallery }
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
            if surfaceMode == .gallery {
                MobileGallery(engine: store.engine, scope: scope.galleryScope, unreadOnly: browsing.galleryUnread,
                              rowHeight: galleryHeight, revision: store.revision, changed: store.changed)
            } else if surfaceMode == .library || scope.isCollection || scope == .reading {
                MobileShelf(engine: store.engine, volumes: store.shelf(browsing),
                            covers: surfaceMode == .library && browsing.layout == .covers,
                            selectedID: reading?.volumeID ?? reading?.item.sourceId, open: openVolume,
                            translationRules: showTranslationRules)
            } else {
                MobileArticles(scope: scope, starred: scope == .starred || (scope != .unread && filter == .starred),
                               unread: scope == .unread || (scope != .starred && filter == .unread),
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
        .modifier(PaneColumnBars(title: columnTitle, visible: visible, isList: true, onSidebar: onSidebar))
        .background(Theme.list)
    }

    // MARK: - Floating controls

    private var modePicker: some View {
        PanePicker(
            selection: surfaceMode,
            options: PaneMode.allCases.map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol) }
        ) { mode in
            guard mode != surfaceMode else { return }
            // The mode switch lives in the sidebar. Keep it open while its rows change.
            opening?.cancel()
            reading = nil
            browsing.switchMode(mode)
            if place == .reader { place = .list }
            sidebarOpenWide = true
        }
    }

    private var hasListPicker: Bool {
        surfaceMode != .feeds || (scope != .unread && scope != .starred)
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

    private var markAllFilter: PaneBrowsing.ReadList? {
        browsing.markAllReadFilter(starred: filter == .starred)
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

    @ViewBuilder private func markAllButton(expansion: CGFloat) -> some View {
        if let filter = markAllFilter {
            let size = Theme.paneControlSize
            let width: CGFloat = 184
            let currentWidth = size + (width - size) * expansion
            ZStack(alignment: .leading) {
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
                        .scaleEffect(currentWidth / width, anchor: .leading)
                        .opacity(max(0, 2 * expansion - 1))
                        .transition(.opacity.combined(with: .scale(scale: 0.65, anchor: .leading))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.08)))
                }
            }
            .frame(width: currentWidth, height: size, alignment: .leading)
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
        guard next != scope else { return }
        browsing.choose(next, sources: store.feeds)
        opening?.cancel()
        reading = nil
        if place == .reader { place = .list }
    }

    private func openVolume(_ volume: MobileVolume) {
        opening?.cancel()
        opening = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { [engine = store.engine, lastItemID] in
                    try MobileReading.open(volume, current: lastItemID, engine: engine)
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
        next.item = (try? store.engine.item(id: id)) ?? item
        read(next)
    }

    private func read(_ next: MobileReading) {
        cancelMarkAll()
        if surfaceMode == .feeds && (filter == .unread || scope == .unread) {
            readHere.insert(next.item.id)
        }
        lastItemID = next.item.id
        reading = next
        withAnimation(.snappy(duration: 0.26)) { place = .reader }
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
                let result = try await store.engine.importFile(path: url.path)
                openSaved(result.itemId)
            } catch { store.message = "Couldn’t import this file. Check that it is a readable EPUB or PDF." }
        }
    }

    private func openSaved(_ id: String) {
        Task {
            await store.reload()
            guard let item = try? store.engine.item(id: id) else {
                store.message = "This item is not available yet. Refresh your library and try again."
                return
            }
            let volume = store.volumes.first { $0.id == (item.seriesId ?? item.id) }
            // An imported title can open over Gallery without replacing its media scope.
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
