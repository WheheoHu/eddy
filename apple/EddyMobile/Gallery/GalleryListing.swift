import EddyKit
import Observation
import SwiftUI

/// The viewer and the grid share the same post, even while a refresh is deferred.
@Observable
final class GalleryPost: Identifiable {
    let id: String
    private(set) var item: ItemView
    var media: MediaSetView?
    private var feedThumbnail: String?
    var readingState: ReadingState
    var starred: Bool
    var measuredAspect: CGFloat?
    var resolving = false
    var resolved = false
    var verified = false
    var settingRead = false
    var settingStar = false

    init(_ entry: GalleryEntryView) {
        id = entry.item.id
        item = entry.item
        media = entry.media
        feedThumbnail = entry.thumbnail
        readingState = entry.item.readingState
        starred = entry.item.starred
    }

    func update(_ entry: GalleryEntryView) {
        item = entry.item
        if !settingRead { readingState = item.readingState }
        if !settingStar { starred = item.starred }
        if !resolving, let known = entry.media { media = known }
        feedThumbnail = entry.thumbnail
    }

    var thumbnail: String? {
        if let value = media?.thumbnail { return value }
        if let value = media?.items.first?.preview { return value }
        return feedThumbnail
    }

    var aspect: CGFloat {
        let first = media?.items.first
        if let w = first?.width, let h = first?.height, w > 0, h > 0 {
            return min(2.6, max(0.45, CGFloat(w) / CGFloat(h)))
        }
        if first?.kind == .embed { return 16 / 9 }
        return measuredAspect ?? 1
    }
}

extension MediaItemView {
    var preview: String? { poster ?? (kind == .image ? src : nil) }
}

struct GalleryRow: Identifiable {
    struct Cell: Identifiable {
        let post: GalleryPost
        let width: CGFloat
        var id: String { post.id }
    }

    let cells: [Cell]
    let height: CGFloat
    let bottom: CGFloat
    var id: String { cells[0].id }

    static let gap: CGFloat = 5
    static let margin: CGFloat = 8
    static let cornerRadius: CGFloat = 7

    /// The last row is leading aligned. Every other row fills the width without cropping.
    static func layout(_ posts: [GalleryPost], width: CGFloat, height: CGFloat) -> [Self] {
        let available = width - 2 * margin
        guard available > 0, height > 0 else { return [] }
        var rows: [Self] = []
        var pending: [GalleryPost] = []
        var aspect: CGFloat = 0
        var bottom = margin - gap
        for (index, post) in posts.enumerated() {
            pending.append(post)
            aspect += post.aspect
            let space = available - CGFloat(pending.count - 1) * gap
            if aspect * height >= space || index == posts.count - 1 {
                let fitted = min(height, space / aspect)
                bottom += gap + fitted
                let cells = pending.map { Cell(post: $0, width: fitted * $0.aspect) }
                rows.append(Self(cells: cells, height: fitted, bottom: bottom))
                aspect = 0
                pending = []
            }
        }
        return rows
    }

