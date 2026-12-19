import EddyKit
import Foundation
import Observation

/// Only the presentation and the most recent library snapshot live here.
@MainActor @Observable
final class MobileModel {
    let engine: EddyEngine
    let feedIcons: MobileFeedIcons
    private(set) var status: StatusView?
    private(set) var feeds: [SourceView] = []
    private(set) var folders: [String] = []
    private(set) var galleryFolders: Set<String> = []
    private(set) var volumes: [MobileVolume] = []
    private(set) var counts: [PaneScope: Int] = [:]
    private(set) var groupedFeeds: [String?: [SourceView]] = [:]
    private(set) var sourcesByID: [String: SourceView] = [:]
    var starredCount: Int { counts[.starred] ?? 0 }
    private(set) var revision = 0
    struct AISettingsChange: Equatable {
        let role: AiRoleView
        let id = UUID()
    }
    var aiSettingsChange: AISettingsChange?
    private(set) var refreshing = false
    var message: String?

    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var live = false

    init(engine: EddyEngine) {
        self.engine = engine
        feedIcons = MobileFeedIcons(engine: engine)
        engine.setSyncListener(listener: MobileSync { [weak self] in self?.changed() })
    }

    func setActive(_ value: Bool) {
        active = value
        updateLiveSync()
        guard active, let status, status.mode != .unconfigured else { return }
        let cutoff = Date.now.addingTimeInterval(-600).timeIntervalSince1970 * 1000
        if Double(status.lastRefresh ?? 0) < cutoff {
            Task { await refresh(quiet: true) }
        }
    }

    // A pane drag invalidates the surrounding view on each frame. Sorting the
    // entire collection is only needed after changing the query or library.
    private struct ShelfKey: Equatable {
        let revision: Int
        let mode: PaneMode
        let scope: PaneScope
        let reading: PaneBrowsing.ReadingScope
        let sort: PaneBrowsing.Sort
    }

    @ObservationIgnored private var shelfCache: (key: ShelfKey, items: [MobileVolume])?

    func shelf(_ browsing: PaneBrowsing) -> [MobileVolume] {
        let key = ShelfKey(revision: revision, mode: browsing.mode, scope: browsing.scope,
                           reading: browsing.readingScope, sort: browsing.sort)
        if let cached = shelfCache, cached.key == key { return cached.items }
        let items = browsing.volumes(volumes, in: browsing.scope)
        shelfCache = (key, items)
        return items
    }

    private func updateLiveSync() {
        let next = active && status?.mode == .server
        guard next != live else { return }
        live = next
        if next {
            Task {
                guard live else { return }
                await engine.startLiveSync()
                if !live { engine.stopLiveSync() }
            }
        } else {
            engine.stopLiveSync()
        }
    }

    func refresh(quiet: Bool = false) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if status?.mode != .unconfigured {
            do {
                _ = try await engine.refresh()
                feedIcons.retryMissing()
            } catch {
                if !quiet { message = "Couldn’t refresh. Your local library is still available." }
            }
        }
        await reload()
    }

    func changed() {
        guard pending == nil else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(150))
            pending = nil
            await reload()
        }
    }

    func reload() async {
        ticket += 1
        let request = ticket
        do {
            let (snapshot, count, reading) = try await Task.detached(priority: .userInitiated) { [engine] in
                let snapshot = try engine.overview()
                let count = try engine.itemCount(query: ItemQueryView(filter: .starred, unreadOnly: false,
                                                                       keep: [], limit: 0, offset: 0))
                let rows = try engine.items(query: ItemQueryView(filter: .continueReading, unreadOnly: false,
                                                                 keep: [], limit: snapshot.continueReading, offset: 0))
                return (snapshot, Int(count), Set(rows.compactMap(\.sourceId)))
            }.value
            guard request == ticket else { return }
            status = snapshot.status
            feeds = snapshot.sources.filter { !$0.saved }
            folders = Set(feeds.compactMap(\.category)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            galleryFolders = Set(snapshot.galleryFolders)
            let stats = Dictionary(uniqueKeysWithValues: snapshot.stats.map { ($0.sourceId, $0) })
            volumes = MobileVolume.all(sources: feeds, entries: snapshot.collection, stats: stats, readingSources: reading)
            groupedFeeds = Dictionary(grouping: feeds, by: \.category)
            sourcesByID = Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0) })
            var badges: [PaneScope: Int] = [.starred: count, .subscriptions: feeds.count,
                                             .saved: snapshot.collection.count]
            for source in feeds {
                let unread = Int(source.unread)
                badges[.feed(source.id)] = unread
                badges[.unread, default: 0] += unread
                if let folder = source.category { badges[.folder(folder), default: 0] += unread }
            }
            for volume in volumes {
                if volume.inProgress { badges[.reading, default: 0] += 1 }
                if let entry = volume.entry { badges[entry.kind.scope, default: 0] += 1 }
            }
            badges[.all] = badges[.unread]
            counts = badges
            revision += 1
            updateLiveSync()
        } catch {
            if request == ticket { message = "Couldn’t load the library. Pull down to try again." }
        }
    }

    func setFullText(source: SourceView, _ mode: FullTextModeView?) async {
        guard !source.saved, source.sourceRule != mode else { return }
        do {
            try engine.setSourceFullTextRule(sourceId: source.id, mode: mode)
            await reload()
        } catch { message = "Couldn’t change the full text setting for this subscription." }
    }

    func included(_ source: SourceView) -> Bool {
        source.gallery || source.category.map(galleryFolders.contains) == true
    }

    func toggleGallery(_ target: PaneScope) {
        do {
            switch target {
            case let .feed(id):
                guard let feed = sourcesByID[id] else { return }
                try engine.setSourceGallery(sourceId: id, shown: !feed.gallery)
            case let .folder(name):
                try engine.setFolderGallery(name: name, shown: !galleryFolders.contains(name))
            default: return
            }
            changed()
        } catch { message = "Couldn’t update Gallery." }
    }
}

private final class MobileSync: SyncListener, Sendable {
    let update: @MainActor @Sendable () -> Void
    init(_ update: @escaping @MainActor @Sendable () -> Void) { self.update = update }
    func onChange() { Task { @MainActor in update() } }
    func onProgress() {}
}
