import EddyKit
import Foundation
import Observation

/// Keep the first tap's list and cutoff together. New arrivals during
/// confirmation must stay unread even when the list refreshes.
enum MobileMarkAllRequest: Equatable {
    case list(filter: ItemFilterView, count: UInt32, until: Int64)
    case starred(ids: [String])

    var count: UInt32 {
        switch self {
        case .list(_, let count, _): count
        case .starred(let ids): UInt32(ids.count)
        }
    }
}

/// Only the presentation and the most recent library snapshot live here.
@MainActor @Observable
final class MobileModel {
    // A folded display can keep its old SwiftUI view graph (including the
    // environment model) after teardown. Retire the library independently.
    @ObservationIgnored private(set) var engine: EddyEngine?
    @ObservationIgnored private(set) weak var retiredEngine: EddyEngine?
    let feedIcons: MobileFeedIcons
    let profileID: String
    @ObservationIgnored private weak var library: MobileLibrary?
    private(set) var server: ServerStatusView? {
        didSet { syncMetadata() }
    }
    private(set) var status: StatusView? {
        didSet {
            if status?.mode != .server { server = nil }
            else { syncMetadata() }
        }
    }
    private(set) var erased = false
    private(set) var feeds: [SourceView] = []
    private(set) var folders: [String] = []
    private(set) var galleryFolders: Set<String> = []
    private(set) var volumes: [MobileVolume] = []
    private(set) var counts: [PaneScope: Int] = [:]
    private(set) var groupedFeeds: [String?: [SourceView]] = [:]
    private(set) var sourcesByID: [String: SourceView] = [:]
    var starredCount: Int { counts[.starred] ?? 0 }
    private(set) var revision = 0
    private(set) var articleRevision = 0
    private(set) var libraryFailed = false
    struct AISettingsChange: Equatable {
        let role: AiRoleView
        let id = UUID()
    }
    var aiSettingsChange: AISettingsChange?
    private var aiSettings: AiSettingsView?

    struct TranslationCache: Equatable {
        let language: String
        let glossary: String
        let paired: Bool
    }

    struct SummaryCache: Equatable {
        let language: String
        let paired: Bool
    }

    var translationCache: TranslationCache? {
        aiSettings.map { TranslationCache(language: $0.targetLanguage, glossary: $0.glossary, paired: status?.mode == .server) }
    }

    var summaryCache: SummaryCache? {
        aiSettings.map { SummaryCache(language: $0.summaryLanguage, paired: status?.mode == .server) }
    }

    /// Limit live rule updates to the current subscription. Reading progress,
    /// unread counts and changes to other feeds must not restart the reader.
    struct ReadingRules: Equatable {
        let fullText: FullTextModeView?
        let translations: Set<AutoRuleView>
        let dailyLimit: UInt32?
    }

    func readingRules(for sourceID: String?) -> ReadingRules {
        let source = sourceID.flatMap { sourcesByID[$0] }
        let rules = Set((aiSettings?.rules ?? []).filter { rule in
            guard rule.action == .translate else { return false }
            switch rule.scope {
            case .all: return true
            case .source(let id): return sourceID == id
            case .category(let name): return source?.category == name
            }
        })
        let settings = rules.isEmpty ? nil : aiSettings
        return ReadingRules(fullText: source?.fullText, translations: rules,
                            dailyLimit: settings?.translationDailyLimit)
    }
    private(set) var refreshing = false
    var message: String?
    var retryPairingURL: String?

    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var live = false

    @ObservationIgnored private var metadataRequest: Task<Void, Never>?
    @ObservationIgnored private var autoRefresh: Task<Void, Never>?
    @ObservationIgnored private var liveStart: Task<Void, Never>?

    init(engine: EddyEngine, profileID: String = EddyProfile.defaultID, library: MobileLibrary? = nil) {
        self.profileID = profileID
        self.library = library
        self.engine = engine
        feedIcons = MobileFeedIcons(engine: engine)
        engine.setSyncListener(listener: MobileSync { [weak self] in
            self?.changed()
        } progress: { [weak self] in
            // A progress update alone should not rebuild every list and gallery.
            guard let self, let current = try? self.engine?.status() else { return }
            guard status?.serverOnline != current.serverOnline || status?.syncBlock != current.syncBlock else { return }
            status = current
        })
    }

    func setActive(_ value: Bool) {
        guard !erased else { return }
        active = value
        updateLiveSync()
        refreshIfStale()
    }

    func refreshStatus() {
        guard let engine else { return }
        ticket += 1 // Discard any overview captured before disconnect or re-pair.
        status = (try? engine.status()) ?? status
        updateLiveSync()
        changed()
    }

    private func syncMetadata() {
        // StatusView has no URL. Keep the last known host when offline.
        guard !erased, let status, status.mode != .server || server != nil else { return }
        library?.syncMetadata(for: profileID, serverURL: server?.url)
    }

