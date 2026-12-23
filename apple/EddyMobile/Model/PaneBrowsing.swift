import EddyKit
import Foundation

enum PaneMode: String, CaseIterable {
    case feeds = "Feeds"
    case library = "Library"
    case gallery = "Gallery"

    var symbol: String {
        switch self {
        case .feeds: "newspaper"
        case .library: "books.vertical"
        case .gallery: "photo.on.rectangle.angled"
        }
    }
}

/// A scope says which content to show. The mode decides how to present it.
enum PaneScope: Hashable {
    case all, unread, starred, reading, saved, books, pdfs, web, media
    case subscriptions, folder(String), feed(String)

    var isCollection: Bool {
        switch self {
        case .saved, .books, .pdfs, .web, .media: true
        default: false
        }
    }

    func title(in mode: PaneMode, sources: [String: SourceView]) -> String {
        switch self {
        case .all: mode == .feeds ? "All Articles" : (mode == .library ? "All" : "All Media")
        case .unread: "Unread"
        case .starred: "Starred"
        case .reading: "Continue Reading"
        case .saved: "Saved"
        case .books: "Books"
        case .pdfs: "PDFs"
        case .web: "Saved Web"
        case .media: "Saved Media"
        case .subscriptions: "All Subscriptions"
        case let .folder(name): name
        case let .feed(id): sources[id]?.title ?? "Subscription"
        }
    }

    func symbol(in mode: PaneMode) -> String {
        switch self {
        case .all: mode == .feeds ? "tray" : mode.symbol
        case .unread: "circle.inset.filled"
        case .starred: "star"
        case .reading: "book.pages"
        case .saved: "bookmark"
        case .books: "book.closed"
        case .pdfs: "doc.richtext"
        case .web: "globe"
        case .media: "photo.stack"
        case .subscriptions: "dot.radiowaves.up.forward"
        case .folder: "folder"
        case .feed: "newspaper"
        }
    }
}

/// Stored outside the browsing selection so folding a folder never navigates
/// away from the currently selected subscription.
struct MobileFolderFolds: RawRepresentable, Equatable {
    private(set) var collapsed: Set<String> = []

    init() {}

    init?(rawValue: String) {
        guard let folders = try? JSONDecoder().decode(Set<String>.self, from: Data(rawValue.utf8)) else { return nil }
        collapsed = folders
    }

    var rawValue: String {
        guard let data = try? JSONEncoder().encode(collapsed.sorted()) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    mutating func toggle(_ name: String) {
        collapsed.formSymmetricDifference([name])
    }
}

struct PaneBrowsing {
    private(set) var mode: PaneMode = .feeds
    private(set) var feeds: PaneScope = .all
    private(set) var library: PaneScope = .all
    private(set) var gallery: PaneScope = .all
    var galleryUnread = false
    var readingScope: ReadingScope = .all
    var sort: Sort = .recent
    var layouts: [PaneScope: Layout] = [:]

    enum Layout: String { case covers = "Covers", list = "List" }
    enum ReadingScope { case all, subscriptions, collection }
    enum Sort { case recent, title, progress }

    var scope: PaneScope {
        switch mode {
        case .feeds: feeds
        case .library: library
        case .gallery: gallery
        }
    }

    var layout: Layout {
        get { layouts[library] ?? .covers }
        set { layouts[library] = newValue }
    }

    enum ReadList: Equatable {
        case articles(ItemFilterView)
        case starredFeed(String)
        case starredFolder(String)
    }

    func markAllReadFilter(starred: Bool) -> ReadList? {
        switch (mode, scope) {
        case (.feeds, .all): .articles(starred ? .starred : .all)
        case (.feeds, .unread), (.library, .subscriptions): .articles(.all)
        case (.feeds, .starred): .articles(.starred)
        case (.feeds, .feed(let id)): starred ? .starredFeed(id) : .articles(.source(id: id))
        case (.feeds, .folder(let name)) where starred: .starredFolder(name)
        case (.feeds, .folder(let name)), (.library, .folder(let name)): .articles(.category(name: name))
        default: nil
        }
    }

    mutating func switchMode(_ newMode: PaneMode) {
        mode = newMode
    }

    // Mirror an explicit choice, never the act of switching views. A feed
    // belongs to a shelf, but entering that shelf must not forget the feed.
    mutating func choose(_ next: PaneScope, sources: [SourceView]) {
        switch mode {
        case .feeds:
            feeds = next
            switch next {
            case .unread, .starred: break
            case let .feed(id):
                if let feed = sources.first(where: { $0.id == id }) {
                    library = feed.category.map(PaneScope.folder) ?? .subscriptions
                }
            default: library = next
            }
        case .library:
            library = next
            feeds = next == .subscriptions ? .all : next
        case .gallery:
            gallery = next
        }
    }