    static func passed(_ rows: [Self], y: CGFloat) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].bottom < y { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

@MainActor
@Observable
final class GalleryListing {
    let engine: EddyEngine
    let images = MobileImageCache()
    private let scope: GalleryScopeView
    private let unreadOnly: Bool
    private let changed: () -> Void
    private(set) var posts: [GalleryPost] = []
    private(set) var rows: [GalleryRow] = []
    private(set) var loading = false
    private(set) var hasMore = true
    private(set) var failed = false
    var updateFailed = false

    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var height: CGFloat = 0
    @ObservationIgnored private var retained = Set<String>()
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var layoutPending = false
    @ObservationIgnored private var viewing = false
    @ObservationIgnored private(set) var scrolling = false
    @ObservationIgnored private var notification: Task<Void, Never>?

    init(engine: EddyEngine, scope: GalleryScopeView, unreadOnly: Bool, changed: @escaping () -> Void) {
        self.engine = engine
        self.scope = scope
        self.unreadOnly = unreadOnly
        self.changed = changed
    }

    func resize(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
        layout(updateGrid: true)
    }

    func setScrolling(_ active: Bool) {
        scrolling = active
        resume()
    }

    func setViewing(_ active: Bool) {
        viewing = active
        resume()
    }

    private func resume() {
        guard !viewing, !scrolling else { return }
        if layoutPending { layout() }
        if refreshPending { refresh() }
    }

    private func layout(updateGrid: Bool = false) {
        // A resized window or a newly fetched page needs real return targets
        // behind the viewer. Keep its paging sequence intact until dismissal.
        if viewing || scrolling {
            layoutPending = true
            guard updateGrid && viewing else { return }
        } else {
            layoutPending = false
            posts.removeAll { $0.media?.status == .noMedia }
        }
        rows = GalleryRow.layout(posts, width: width, height: height)
    }

    func refresh() {
        guard !viewing, !scrolling, !loading else { refreshPending = true; return }
        refreshPending = false
        fetch(append: false)
    }

    func loadMore() {
        guard !loading, hasMore, !failed else { return }
        fetch(append: true)
    }

    private func fetch(append: Bool) {
        loading = true
        failed = false
        // The SQL result excludes no-media posts and, under Unread Only,
        // everything read during this session. Neither consumes a page slot.
        let count = posts.lazy.filter { $0.media?.status != .noMedia && (!self.unreadOnly || $0.readingState == .unread) }.count
        let offset = append ? count : 0
        let limit = append ? 80 : max(80, count)
        Task {
            do {
                let entries = try await Task.detached(priority: .userInitiated) { [engine, scope, unreadOnly] in
                    try engine.galleryItems(scope: scope, unreadOnly: unreadOnly,
                                            limit: UInt32(limit), offset: UInt32(offset))
                }.value
                if !append && (viewing || scrolling) {
                    refreshPending = true
                } else {
                    merge(entries, append: append)
                    hasMore = entries.count == limit
                }
            } catch {
                failed = true
            }
            loading = false
            resume()
        }
    }

    private func merge(_ entries: [GalleryEntryView], append: Bool) {
        let known = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        var next = append ? posts : []
        var included = append ? Set(known.keys) : Set<String>()
        for entry in entries where included.insert(entry.item.id).inserted {
            if let post = known[entry.item.id] {
                post.update(entry)
                next.append(post)
            } else {
                next.append(GalleryPost(entry))
            }
        }
        if unreadOnly, !append, !retained.isEmpty {
            next += posts.filter { retained.contains($0.id) && !included.contains($0.id) }
            next.sort {
                if $0.item.publishedAt == $1.item.publishedAt { return $0.id < $1.id }
                return $0.item.publishedAt > $1.item.publishedAt
            }
        }
        posts = next
        layout(updateGrid: append)
    }

    func resolve(_ post: GalleryPost, force: Bool = false) {
        guard !post.resolving, force || !post.resolved else { return }
        post.resolving = true
        Task {
            let media = try? await engine.resolveMedia(itemId: post.id, force: force)
            post.resolved = true
            post.resolving = false
            if let media { apply(media, to: post) }
        }
    }

    func verify(_ post: GalleryPost) async {
        guard !post.verified, post.media?.status == .ready else { return }
        post.verified = true
        if let media = try? await engine.verifyMedia(itemId: post.id) {
            apply(media, to: post)
        }
    }

    private func apply(_ media: MediaSetView, to post: GalleryPost) {
        let aspect = post.aspect
        post.media = media
        if media.status == .noMedia || aspect != post.aspect { layout() }
        if media.status == .noMedia { notify() }
    }

    func noteSize(_ size: CGSize, for post: GalleryPost) {
        guard post.measuredAspect == nil, size.width > 0, size.height > 0 else { return }
        let aspect = post.aspect
        post.measuredAspect = min(2.6, max(0.45, size.width / size.height))
        if aspect != post.aspect { layout() }
    }

    func setRead(_ post: GalleryPost, _ read: Bool) {
        let previous = post.readingState
        let target: ReadingState = read ? .read : .unread
        guard previous != target, !post.settingRead else { return }
        post.settingRead = true
        post.readingState = target
        if unreadOnly, read { retained.insert(post.id) }
        Task {
            defer { post.settingRead = false }
            do {
                let id = post.id
                try await Task.detached(priority: .utility) { [engine] in
                    if read { try engine.markRead(itemIds: [id]) }
                    else { try engine.markUnread(itemIds: [id]) }
                }.value
                if !read { retained.remove(post.id) }
                notify()
            } catch {
                post.readingState = previous
                if read { retained.remove(post.id) }
                updateFailed = true
            }
        }
    }

    func toggleStar(_ post: GalleryPost) {
        guard !post.settingStar else { return }
        post.settingStar = true
        post.starred.toggle()
        Task {
            defer { post.settingStar = false }
            do {
                try await engine.setStarred(itemId: post.id, starred: post.starred)
                notify()
            } catch {
                post.starred.toggle()
                updateFailed = true
            }
        }
    }

    // Several posts can cross the top together. Refresh sidebar counts once.
    private func notify() {
        notification?.cancel()
        notification = Task { [changed] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            changed()
        }
    }
}

struct GalleryReadActions: View {
    let post: GalleryPost
    let listing: GalleryListing

    var body: some View {
        Group {
            if post.readingState != .read {
                Button("Mark as Read", systemImage: "envelope.open") { listing.setRead(post, true) }
            }
            if post.readingState != .unread {
                Button("Mark as Unread", systemImage: "envelope") { listing.setRead(post, false) }
            }
        }
        .disabled(post.settingRead)
    }
}