    func checkServer() async throws {
        guard let engine else { throw CancellationError() }
        defer { refreshStatus() }
        let result = try await engine.serverStatus()
        guard !erased, status?.mode == .server else { return }
        server = result
    }

    func disconnect() async throws {
        guard let engine else { throw CancellationError() }
        defer { refreshStatus() }
        try await engine.disconnectServer()
    }

    func pair(url: String, code: String, device: String) async throws -> ServerStatusView {
        guard let engine else { throw CancellationError() }
        defer { refreshStatus() }
        let result = try await engine.connectServer(url: url, pairingCode: code, deviceName: device)
        server = result
        return result
    }

    func signOut(discardUnsent: Bool) async throws -> SignOutView {
        guard let engine else { throw CancellationError() }
        let result = try await engine.signOutAndErase(discardUnsent: discardUnsent)
        guard result.erased else {
            refreshStatus()
            return result
        }
        _ = retireForSwitch()
        return result
    }

    func retireForSwitch() -> EddyEngine? {
        guard let engine else { return nil }
        erased = true
        active = false
        ticket += 1
        pending?.cancel()
        pending = nil
        metadataRequest?.cancel()
        metadataRequest = nil
        autoRefresh?.cancel()
        autoRefresh = nil
        liveStart?.cancel()
        liveStart = nil
        live = false
        feedIcons.cancelAll()
        engine.stopLiveSync()
        engine.setSyncListener(listener: nil)
        retiredEngine = engine
        self.engine = nil
        return engine
    }

    private func refreshIfStale() {
        guard active, let status, status.mode != .unconfigured else { return }
        let cutoff = Date.now.addingTimeInterval(-600).timeIntervalSince1970 * 1000
        if Double(status.lastRefresh ?? 0) < cutoff {
            guard autoRefresh == nil else { return }
            autoRefresh = Task {
                defer { autoRefresh = nil }
                await refresh(quiet: true)
            }
        }
    }

    // Only sort again after changing the query or library.
    private struct ShelfKey: Equatable {
        let revision: Int
        let mode: PaneMode
        let scope: PaneScope
        let reading: PaneBrowsing.ReadingScope
        let sort: PaneBrowsing.Sort
    }

    @ObservationIgnored private var shelfCache: (key: ShelfKey, items: [MobileVolume])?

    func shelf(_ browsing: PaneBrowsing, keep: Set<String> = []) -> [MobileVolume] {
        if browsing.scope == .reading && !keep.isEmpty {
            return browsing.volumes(volumes, in: .reading, keep: keep)
        }
        let key = ShelfKey(revision: revision, mode: browsing.mode, scope: browsing.scope,
                           reading: browsing.readingScope, sort: browsing.sort)
        if let cached = shelfCache, cached.key == key { return cached.items }
        let items = browsing.volumes(volumes, in: browsing.scope)
        shelfCache = (key, items)
        return items
    }

    private func updateLiveSync() {
        guard let engine else { return }
        let next = active && status?.mode == .server
        guard next != live else { return }
        live = next
        if next {
            liveStart = Task { [weak engine] in
                guard let engine, live, !erased else { return }
                await engine.startLiveSync()
                if !live { engine.stopLiveSync() }
            }
        } else {
            engine.stopLiveSync()
        }
    }

    func refresh(quiet: Bool = false) async {
        guard let engine, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if status?.mode != .unconfigured {
            do {
                _ = try await engine.refresh()
                guard !erased else { return }
                feedIcons.retryMissing()
            } catch {
                if !quiet { message = "Couldn’t refresh. Your local library is still available." }
            }
        }
        await reload()
    }

    func changed() { scheduleReload(after: .milliseconds(150)) }

    // Final progress notifications can arrive in the middle of a pane slide.
    // Coalesce with earlier samples and keep the list stable until it settles.
    func readerChanged() {
        pending?.cancel()
        pending = nil
        scheduleReload(after: .milliseconds(340))
    }

    func deferPendingReload() {
        if pending != nil { readerChanged() }
    }