    mutating func openedPeriodical(_ id: String) {
        feeds = .feed(id)
    }

    mutating func validateGallery(feeds: [SourceView], folders: Set<String>) {
        switch gallery {
        case let .feed(id) where !feeds.contains(where: {
            $0.id == id && ($0.gallery || $0.category.map(folders.contains) == true)
        }):
            gallery = .all
        case let .folder(name) where !folders.contains(name):
            gallery = .all
        default: break
        }
    }

    func volumes(_ volumes: [MobileVolume], in scope: PaneScope, keep: Set<String> = []) -> [MobileVolume] {
        let matches = volumes.filter { volume in
            switch scope {
            case .all: true
            case .reading:
                (volume.inProgress || keep.contains(volume.id)) && (readingScope == .all || (readingScope == .subscriptions) == (volume.source != nil))
            case .saved: volume.entry != nil
            case .books, .pdfs, .web, .media: volume.entry?.kind.scope == scope
            case .subscriptions: volume.source != nil
            case let .folder(name): volume.source?.category == name
            default: false
            }
        }
        if scope == .reading { return matches.sorted { $0.lastRead > $1.lastRead } }
        guard mode == .feeds else { return matches.sorted { $0.updated > $1.updated } }
        switch sort {
        case .recent: return matches.sorted { $0.added > $1.added }
        case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .progress: return matches.sorted { $0.progress > $1.progress }
        }
    }
}

extension PaneScope {
    var galleryScope: GalleryScopeView {
        switch self {
        case .media: .saved
        case let .feed(id): .source(id: id)
        case let .folder(name): .folder(name: name)
        default: .all
        }
    }
}

/// Each directory and its current item move together, even during a pane drag.
struct MobileReading {
    var item: ItemView
    var contents: [ItemView]
    var volumeID: String?
    var hasMore = false

    // A starred chapter opened from a mixed list still follows that list.
    var isBook: Bool { volumeID != nil && volumeID == item.seriesId }

    func boundary(next: Bool) -> String {
        if isBook { return next ? "Last chapter" : "First chapter" }
        if next && hasMore { return volumeID == nil ? "Load more in the list" : "More articles in Feeds" }
        if contents.count <= 1 && volumeID != nil && item.kind != .feed { return next ? "End of article" : "Start of article" }
        return next ? "End of list" : "Start of list"
    }

    static func open(_ volume: MobileVolume, in shelf: [MobileVolume] = [], current: String?, engine: EddyEngine) throws -> Self? {
        let items: [ItemView]
        var hasMore = false
        if let source = volume.source {
            let page = try engine.items(query: ItemQueryView(filter: .source(id: source.id), unreadOnly: false,
                                                            keep: [], limit: 301, offset: 0))
            items = Array(page.prefix(300))
            hasMore = page.count > items.count
        } else if let series = volume.entry?.seriesId {
            items = try engine.items(query: ItemQueryView(filter: .series(id: series), unreadOnly: false,
                                                         keep: [], limit: volume.entry?.chapters ?? 2000, offset: 0))
        } else {
            // Single entries share a reading sequence, but the tap always wins
            // over the last item remembered from a different volume.
            var ids = shelf.filter { $0.source == nil && $0.entry?.seriesId == nil }.map(\.id)
            if !ids.contains(volume.id) { ids.append(volume.id) }
            items = try ids.compactMap { try engine.item(id: $0) }
            guard let item = items.first(where: { $0.id == volume.id }) else { return nil }
            return MobileReading(item: item, contents: items, volumeID: volume.id)
        }
        let selected = items.first { $0.id == current }
        let resume = items.first { $0.id == volume.entry?.resumeItemId }
        let started = items.first { $0.readingState == .reading }
        let choice = selected ?? resume ?? started ?? items.first { $0.readingState == .unread } ?? items.first
        guard let item = choice else { return nil }
        return MobileReading(item: item, contents: items, volumeID: volume.id, hasMore: hasMore)
    }
}

extension ItemView {
    // The core's built-in saved source has an internal label. Show the
    // publication for feeds, the site for saved pages and the format for files.
    var mobileSource: String {
        if kind == .feed { return sourceTitle ?? "Feed" }
        if format == .pdf { return "PDF" }
        if kind == .chapter { return "Chapter" }
        return url.flatMap { URL(string: $0)?.host } ?? "Saved"
    }
}

extension CollectionKindView {
    var scope: PaneScope {
        switch self {
        case .book: .books
        case .pdf: .pdfs
        case .media: .media
        case .webPage, .webSeries: .web
        }
    }
}