    private func scheduleReload(after delay: Duration) {
        guard !erased, pending == nil else { return }
        pending = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            pending = nil
            await reload()
        }
    }

    /// Build indexes away from the main actor, then publish the entire result
    /// without suspension. A newer request may have finished in the meantime.
    private struct LibrarySnapshot {
        let status: StatusView
        let feeds: [SourceView]
        let folders: [String]
        let galleryFolders: Set<String>
        let volumes: [MobileVolume]
        let groupedFeeds: [String?: [SourceView]]
        let sourcesByID: [String: SourceView]
        let counts: [PaneScope: Int]
        let settings: AiSettingsView?

        init(engine: EddyEngine) throws {
            let snapshot = try engine.overview()
            let count = try engine.itemCount(query: ItemQueryView(filter: .starred, unreadOnly: false,
                                                                  keep: [], limit: 0, offset: 0))
            let rows = try engine.items(query: ItemQueryView(filter: .continueReading, unreadOnly: false,
                                                             keep: [], limit: snapshot.continueReading, offset: 0))
            let reading = Set(rows.compactMap(\.sourceId))
            settings = try? engine.aiSettings()
            status = snapshot.status
            feeds = snapshot.sources.filter { !$0.saved }
            folders = Set(feeds.compactMap(\.category)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            galleryFolders = Set(snapshot.galleryFolders)
            let stats = Dictionary(uniqueKeysWithValues: snapshot.stats.map { ($0.sourceId, $0) })
            volumes = MobileVolume.all(sources: feeds, entries: snapshot.collection, stats: stats, readingSources: reading)
            groupedFeeds = Dictionary(grouping: feeds, by: \.category)
            sourcesByID = Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0) })
            var badges: [PaneScope: Int] = [.starred: Int(count), .subscriptions: feeds.count,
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
        }
    }

    func reload(initial: Bool = false) async {
        guard let engine else { return }
        ticket += 1
        let request = ticket
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) { [engine] in
                try MobilePerformance.measure("Library snapshot") { try LibrarySnapshot(engine: engine) }
            }.value
            guard request == ticket else { return }
            let first = status == nil
            status = snapshot.status
            if let settings = snapshot.settings { aiSettings = settings }
            feeds = snapshot.feeds
            folders = snapshot.folders
            galleryFolders = snapshot.galleryFolders
            volumes = snapshot.volumes
            groupedFeeds = snapshot.groupedFeeds
            sourcesByID = snapshot.sourcesByID
            counts = snapshot.counts
            libraryFailed = false
            revision += 1
            // The initial snapshot did not mutate anything. Do not cancel
            // the in-flight first page or repeat it when the badges land.
            if !initial { articleRevision += 1 }
            updateLiveSync()
            if first {
                refreshIfStale()
                if snapshot.status.mode == .server, let library, library.activeProfile.serverHost == nil {
                    metadataRequest = Task { try? await checkServer() }
                }
            }
        } catch {
            guard request == ticket else { return }
            libraryFailed = true
            message = "Couldn’t load the library. Pull down to try again."
        }
    }

    func prepareMarkAllRead(_ list: PaneBrowsing.ReadList) -> MobileMarkAllRequest? {
        guard let engine else { return nil }
        let until = Int64(Date.now.timeIntervalSince1970 * 1000)
        do {
            let request: MobileMarkAllRequest
            switch list {
            case .articles(let filter):
                let count = try engine.unreadFeedCount(filter: filter, until: until)
                request = .list(filter: filter, count: count, until: until)
            case .starredFeed(let id):
                request = try starredRequest(sources: [id])
            case .starredFolder(let name):
                request = try starredRequest(sources: Set((groupedFeeds[name] ?? []).map(\.id)))
            }
            guard request.count > 0 else {
                message = "No unread subscription articles in this list."
                return nil
            }
            return request
        } catch {
            message = "Couldn’t count unread articles. Please try again."
            return nil
        }
    }

    // The bulk API accepts one filter. For Starred within a feed or folder,
    // capture just the matching unread IDs before asking for confirmation.
    private func starredRequest(sources: Set<String>) throws -> MobileMarkAllRequest {
        guard let engine else { throw CancellationError() }
        let query = ItemQueryView(filter: .starred, unreadOnly: false, readingState: .unread, keep: [], limit: .max, offset: 0)
        return .starred(ids: try engine.items(query: query).compactMap { item in
            guard item.kind == .feed, let id = item.sourceId, sources.contains(id) else { return nil }
            return item.id
        })
    }

    func markAllRead(_ request: MobileMarkAllRequest) async -> Bool {
        guard let engine else { return false }
        do {
            switch request {
            case let .list(filter, _, until):
                _ = try await engine.markAllRead(filter: filter, until: until)
            case let .starred(ids):
                guard !erased else { return false }
                try await Task.detached(priority: .userInitiated) { try engine.markRead(itemIds: ids) }.value
            }
            await reload()
            return true
        } catch {
            message = "Couldn’t mark all articles as read. Please try again."
            changed()
            return false
        }
    }

    func setFullText(source: SourceView, _ mode: FullTextModeView?) async {
        guard let engine, !source.saved, source.sourceRule != mode else { return }
        do {
            try engine.setSourceFullTextRule(sourceId: source.id, mode: mode)
            await reload()
        } catch { message = "Couldn’t change the full text setting for this subscription." }
    }

    func included(_ source: SourceView) -> Bool {
        source.gallery || source.category.map(galleryFolders.contains) == true
    }

    func toggleGallery(_ target: PaneScope) {
        guard let engine else { return }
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
    let progress: @MainActor @Sendable () -> Void
    init(_ update: @escaping @MainActor @Sendable () -> Void, progress: @escaping @MainActor @Sendable () -> Void) {
        self.update = update
        self.progress = progress
    }
    func onChange() { Task { @MainActor in update() } }
    func onProgress() { Task { @MainActor in progress() } }
}
