import AppKit
import CoreImage
import EddyKit
import ImageIO
import Observation
import os
import PDFKit
import SwiftUI

extension EddyError {
    /// UniFFI's localized description includes the case and field names.
    var displayMessage: String {
        switch self {
        case let .Failed(message), let .Offline(message), let .Unauthorized(message),
             let .UpgradeRequired(message), let .NotConfigured(message), let .NotFound(message),
             let .ProviderChanged(_, message):
            message
        }
    }
}

enum AppMode: String, CaseIterable, Identifiable {
    case threePane = "Three-Pane"
    case library = "Library"
    case gallery = "Gallery"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .threePane: "rectangle.split.3x1"
        case .library: "books.vertical"
        case .gallery: "photo.on.rectangle.angled"
        }
    }
}

/// Something picked in the command palette, for the view that can do it.
/// The token makes picking the same thing twice a change.
/// A site's icon, and whether it is a dark or a light drawing on nothing:
/// such an icon is made for a browser's tab and vanishes on a background
/// of its own tone, so it is set on a plate of the other.
struct SiteIcon: @unchecked Sendable {
    enum Ink {
        case dark, light, mixed
    }

    let image: NSImage
    let ink: Ink
    /// The icon's longer side in pixels: a favicon is small, and is not
    /// drawn much larger than it is.
    let pixels: Int
    /// A soft field of the icon's colours to set it on: the icon enlarged
    /// until it bleeds off, on its own tone, blurred. A few dozen pixels,
    /// stretched to whatever it backs.
    let backdrop: NSImage
    /// The field is light: what is written on it is dark.
    let backdropIsLight: Bool

    init(image: NSImage, pixels: CGImage?) {
        self.image = image
        self.pixels = max(pixels?.width ?? 0, pixels?.height ?? 0, 16)
        ink = Self.ink(of: pixels)
        (backdrop, backdropIsLight) = Self.backdrop(of: pixels, ink: ink)
    }

    private static let blurring = CIContext(options: [.cacheIntermediates: false])

    /// Two to three, as a book's cover is.
    private static func backdrop(of image: CGImage?, ink: Ink) -> (NSImage, Bool) {
        let width = 36, height = 54
        // What shows through the icon and around it: the opposite of a
        // one-tone drawing, the icon's own average colour otherwise.
        var tone: (r: Double, g: Double, b: Double) = switch ink {
        case .dark: (0.93, 0.93, 0.94)
        case .light: (0.13, 0.13, 0.15)
        case .mixed: (0.45, 0.45, 0.48)
        }
        var small = [UInt8](repeating: 0, count: 8 * 8 * 4)
        if ink == .mixed, let image,
           let context = CGContext(data: &small, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            var r = 0.0, g = 0.0, b = 0.0, a = 0.0
            for index in stride(from: 0, to: small.count, by: 4) {
                r += Double(small[index]); g += Double(small[index + 1]); b += Double(small[index + 2]); a += Double(small[index + 3])
            }
            if a > 0 { tone = (r / a, g / a, b / a) }
        }
        var field = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &field, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (NSImage(size: NSSize(width: 1, height: 1)), tone.r + tone.g + tone.b > 1.8) }
        context.setFillColor(red: tone.r, green: tone.g, blue: tone.b, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let image {
            // Larger than the cover, so its middle fills it.
            let side = Double(height) * 1.25
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: (Double(width) - side) / 2, y: (Double(height) - side) / 2, width: side, height: side))
        }
        var light = tone.r * 0.2126 + tone.g * 0.7152 + tone.b * 0.0722 > 0.6
        guard let drawn = context.makeImage() else { return (NSImage(size: NSSize(width: 1, height: 1)), light) }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let blurred = CIImage(cgImage: drawn).clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 9.0])
            .cropped(to: extent)
        let soft = blurring.createCGImage(blurred, from: extent) ?? drawn
        // How bright it came out, to choose the colour of what is written.
        var sample = [UInt8](repeating: 0, count: 4)
        if let one = CGContext(data: &sample, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            one.interpolationQuality = .high
            one.draw(soft, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            light = (0.2126 * Double(sample[0]) + 0.7152 * Double(sample[1]) + 0.0722 * Double(sample[2])) / 255 > 0.6
        }
        return (NSImage(cgImage: soft, size: NSSize(width: width, height: height)), light)
    }

    /// Read from a 16 by 16 copy: icons with see-through parts whose solid
    /// pixels are all nearly black, or all nearly white.
    static func ink(of image: CGImage?) -> Ink {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let image,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .mixed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var solid = 0.0, dark = 0.0, light = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.5 else { continue }
            // Premultiplied: back to the colour itself.
            let luminance = (0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])) / 255 / alpha
            solid += 1
            if luminance < 0.25 { dark += 1 } else if luminance > 0.85 { light += 1 }
        }
        // A square full of colour is its own background.
        guard solid > 0, solid < Double(side * side) * 0.9 else { return .mixed }
        if dark / solid > 0.9 { return .dark }
        if light / solid > 0.9 { return .light }
        return .mixed
    }
}

/// What the bottom banner says, and what it offers to do about it.
struct Notice: Equatable {
    enum Kind: Equatable {
        case info
        /// Something failed; the text can be copied.
        case error
        /// A page was saved; "Show" brings it into view.
        case saved(itemID: String)
        /// A feed was subscribed to; "Show" lists it.
        case subscribed(sourceID: String)
        /// A file was exported; "Show in Finder" reveals it.
        case exported(path: String)
    }

    let text: String
    var kind: Kind = .info
    /// The same words twice are two notices, each with its own timeout.
    var token = UUID()
}

struct PaletteRequest<Value: Equatable>: Equatable {
    let value: Value
    var token = UUID()
}

/// A sidebar entry of the current mode.
enum Destination: Equatable {
    case threePane(ThreePaneView.Selection)
    case library(LibraryFilter)
    /// A subscription on the library's shelf.
    case libraryFeed(sourceID: String)
    case gallery(GalleryScopeView)
}

/// What the palette asks of the reader showing `itemID`.
struct ReaderCommand: Equatable {
    enum Action: Equatable {
        case summary
        case regenerateSummary
        case readingMode(ReadingMode)
        /// Translation on (the way it was last shown) or back to the original.
        case toggleTranslation
        /// Clears cached translations for the item and translates again.
        case retryTranslation
        /// Between the reflowed text and the web page.
        case toggleWeb
        /// Between the full text and the feed's content.
        case toggleFullText
        case step(Direction)
        case export(ExportFormatView)
        /// The contents beside the text, or over it where there is no room
        /// beside: shown or hidden the way the reader's own button does.
        case toggleContents
    }

    let itemID: String
    let action: Action
}

/// A position in a rendered article. Repeated URLs can have distinct captions.
struct ArticlePicture {
    let url: String
    let caption: String
}

/// Media to show in the full-window viewer from outside the Gallery.
struct MediaRequest: Identifiable {
    let id = UUID()
    let entry: GalleryEntryView
    /// Article media takes precedence over the item's gallery cache.
    var selection: MediaSetView?
    var initialPage = 0
    var refererPage: String?
    var captions: [String] = []
    var isArticleAlbum: Bool { !captions.isEmpty }
}

/// A list of subscription articles, as "Mark All as Read" sees it.
struct ArticleList: Equatable {
    let filter: ItemFilterView
    let title: String
}

/// What "Mark All as Read" would mark: counted, with the moment it was
/// counted, when the dialog opens. Articles arriving after aren't marked.
struct MarkAllRequest: Identifiable {
    let id = UUID()
    let list: ArticleList
    let count: Int
    let until: Int64
}

/// Document schema version drift between this Mac and the paired `eddy-server`.
enum ServerSchemaMismatch: Equatable {
    /// The server runs an older document schema (or predates reporting it).
    case serverOlder(server: UInt32?, local: UInt32)
    /// The server runs a newer document schema than this Mac.
    case clientOlder(server: UInt32, local: UInt32)

    init?(server: ServerStatusView?) {
        guard let server else { return nil }
        let local = coreDocSchemaVersion()
        guard let remote = server.docSchema else {
            self = .serverOlder(server: nil, local: local)
            return
        }
        if remote < local {
            self = .serverOlder(server: remote, local: local)
        } else if remote > local {
            self = .clientOlder(server: remote, local: local)
        } else {
            return nil
        }
    }

    var shortPrompt: String {
        switch self {
        case .serverOlder: String(localized: "Update eddy-server")
        case .clientOlder: String(localized: "Update Eddy")
        }
    }

    var icon: String {
        switch self {
        case .serverOlder: "exclamationmark.triangle"
        case .clientOlder: "arrow.down.circle"
        }
    }

    var statusLabel: String {
        switch self {
        case let .serverOlder(server: .some(remote), local: local):
            String(localized: "v\(remote) (this Mac is v\(local))")
        case let .serverOlder(server: nil, local: local):
            String(localized: "Older server (this Mac is v\(local))")
        case let .clientOlder(server: remote, local: local):
            String(localized: "v\(remote) (this Mac is v\(local))")
        }
    }

    var detail: String {
        switch self {
        case let .serverOlder(server: .some(remote), local: local):
            String(localized: "Your eddy-server uses document schema v\(remote) while this Mac uses v\(local). Synced items upgrade locally when opened; update eddy-server to keep both in step.")
        case let .serverOlder(server: nil, local: local):
            String(localized: "This eddy-server is older and does not report its document schema (this Mac uses v\(local)). Synced items upgrade locally when opened; update eddy-server to keep both in step.")
        case let .clientOlder(server: remote, local: local):
            String(localized: "Your eddy-server uses a newer document schema (v\(remote)) than this Mac (v\(local)). Update Eddy on this Mac for full compatibility.")
        }
    }
}

/// Outcome of loading an item's document for the reader.
enum DocumentLoad {
    case loaded(DocumentView)
    case missing
    case upgradeRequired(String)
    case failed(String)
}

/// A video URL or local video file ready for the Video-to-Book preflight sheet.
struct VideoConvertRequest: Identifiable, Equatable {
    let id = UUID()
    var source: String
    var suggestedTitle: String?
}

extension RuleScopeView {
    func matches(sourceID: String?, category: String?) -> Bool {
        switch self {
        case .all: true
        case let .source(id): id == sourceID
        case let .category(name): name == category
        }
    }
}

/// App-wide state over the engine. Views read lists through it so a single
/// `revision` bump refreshes everything after a change.
@Observable
@MainActor
final class AppModel {
    let profileStore: EddyProfileStore
    private(set) var engine: EddyEngine?
    private(set) var activeProfile: EddyProfile
    private(set) var profiles: [EddyProfile]
    private(set) var profileGeneration = 0
    private(set) var changingProfile = false
    var profileError: String?
    var addingProfile = false
    private var startup: Task<Void, Never>?
    private var controlStartup: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?

    var status: StatusView?
    var sources: [SourceView] = []
    var stats: [String: SourceStatsView] = [:]
    var series: [SeriesView] = []
    /// Everything that is not a subscription article.
    var collection: [CollectionEntryView] = []
    var tags: [TagView] = []
    /// Folders shown in the Gallery as a whole.
    var galleryFolders: [String] = []
    /// Articles, pages and chapters started but not finished.
    var continueReadingCount = 0
    var revision = 0
    var busy = false
    /// Older articles added so far while FreshRSS history loads; 0 otherwise.
    var historyAdded = 0
    /// The banner along the bottom of the window.
    var notice: Notice?
    /// A plain notice, saying what happened.
    var message: String? {
        get { notice?.text }
        set { notice = newValue.map { Notice(text: $0) } }
    }

    /// Shows what went wrong; the banner can copy it.
    func report(_ error: Error, about subject: String? = nil) {
        let description = (error as? EddyError)?.displayMessage ?? error.localizedDescription
        let text = subject.map { "\($0): \(description)" } ?? description
        notice = Notice(text: text, kind: .error)
    }
    var openError: String?

    /// What is being read; shared by both modes so switching keeps context.
    var currentItemID: String?

    /// A collection entry just imported, for the current mode to bring into view.
    var revealed: String?

    var paletteVisible = false

    /// A sidebar is in over the content, in a window too narrow to have it
    /// beside. Kept here so that switching mode, from the switch at the
    /// sidebar's foot, leaves the sidebar in.
    var sidebarPulled = false

    /// Settings are a panel over the window.
    var settingsVisible = false

    /// Something lies over the window's content and takes its keys.
    var overlayVisible: Bool { paletteVisible || settingsVisible }

    /// Opens Settings, on a page if one is named.
    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { UserDefaults.standard.set(tab.rawValue, forKey: "settings.tab") }
        paletteVisible = false
        mediaRequest = nil
        settingsVisible = true
    }

    /// Translation on or off for the item being read (⌥A).
    func toggleTranslation() {
        guard let id = currentItemID else { return }
        readerCommand = PaletteRequest(value: ReaderCommand(itemID: id, action: .toggleTranslation))
    }

    /// What Three-Pane's sidebar has chosen. Kept here, not in the view: it
    /// outlives a switch of mode, and the Library sets it. The sidebars of
    /// the two modes follow each other, each choice made in one setting
    /// what the other shows next (`chose`).
    var threePaneSelection: ThreePaneView.Selection? = .smart(.all)

    /// Chosen in Three-Pane's sidebar: the Library's shelf follows, where
    /// it has one for it (not for unread, starred or a tag).
    func chose(_ selection: ThreePaneView.Selection?) {
        threePaneSelection = selection
        if let selection, let filter = LibraryFilter(selection, feeds: feeds) {
            UserDefaults.standard.set(filter.rawValue, forKey: LibraryFilter.key)
        }
    }

    /// Chosen in the Library's sidebar: Three-Pane's follows.
    func chose(_ filter: LibraryFilter) {
        threePaneSelection = ThreePaneView.Selection(filter, folders: folders)
    }

    /// A subscription opened from the Library's shelf: Three-Pane lists it.
    func opened(feed sourceID: String) {
        threePaneSelection = .feed(sourceID)
    }

    /// Picked in the palette, for the current mode: a sidebar entry, an item
    /// to open, a command for the reader.
    var navigation: PaletteRequest<Destination>?
    var revealedItem: PaletteRequest<String>?
    var readerCommand: PaletteRequest<ReaderCommand>?

    /// A collection entry waiting for the user to confirm its deletion.
    var pendingDeletion: CollectionEntryView?

    /// The article list on screen, for "Mark All as Read"; nil when none is
    /// (collections, search results, a book).
    var currentList: ArticleList?
    /// "Mark All as Read" waiting for the user to confirm.
    var pendingMarkAll: MarkAllRequest?

    var savingURL = false
    /// The Add Feed sheet, while it is up.
    var addingFeed: AddFeedRequest?
    var translationRuleSource: SourceView?
    var importing = false
    var mediaRequest: MediaRequest?
    private var videoConversions: [VideoConvertRequest] = []
    var pendingVideoConvert: VideoConvertRequest? {
        didSet {
            // SwiftUI clears the sheet binding on both submit and cancel.
            if pendingVideoConvert == nil, !videoConversions.isEmpty {
                Task { @MainActor in presentNextVideo() }
            }
        }
    }
    var activeExport: ActiveExportState?
    var videoJobs: [VideoJobView] = []
    var serverVideoCapable = false
    var serverVideoStatus: ServerVideoStatusView?
    var serverAdminURL: URL?
    /// Non-nil when the paired server's document schema differs from this Mac's.
    var serverSchemaMismatch: ServerSchemaMismatch?
    var showingVideoJobs = false
    var showingVideoHistory = false
    private var videoHistory = VideoJobHistory() {
        didSet {
            if oldValue != videoHistory {
                videoHistory.save(service: profileStore.keychainService(for: activeProfile))
            }
        }
    }
    private var activeVideoIDs: Set<String> = []
    private var videoJobsSeeded = false
    private var videoSeedPending = true
    private var refreshAfterSeed = false
    private var videoJobsRefreshTask: Task<Void, Never>?
    private var videoJobsGeneration = 0

    private var leadImages: [String: String?] = [:]
    /// Shared thumbnails and reader images. Full-size viewer images stay
    /// with their page, outside this cache.
    private var imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 256 << 20
        cache.countLimit = 512
        return cache
    }()
    private var spoolWatcher: SpoolWatcher?
    private var refreshTimer: Timer?
    private var loadingHistory = false

    init(store: EddyProfileStore = .shared) {
        profileStore = store
        activeProfile = store.activeProfile
        profiles = store.profiles
        observeActivation()
        do {
            let (profile, engine) = try EddyCore.openActive(store: store)
            try attach(engine, to: profile)
        } catch {
            openError = error.localizedDescription
        }
    }

    // MARK: Libraries

    private func attach(_ engine: EddyEngine, to profile: EddyProfile) throws {
        try engine.setWebRenderer(renderer: WebViewRenderer())
        activeProfile = profile
        profiles = profileStore.profiles
        self.engine = engine
        openError = nil
        videoHistory = .load(service: profileStore.keychainService(for: profile))
        reload()

        // Listener callbacks may already be enqueued when a library closes.
        let generation = profileGeneration
        engine.setVideoJobListener(listener: VideoJobBridge { [weak self] in
            guard self?.profileGeneration == generation else { return }
            self?.scheduleVideoJobsRefresh()
        })
        engine.setSyncListener(listener: SyncBridge(change: { [weak self] in
            guard self?.profileGeneration == generation else { return }
            self?.reloadSoon()
        }, progress: { [weak self] in
            guard self?.profileGeneration == generation else { return }
            self?.syncProgressed()
        }))
        spoolWatcher = SpoolWatcher(path: engine.spoolDir()) { [weak self] in
            Task { @MainActor in
                guard self?.profileGeneration == generation else { return }
                await self?.importCaptures()
            }
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard self?.profileGeneration == generation else { return }
                await self?.refresh(quiet: true)
            }
        }
        startup = Task {
            guard !Task.isCancelled else { return }
            await importCaptures()
            guard !Task.isCancelled else { return }
            await refreshVideoJobs(initial: true)
            guard !Task.isCancelled else { return }
            await refreshServerCapability()
        }
        controlStartup = Task {
            guard !Task.isCancelled else { return }
            _ = try? await engine.startControlServer()
        }
        if NSApp?.isActive == true { becameActive() }
    }

    private func detach() async {
        // A pending startup must finish before its socket can be removed.
        controlStartup?.cancel()
        await controlStartup?.value
        controlStartup = nil
        profileGeneration += 1
        startup?.cancel()
        startup = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        spoolWatcher = nil // Cancels the directory source on deinit.
        pendingReload?.cancel()
        pendingReload = nil
        reloadTicket += 1
        historyTask?.cancel()
        historyTask = nil
        captureImport?.cancel()
        captureImport = nil
        videoJobsRefreshTask?.cancel()
        videoJobsRefreshTask = nil
        videoJobsGeneration += 1
        engine?.setSyncListener(listener: nil)
        engine?.setVideoJobListener(listener: nil)
        engine?.stopLiveSync()
        if let currentItemID { engine?.leaveTranslation(itemId: currentItemID) }
        for key in translatingPages { engine?.cancelTranslation(itemId: key) }
        translatingPages.removeAll()
        cancelActiveExport()
        activeExport = nil
        engine?.stopControlServer()
        engine = nil

        imageCache.removeAllObjects()
        leadImages.removeAll()
        itemsCache.removeAll()
        feedIconsLoading.values.forEach { $0.cancel() }
        feedIconsLoading.removeAll()
        feedIcons.removeAll()
        media = GalleryMedia(model: self)
        galleryScrolling = false
        listsHeldUntil = .distantPast
        aiSnapshot = nil
        fullTextRulesSourceID = nil
        translationRulesSourceID = nil
        status = nil
        sources = []
        stats = [:]
        series = []
        collection = []
        tags = []
        galleryFolders = []
        continueReadingCount = 0
        busy = false
        historyAdded = 0
        loadingHistory = false
        notice = nil
        addingProfile = false
        currentItemID = nil
        viewedItemID = nil
        currentList = nil
        threePaneSelection = .smart(.all)
        UserDefaults.standard.removeObject(forKey: LibraryFilter.key)
        UserDefaults.standard.removeObject(forKey: "gallery.scope")
        sidebarPulled = false
        unreadMark = nil
        navigation = nil
        readerCommand = nil
        revealed = nil
        revealedItem = nil
        paletteVisible = false
        mediaRequest = nil
        pendingDeletion = nil
        pendingMarkAll = nil
        pendingSeries = nil
        pendingUnsubscribe = nil
        translationRuleSource = nil
        addingFeed = nil
        savingURL = false
        importing = false
        videoConversions = []
        pendingVideoConvert = nil
        showingVideoJobs = false
        showingVideoHistory = false
        videoJobs = []
        videoJobsSeeded = false
        activeVideoIDs = []
        videoSeedPending = true
        refreshAfterSeed = false
        serverVideoCapable = false
        serverVideoStatus = nil
        serverAdminURL = nil
        serverSchemaMismatch = nil
    }

    func switchProfile(to id: String) async {
        guard !changingProfile, id != activeProfile.id, !profileStore.isSingleDirectoryOverride else { return }
        do {
            try await activate(id)
        } catch {
            profileError = error.localizedDescription
            report(error)
        }
    }

    private func activate(_ id: String) async throws {
        changingProfile = true
        profileError = nil
        defer { changingProfile = false }
        let previous = activeProfile.id
        await detach()
        do {
            let selected = try profileStore.selectProfile(id: id)
            try attach(EddyCore.open(profile: selected, store: profileStore), to: selected)
        } catch {
            // Keep the last usable library selected if the new one cannot open.
            do {
                let restored = try profileStore.selectProfile(id: previous)
                try attach(EddyCore.open(profile: restored, store: profileStore), to: restored)
            } catch {
                activeProfile = profileStore.activeProfile
                openError = error.localizedDescription
            }
            throw error
        }
    }

    func addAndSwitchProfile(name: String?) async throws {
        guard !changingProfile else { return }
        let added = try profileStore.addProfile(name: name)
        profiles = profileStore.profiles
        try await activate(added.id)
    }

    func renameProfile(id: String, name: String) throws {
        guard !changingProfile, !profileStore.isSingleDirectoryOverride else { return }
        let renamed = try profileStore.renameProfile(id: id, name: name)
        if id == activeProfile.id { activeProfile = renamed }
        profiles = profileStore.profiles
    }

    func removeInactiveProfile(id: String) throws {
        guard !changingProfile, id != activeProfile.id, let profile = profileStore.profile(id: id) else { return }
        let selected = try profileStore.removeProfile(id: id)
        VideoJobHistory.clear(service: profileStore.keychainService(for: profile))
        profiles = profileStore.profiles
        // Removing the legacy directory can select the first remaining library.
        if selected.id != activeProfile.id { try profileStore.selectProfile(id: activeProfile.id) }
    }

    func removeOrEraseActiveProfile(discardUnsent: Bool) async throws -> SignOutView {
        guard !changingProfile else { throw EddyProfileError.profileNotFound(activeProfile.id) }
        changingProfile = true
        profileError = nil
        defer { changingProfile = false }
        guard let outcome = try await engine?.signOutAndErase(discardUnsent: discardUnsent) else {
            throw EddyProfileError.profileNotFound(activeProfile.id)
        }
        guard outcome.erased else { return outcome }

        await detach()
        VideoJobHistory.clear(service: profileStore.keychainService(for: activeProfile))
        if profileStore.isSingleDirectoryOverride {
            AppReset.restart()
            return outcome
        }
        if profiles.count == 1 { await AppReset.eraseAppData() }
        do {
            activeProfile = try profileStore.removeProfile(id: activeProfile.id)
            profiles = profileStore.profiles
            try attach(EddyCore.open(profile: activeProfile, store: profileStore), to: activeProfile)
        } catch {
            openError = error.localizedDescription
            profileError = openError
            throw error
        }
        return outcome
    }

    func syncServerMetadata(_ serverURL: String?) {
        guard !profileStore.isSingleDirectoryOverride,
              let updated = profileStore.syncServerMetadata(id: activeProfile.id, serverURL: serverURL),
              updated != activeProfile else { return }
        activeProfile = updated
        profiles = profileStore.profiles
    }

    // MARK: Lists

    /// Reads everything the lists are drawn from and shows it, before
    /// returning: for a change the user just made and is looking at. It
    /// holds the main thread for as long as the library takes to count
    /// (a fifth of a second for a hundred thousand articles), so what can
    /// wait a moment goes through `reloadSoon`.
    func reload() {
        itemsCache.removeAll()
        guard let engine else { return }
        reloadTicket += 1
        show(Self.overview(engine))
    }

    /// What `reload` reads, in one piece so it can be read off the main thread.
    private struct Overview: Sendable {
        var status: StatusView?
        var aiSettings: AiSettingsSnapshotView?
        var sources: [SourceView]
        var stats: [String: SourceStatsView]
        var series: [SeriesView]
        var collection: [CollectionEntryView]
        var tags: [TagView]
        var galleryFolders: [String]
        var continueReadingCount: Int
    }

    /// The core reads it all on a connection of its own, so the calls the
    /// interface goes on making meanwhile don't wait for it.
    private nonisolated static func overview(_ engine: EddyEngine) -> Overview {
        // The keychain may be locked. Keep language and glossary available
        // for cache reads without claiming the local providers are ready.
        let aiSettings = (try? engine.aiSettingsSnapshot()) ?? (try? engine.aiSettings()).map {
            AiSettingsSnapshotView(settings: $0, hasTranslationKey: false, hasSummaryKey: false)
        }
        if let read = try? engine.overview() {
            return Overview(
                status: read.status,
                aiSettings: aiSettings,
                sources: read.sources,
                stats: Dictionary(uniqueKeysWithValues: read.stats.map { ($0.sourceId, $0) }),
                series: read.series,
                collection: read.collection,
                tags: read.tags,
                galleryFolders: read.galleryFolders,
                continueReadingCount: Int(read.continueReading)
            )
        }
        // One piece failed: the others still show.
        let started = ItemQueryView(filter: .continueReading, unreadOnly: false, keep: [], limit: 0, offset: 0)
        return Overview(
            status: try? engine.status(),
            aiSettings: aiSettings,
            sources: (try? engine.sources()) ?? [],
            stats: Dictionary(uniqueKeysWithValues: ((try? engine.sourceOverview()) ?? []).map { ($0.sourceId, $0) }),
            series: (try? engine.seriesList()) ?? [],
            collection: (try? engine.collection()) ?? [],
            tags: (try? engine.tags()) ?? [],
            galleryFolders: (try? engine.galleryFolders()) ?? [],
            continueReadingCount: Int((try? engine.itemCount(query: started)) ?? 0)
        )
    }

    /// Only what differs is set: a view that reads the tags is not drawn
    /// again because an article was read.
    private func show(_ overview: Overview) {
        checkReadingRules(overview)
        if status != overview.status { status = overview.status }
        if let mode = status?.mode, mode != .server, activeProfile.serverHost != nil {
            syncServerMetadata(nil)
        }
        if sources != overview.sources { sources = overview.sources }
        if stats != overview.stats { stats = overview.stats }
        if series != overview.series { series = overview.series }
        if collection != overview.collection { collection = overview.collection }
        if tags != overview.tags { tags = overview.tags }
        if galleryFolders != overview.galleryFolders { galleryFolders = overview.galleryFolders }
        if continueReadingCount != overview.continueReadingCount { continueReadingCount = overview.continueReadingCount }
        revision += 1
    }

    private var pendingReload: Task<Void, Never>?
    /// Counts the reloads asked for, so that one read in the background is
    /// dropped when a later one has been shown, or is on its way.
    @ObservationIgnored private var reloadTicket = 0
    /// Until when lists keep still: the reader is sliding between an
    /// article's text and its web page.
    @ObservationIgnored private var listsHeldUntil = Date.distantPast

    /// The reader calls this as its text and web page start trading places.
    func holdLists(for seconds: TimeInterval) {
        listsHeldUntil = max(listsHeldUntil, Date().addingTimeInterval(seconds))
    }

    /// Coalesce bursts of position and reading state changes. Recount the
    /// library off the main thread once the reader's slide has settled.
    func reloadSoon() {
        // What is listed has changed already; the rest follows shortly.
        itemsCache.removeAll()
        guard pendingReload == nil else { return }
        pendingReload = Task {
            try? await Task.sleep(for: .milliseconds(350))
            await listsAtRest()
            guard !Task.isCancelled else { return }
            pendingReload = nil
            guard let engine else { return }
            reloadTicket += 1
            let ticket = reloadTicket
            let overview = await Task.detached(priority: .userInitiated) { Self.overview(engine) }.value
            // Something may have started moving while the library was read.
            await listsAtRest()
            guard ticket == reloadTicket else { return }
            itemsCache.removeAll()
            show(overview)
        }
    }

    /// Returns once nothing is moving that redrawing the lists would stop:
    /// fingers on the reader or the Gallery, the reader sliding between an
    /// article's text and its web page.
    private func listsAtRest() async {
        while EdgeGestureTracker.anyActive || galleryScrolling || Date() < listsHeldUntil {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// `keep` stay in a filtered list when their reading state changes.
    ///
    /// The last few answers are kept until something changes (`reload`,
    /// `reloadSoon`): the views that list articles ask again whenever their
    /// body runs, which is several times as a swipe between columns ends,
    /// and each asking is a query and some hundreds of rows across the
    /// bridge.
    func items(_ filter: ItemFilterView, readingState: ReadingState? = nil, keep: [String] = [], limit: UInt32 = 500) -> [ItemView] {
        _ = revision
        let query = ItemQueryView(filter: filter, unreadOnly: false, readingState: readingState, keep: keep, limit: limit, offset: 0)
        if let kept = itemsCache[query] { return kept }
        let rows = (try? engine?.items(query: query)) ?? []
        if itemsCache.count >= 8 { itemsCache.removeAll() }
        itemsCache[query] = rows
        return rows
    }

    @ObservationIgnored private var itemsCache: [ItemQueryView: [ItemView]] = [:]

    func item(_ id: String) -> ItemView? {
        _ = revision
        return try? engine?.item(id: id)
    }

    var feeds: [SourceView] { sources.filter { !$0.saved } }
    var savedSourceID: String? { sources.first { $0.saved }?.id }
    var unreadTotal: Int { feeds.reduce(0) { $0 + Int($1.unread) } }

    /// The folders subscriptions are filed in, by name.
    var folders: [String] {
        Array(Set(feeds.compactMap(\.category))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Subscriptions in a folder; `nil` for the ones in none.
    func feeds(inFolder folder: String?) -> [SourceView] {
        feeds.filter { $0.category == folder }
    }

    func unread(inFolder folder: String?) -> Int {
        feeds(inFolder: folder).reduce(0) { $0 + Int($1.unread) }
    }

    func entry(_ id: String) -> CollectionEntryView? {
        collection.first { $0.id == id }
    }

    /// The collection entry an item belongs to: its series, or the saved
    /// page or PDF itself. Subscription articles belong to none.
    func entry(containing item: ItemView) -> CollectionEntryView? {
        if let seriesID = item.seriesId { return collection.first { $0.seriesId == seriesID } }
        return item.kind == .feed ? nil : entry(item.id)
    }

    func entry(containing itemID: String?) -> CollectionEntryView? {
        guard let itemID, let item = item(itemID) else { return nil }
        return entry(containing: item)
    }

    /// Partial articles contribute their actual progress to a subscription.
    /// A chapter in progress is neither unread nor finished.
    struct LibraryReading {
        var feeds: [String: (count: Int, progress: Double)] = [:]
        var chapters: [String: Int] = [:]
    }

    var libraryReading: LibraryReading {
        items(.continueReading, limit: .max).reduce(into: LibraryReading()) { reading, item in
            if item.kind == .feed, let source = item.sourceId {
                reading.feeds[source, default: (0, 0)].count += 1
                reading.feeds[source, default: (0, 0)].progress += item.progress
            } else if let series = item.seriesId {
                reading.chapters[series, default: 0] += 1
            }
        }
    }

    func chapters(_ seriesID: String) -> [ItemView] {
        items(.series(id: seriesID), limit: 2000)
    }

    /// Articles and saved pages by title, newest first.
    func titleMatches(_ text: String, limit: UInt32 = 20) -> [ItemView] {
        items(.title(text: text), limit: limit)
    }

    func search(_ query: String) async -> [SearchResultView] {
        guard let engine, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let found = (try? await engine.searchAll(query: query, limit: 80)) ?? []
        guard engine === self.engine else { return [] }
        // The search may have found the server gone (or back).
        status = try? engine.status()
        return found
    }

    /// A long sync with the server started, moved or ended. Only the status
    /// is read again: lists reload on their own schedule while it runs, and
    /// once more when it ends.
    private func syncProgressed() {
        guard let engine else { return }
        let wasSyncing = status?.sync != nil
        status = try? engine.status()
        if wasSyncing, status?.sync == nil {
            reloadSoon()
        }
    }

    /// Server mode with the server unreachable: search covers only what is
    /// on this Mac, and changes wait to upload.
    var serverOffline: Bool {
        status?.mode == .server && status?.serverOnline == false
    }

    // MARK: Content

    /// Languages a code block can be highlighted as, for its menu.
    @ObservationIgnored lazy var codeLanguages: [String] = engine?.highlightLanguages() ?? []

    func document(_ id: String) async -> DocumentView? {
        guard let engine else { return nil }
        return try? await engine.document(itemId: id)
    }

    func loadDocument(_ id: String) async -> DocumentLoad {
        guard let engine else { return .missing }
        do {
            if let doc = try await engine.document(itemId: id) {
                return .loaded(doc)
            }
            return .missing
        } catch EddyError.UpgradeRequired(message: let message) {
            return .upgradeRequired(message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    func leadImage(_ id: String) async -> String? {
        if let cached = leadImages[id] { return cached }
        let generation = profileGeneration
        let src = await document(id)?.blocks.lazy.compactMap { block -> String? in
            if case let .image(src, _, _, _, _) = block.kind { return src }
            return nil
        }.first
        guard generation == profileGeneration else { return nil }
        leadImages[id] = src
        return src
    }

    /// The most pixels along an image's longer side that the reader shows.
    nonisolated static let readerPixels = 2400

    /// `maxPixelSize` bounds the longer side of the decoded picture; a grid
    /// of thumbnails asks for no more than its tiles show. `page` is the
    /// address of the article the picture is in, for hosts that only serve
    /// pictures to their own pages.
    func image(_ url: String, page: String? = nil, maxPixelSize: Int = AppModel.readerPixels) async -> NSImage? {
        let key = (maxPixelSize == Self.readerPixels ? url : "\(maxPixelSize):\(url)") as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let generation = profileGeneration
        guard let bytes = await imageData(url, page: page)?.bytes, !Task.isCancelled else { return nil }
        guard let image = await Task.detached(priority: .userInitiated, operation: { Self.decoded(bytes, maxPixelSize: maxPixelSize) }).value else { return nil }
        guard generation == profileGeneration else { return nil }
        let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
        imageCache.setObject(image, forKey: key, cost: pixels * 4)
        return image
    }

    private static let imageLog = Logger(subsystem: EddyPaths.keychainService, category: "images")

    /// The picture's bytes from the core. One that can't be had is noted in
    /// the log, by host and reason: the reader shows only an empty frame.
    private func imageData(_ url: String, page: String?) async -> ImageData? {
        guard let engine else { return nil }
        do {
            return try await engine.image(url: url, page: page)
        } catch {
            let host = URL(string: url)?.host ?? "?"
            Self.imageLog.info("image from \(host, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Feed icons

    /// The icons of subscriptions' sites, as decided this session: `nil`
    /// inside for a site without one, or one that could not be asked.
    @ObservationIgnored private var feedIcons: [String: SiteIcon?] = [:]
    @ObservationIgnored private var feedIconsLoading: [String: Task<SiteIcon?, Never>] = [:]
    /// Goes up when sites that gave no icon are worth asking again; the
    /// icons on screen ask again when it does.
    private(set) var feedIconEpoch = 0

    /// A subscription's icon if it is in hand: what a row can show in its
    /// first frame, so that scrolling doesn't make icons blink.
    func cachedFeedIcon(_ sourceID: String) -> SiteIcon? {
        feedIcons[sourceID] ?? nil
    }

    /// The icon of a subscription's site. The core looks for it once and
    /// keeps it; every row of the same feed waits on the one request.
    func feedIcon(_ sourceID: String) async -> SiteIcon? {
        if let known = feedIcons[sourceID] { return known }
        if let loading = feedIconsLoading[sourceID] { return await loading.value }
        guard let engine else { return nil }
        let loading = Task<SiteIcon?, Never> {
            guard let found = try? await engine.feedIcon(sourceId: sourceID) else { return nil }
            let bytes = Data(found.bytes)
            return await Task.detached(priority: .utility) { Self.decodedIcon(bytes) }.value
        }
        feedIconsLoading[sourceID] = loading
        let image = await loading.value
        guard engine === self.engine else { return nil }
        feedIconsLoading[sourceID] = nil
        feedIcons[sourceID] = .some(image)
        return image
    }

    /// After a refresh that reached the network: the sites that gave no
    /// icon (the Mac may have been offline) are asked once more.
    private func retryMissingFeedIcons() {
        let missing = feedIcons.filter { $0.value == nil }.map(\.key)
        guard !missing.isEmpty else { return }
        for id in missing { feedIcons[id] = nil }
        feedIconEpoch += 1
    }

    /// An icon file often holds several sizes, smallest first: the largest
    /// is taken, at no more pixels than the largest place it is shown needs.
    private nonisolated static func decodedIcon(_ data: Data) -> SiteIcon? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) >= 1 else {
            // SVG, which ImageIO does not read.
            guard let image = NSImage(data: data), image.isValid else { return nil }
            image.size = NSSize(width: 128, height: 128)
            return SiteIcon(image: image, pixels: image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
        var best = 0, bestWidth = 0
        for index in 0 ..< CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            if width > bestWidth { (best, bestWidth) = (index, width) }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            // Enough for a cover's icon at twice its size; rows draw it down.
            kCGImageSourceThumbnailMaxPixelSize: 128,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, best, options as CFDictionary) else { return nil }
        return SiteIcon(image: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), pixels: image)
    }

    /// A picture that is decoded already, without waiting for it: what a
    /// view can show in its very first frame, so that one taking the place
    /// of another with the same picture doesn't blink.
    func cachedImage(_ url: String) -> NSImage? {
        imageCache.object(forKey: url as NSString)
    }

    /// A URL may have no extension (or point to a transcoded image).
    /// Inspect the response and its frames before flattening to a bitmap.
    func animatedImage(_ url: String, page: String?) async -> (image: NSImage, animated: Bool)? {
        guard let data = await imageData(url, page: page), !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { Self.viewerImage(data) }.value
    }

    nonisolated static func viewerImage(_ data: ImageData) -> (image: NSImage, animated: Bool)? {
        let mime = data.mime.lowercased().split(separator: ";").first
        let source = CGImageSourceCreateWithData(data.bytes as CFData, nil)
        if mime == "image/gif" || (source.map(CGImageSourceGetCount) ?? 0) > 1 {
            return NSImage(data: data.bytes).map { ($0, true) }
        }
        return decoded(data.bytes, maxPixelSize: 8192).map { ($0, false) }
    }

    /// Decodes off the main thread, at no more pixels than asked for:
    /// `NSImage(data:)` would decode a full-size photo on the main thread the
    /// first time it is drawn, in the middle of scrolling or a transition.
    /// The size in points stays the image's own, as `NSImage(data:)` gives.
    /// An animated GIF gives its first frame (`animatedImage` has them all);
    /// formats ImageIO can't read (SVG) go the old way.
    private nonisolated static func decoded(_ data: Data, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) >= 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return NSImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return NSImage(data: data) }
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        // Orientations 5 to 8 swap width and height.
        let size = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return NSImage(cgImage: cgImage, size: size)
    }

    // MARK: Actions

    func setStarred(_ item: ItemView, _ on: Bool) {
        Task { [engine] in
            try? await engine?.setStarred(itemId: item.id, starred: on)
            reloadSoon()
        }
    }

    /// Counts what a list would mark and asks; nothing to mark says so.
    func requestMarkAllRead(_ list: ArticleList) {
        let until = Int64(Date().timeIntervalSince1970 * 1000)
        let count = Int((try? engine?.unreadFeedCount(filter: list.filter, until: until)) ?? 0)
        guard count > 0 else {
            message = String(localized: "No unread subscription articles in “\(list.title)”.")
            return
        }
        pendingMarkAll = MarkAllRequest(list: list, count: count, until: until)
    }

    func markAllRead(_ request: MarkAllRequest) async {
        do {
            _ = try await engine?.markAllRead(filter: request.list.filter, until: request.until)
        } catch {
            report(error)
        }
        listsReset += 1
        reload()
    }

    /// Filtered lists start over after "Mark All as Read".
    var listsReset = 0

    /// The engine returns complete, immutable item snapshots on reload.
    /// Avoid recounting the library on every row during a Gallery scroll.
    @discardableResult
    func markRead(_ itemIDs: [String], whileScrolling: Bool = false) -> Bool {
        guard let engine, !itemIDs.isEmpty else { return false }
        do {
            try engine.markRead(itemIds: itemIDs)
        } catch {
            report(error)
            reloadSoon()
            return false
        }
        if whileScrolling { reloadSoon() } else { reload() }
        return true
    }

    /// Batch commands must include chapters beyond the contents list's UI limit.
    private func itemIDs(in entry: CollectionEntryView) -> [String] {
        guard let seriesID = entry.seriesId else { return [entry.id] }
        return items(.series(id: seriesID), limit: .max).map(\.id)
    }

    /// A book or series, all its chapters; a page or PDF itself.
    func markRead(entry: CollectionEntryView) {
        markRead(itemIDs(in: entry))
    }

    /// A shortcut can arrive between a progress report and the list refresh.
    func toggleRead(_ itemID: String) {
        guard let item = item(itemID) else { return }
        if item.isDone { markUnread([item.id]) } else { markRead([item.id]) }
    }

    /// The item the media viewer is showing, while it is up: what "Mark as
    /// Read" in the menu bar marks there.
    var viewedItemID: String?

    /// Back to unread and never started, on every device (and FreshRSS).
    func markUnread(_ itemIDs: [String]) {
        guard let engine, !itemIDs.isEmpty else { return }
        do {
            try engine.markUnread(itemIds: itemIDs)
            unreadMark = UnreadMark(items: Set(itemIDs))
        } catch {
            report(error)
        }
        reload()
    }

    /// The items marked unread last. A reader showing one of them forgets
    /// where it had been read to, so leaving doesn't save that place again.
    struct UnreadMark: Equatable {
        let items: Set<String>
        var token = UUID()
    }

    var unreadMark: UnreadMark?

    /// A book or series resets all its chapters; a page or PDF itself.
    func markUnread(entry: CollectionEntryView) {
        markUnread(itemIDs(in: entry))
    }

    /// `atEnd`: the end of the text is on screen, which finishes the item.
    /// Lists refresh when that happens, and whenever the position saved has
    /// moved on (the engine saves one every few seconds of reading), so the
    /// row being read shows how far it is.
    func recordProgress(_ itemID: String, hash: String, blockID: String, offset: Int, atEnd: Bool) {
        let before = item(itemID)
        _ = try? engine?.recordProgressVersioned(itemId: itemID, expectedHash: hash, blockId: blockID, offset: UInt32(max(0, offset)), atEnd: atEnd, force: false)
        refreshProgress(itemID, before: before)
    }

    func flushProgress(_ itemID: String, hash: String, blockID: String, offset: Int, atEnd: Bool) {
        _ = try? engine?.recordProgressVersioned(itemId: itemID, expectedHash: hash, blockId: blockID, offset: UInt32(max(0, offset)), atEnd: atEnd, force: true)
        reloadSoon()
    }

    func recordPage(_ itemID: String, page: Int, of count: Int, force: Bool = false) {
        let before = item(itemID)
        _ = try? engine?.recordPageProgress(itemId: itemID, page: UInt32(max(0, page)), pageCount: UInt32(max(0, count)), force: force)
        refreshProgress(itemID, before: before)
    }

    private func refreshProgress(_ itemID: String, before: ItemView?) {
        guard let before, let now = item(itemID), before != now else { return }
        reloadSoon()
    }

    func resume(_ itemID: String) -> ResumePointView? {
        try? engine?.resumePoint(itemId: itemID)
    }

    /// The original file of an imported PDF.
    func contentFile(_ itemID: String) async -> URL? {
        guard let path = try? await engine?.contentFile(itemId: itemID) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// The chapter an in-book link points to.
    func item(forLink url: URL) -> String? {
        (try? engine?.itemForLink(url: url.absoluteString)) ?? nil
    }

    /// First page of a PDF, for shelf covers.
    func pdfCover(_ itemID: String) async -> NSImage? {
        let key = "pdf:\(itemID)" as NSString
        if let cached = imageCache.object(forKey: key) { return cached }
        let generation = profileGeneration
        guard let url = await contentFile(itemID) else { return nil }
        let image = await Task.detached {
            PDFDocument(url: url)?.page(at: 0)?.thumbnail(of: CGSize(width: 300, height: 450), for: .cropBox)
        }.value
        guard generation == profileGeneration else { return nil }
        if let image { imageCache.setObject(image, forKey: key) }
        return image
    }

    /// Imports EPUB books and PDFs, then brings the last one into view;
    /// video files open the Video-to-Book preflight sheet.
    func importFiles(_ urls: [URL]) async {
        guard let engine, !urls.isEmpty else { return }
        var documents: [URL] = []
        for url in urls {
            if isVideoFile(path: url.path) {
                requestVideoConvert(source: url.path, title: url.deletingPathExtension().lastPathComponent)
            } else {
                documents.append(url)
            }
        }
        guard !documents.isEmpty else { return }
        busy = true
        defer { if engine === self.engine { busy = false } }
        var imported: [ImportResultView] = []
        for url in documents {
            guard engine === self.engine else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                imported.append(try await engine.importFile(path: url.path))
            } catch {
                guard engine === self.engine else { return }
                report(error, about: url.lastPathComponent)
            }
        }
        guard engine === self.engine else { return }
        reload()
        guard let last = imported.last else { return }
        if imported.count > 1 {
            message = "Imported \(imported.count) files"
        } else {
            message = last.existing ? "“\(last.title)” is already in your library" : "Imported “\(last.title)”"
        }
        currentItemID = last.itemId
        revealed = last.seriesId ?? last.itemId
    }

    func requestDelete(_ entry: CollectionEntryView) {
        pendingDeletion = entry
    }

    /// Deletes a collection entry on every device.
    func delete(_ entry: CollectionEntryView) async {
        guard let engine else { return }
        let selected = currentItemID
        let reading = self.entry(containing: selected)?.id == entry.id
        do {
            try await engine.deleteEntry(id: entry.id)
            guard engine === self.engine else { return }
            if reading, currentItemID == selected { currentItemID = nil }
            message = "Deleted “\(entry.title)”"
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
        reload()
    }

    /// `quiet` is for refreshes nobody asked for (the timer, coming back to
    /// the app): an unreachable server is then not worth a banner, the
    /// status in Settings and the sidebar says it.
    func refresh(quiet: Bool = false) async {
        guard let engine, !busy else { return }
        busy = true
        defer { if engine === self.engine { busy = false } }
        do {
            let s = try await engine.refresh()
            guard engine === self.engine else { return }
            if s.offline {
                if s.newItems > 0 {
                    message = "\(s.newItems) new articles from FreshRSS. The sync server is offline."
                } else if !quiet {
                    message = "The sync server is offline. Changes on this Mac sync when it is back."
                }
            } else if s.newItems > 0 {
                message = "\(s.newItems) new articles"
            }
            loadHistory()
            retryMissingFeedIcons()
            if !s.offline, status?.mode == .server {
                Task { await refreshServerCapability() }
            }
        } catch EddyError.Offline {
            guard engine === self.engine else { return }
            if !quiet {
                message = "The sync server is offline. Everything on this Mac still works and syncs when it is back."
            }
        } catch EddyError.NotConfigured {
            guard engine === self.engine else { return }
            message = "Connect FreshRSS or a sync server in Settings to load subscriptions."
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
        leadImages.removeAll()
        reload()
    }

    /// Walks older FreshRSS articles in the background, refreshing lists as
    /// each page arrives. The engine resumes where it stopped and returns at
    /// once when the history is complete.
    private func loadHistory() {
        guard let engine, !loadingHistory else { return }
        loadingHistory = true
        let generation = profileGeneration
        historyTask = Task { [self] in
            guard !Task.isCancelled else { return }
            let listener = HistoryProgress { [weak self] added in
                guard let self, generation == profileGeneration, loadingHistory else { return }
                historyAdded = added
                reloadSoon()
            }
            _ = try? await engine.backfillHistory(listener: listener)
            guard engine === self.engine else { return }
            loadingHistory = false
            historyAdded = 0
        }
    }

    func save(url: String) async {
        guard let engine, !url.isEmpty else { return }
        busy = true
        defer { if engine === self.engine { busy = false } }
        do {
            let item = try await engine.saveUrl(url: url)
            guard engine === self.engine else { return }
            notice = Notice(text: String(localized: "Saved “\(item.title)”"), kind: .saved(itemID: item.id))
            reload()
            if let proposal = try? engine.detectSeriesIn(itemId: item.id), proposal.chapters.count >= 4 {
                pendingSeries = proposal
            }
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
    }

    /// Subscribes to a feed, in a folder or in none. Throws what went wrong,
    /// for the sheet to say beside the address. The feed is listed at once;
    /// its articles come with the refresh started here.
    func addFeed(url: String, folder: String?) async throws {
        guard let engine else { throw EddyError.NotConfigured(message: "") }
        let added = try await engine.addFeed(url: url, folder: folder)
        guard engine === self.engine else { return }
        reload()
        notice = Notice(text: String(localized: "Subscribed to “\(added.title)”"), kind: .subscribed(sourceID: added.sourceId))
        Task { await refresh(quiet: true) }
    }

    /// A subscription waiting for the user to confirm unsubscribing.
    var pendingUnsubscribe: SourceView?

    /// Unsubscribes, after the user has confirmed. The feed's articles go
    /// with it, so one of them being read is closed, and a sidebar that
    /// had the feed chosen goes back to everything.
    func unsubscribe(_ feed: SourceView) async {
        guard let engine else { return }
        let selected = currentItemID
        let reading = selected.flatMap { item($0) }.map { $0.kind == .feed && $0.sourceId == feed.id } ?? false
        do {
            try await engine.removeFeed(sourceId: feed.id)
            guard engine === self.engine else { return }
            if reading, currentItemID == selected { currentItemID = nil }
            if threePaneSelection == .feed(feed.id) { chose(.smart(.all)) }
            message = String(localized: "Unsubscribed from “\(feed.title)”")
        } catch EddyError.Offline {
            guard engine === self.engine else { return }
            notice = Notice(text: String(localized: "The sync server is offline, and it is the one that unsubscribes. Try again when it is back."), kind: .error)
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
        reload()
    }

    /// Lists a subscription where the current mode lists them; the Gallery
    /// hands over to the three panes, as it does for a saved page.
    func show(feed sourceID: String) {
        let defaults = UserDefaults.standard
        switch defaults.string(forKey: "app.mode") {
        case AppMode.library.rawValue:
            navigation = PaletteRequest(value: .libraryFeed(sourceID: sourceID))
        case AppMode.gallery.rawValue:
            chose(.feed(sourceID))
            defaults.set(AppMode.threePane.rawValue, forKey: "app.mode")
        default:
            navigation = PaletteRequest(value: .threePane(.feed(sourceID)))
        }
    }

    /// A table of contents found in a page just saved, waiting for the user.
    var pendingSeries: SeriesProposalView?

    func createSeries(_ proposal: SeriesProposalView) {
        let seriesID = try? engine?.createSeries(title: proposal.title, tocUrl: proposal.tocUrl, chapters: proposal.chapters)
        pendingSeries = nil
        reload()
        if let seriesID { revealed = seriesID }
    }

    /// Offers a saved page's table of contents as a web series: from the
    /// stored copy, else from the live page.
    func convertToSeries(_ entry: CollectionEntryView) async {
        guard let engine, let url = entry.url else { return }
        busy = true
        defer { if engine === self.engine { busy = false } }
        var proposal = try? engine.detectSeriesIn(itemId: entry.id)
        if proposal == nil {
            do {
                proposal = try await engine.detectSeriesAt(url: url)
                guard engine === self.engine else { return }
            } catch {
                guard engine === self.engine else { return }
                report(error)
                return
            }
        }
        guard let proposal else {
            message = String(localized: "No table of contents found on this page.")
            return
        }
        // The page goes into the series only when the addresses match, and
        // the live page may have redirected.
        pendingSeries = SeriesProposalView(title: proposal.title, tocUrl: url, chapters: proposal.chapters)
    }

    /// Shows the article's full text or the feed's content; the page is
    /// fetched only the first time, and the choice stays with the article.
    func setFullText(_ id: String, _ on: Bool) async -> Bool {
        do {
            guard let engine else { return false }
            _ = try await engine.setFullText(itemId: id, on: on)
            guard engine === self.engine else { return false }
            leadImages[id] = nil
            reload()
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Applies the full-text and AI rules to an item being opened: the full
    /// text they fetched, and what they ask to show.
    func applyRules(_ id: String, shown: String?) async -> RulesOnOpenView? {
        guard let engine, let applied = try? await engine.applyReaderRules(itemId: id, shown: shown), engine === self.engine else { return nil }
        if applied.document != nil {
            leadImages[id] = nil
            reloadSoon()
        }
        return applied
    }

    func fullTextOnOpen(_ id: String) -> Bool {
        (try? engine?.fullTextOnOpen(itemId: id)) ?? false
    }

    private var captureImport: Task<Void, Never>?

    /// One import at a time: the spool watcher and a "Show" from the
    /// browser can both ask, and two at once would save a page twice.
    func importCaptures() async {
        guard let engine else { return }
        let previous = captureImport
        let run = Task {
            await previous?.value
            guard !Task.isCancelled, engine === self.engine else { return }
            if let n = try? await engine.importCaptures(), n > 0, engine === self.engine {
                message = n == 1 ? "Imported 1 page from the browser" : "Imported \(n) pages from the browser"
                reload()
            }
        }
        captureImport = run
        await run.value
    }

    /// Opens an item where it lives: a saved page in its collection, an
    /// article in its subscription. The Gallery has no place for a saved
    /// page, so it hands over to the three panes.
    func reveal(itemID id: String) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "app.mode") == AppMode.gallery.rawValue {
            defaults.set(AppMode.threePane.rawValue, forKey: "app.mode")
        }
        revealedItem = PaletteRequest(value: id)
    }

    /// `eddy://show?url=…`, from the browser extension: the page saved from
    /// that address, once anything still waiting in the spool is in.
    /// `eddy://add-feed?url=…&title=…` opens the Add Feed sheet on a feed the
    /// extension found; nothing is subscribed to until it is confirmed there.
    func open(_ link: URL) async {
        guard link.scheme == "eddy" else { return }
        let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        if link.host() == "add-feed" {
            guard let feed = value("url"), let scheme = URL(string: feed)?.scheme?.lowercased(),
                  ["http", "https"].contains(scheme) else { return }
            AppDelegate.comeForward()
            addingFeed = AddFeedRequest(url: feed, title: value("title"))
            return
        }
        guard link.host() == "show", let page = value("url") else { return }
        AppDelegate.comeForward()
        let generation = profileGeneration
        await importCaptures()
        guard generation == profileGeneration else { return }
        if let id = (try? engine?.savedItemForUrl(url: page)) ?? nil {
            reveal(itemID: id)
        } else {
            message = String(localized: "That page isn’t in Eddy yet.")
        }
    }

    // MARK: Gallery

    /// Media resolved so far, shared by the Gallery, its viewer and the
    /// reader's media pane, so an item resolved in one shows at once in
    /// the others.
    @ObservationIgnored lazy var media = GalleryMedia(model: self)

    /// Subscriptions in the Gallery, on their own or through their folder.
    var galleryFeeds: [SourceView] {
        feeds.filter { $0.gallery || $0.category.map(galleryFolders.contains) == true }
    }

    func inGallery(folder: String) -> Bool { galleryFolders.contains(folder) }

    /// Whether the item belongs in the Gallery, as the engine decides it:
    /// an article of a subscription shown there, or a saved media link.
    func inGallery(_ item: ItemView) -> Bool {
        switch item.kind {
        case .saved: item.seriesId == nil && item.url.map(isMediaUrl(url:)) == true
        case .feed: item.sourceId.map { id in galleryFeeds.contains { $0.id == id } } == true
        case .chapter: false
        }
    }

    func setGallery(folder: String, _ shown: Bool) {
        do { try engine?.setFolderGallery(name: folder, shown: shown) } catch { report(error) }
        reload()
    }

    /// Bumped whenever full-text rules change so an open reader can apply them
    /// right away to the article on screen.
    var fullTextRulesVersion = 0
    private(set) var fullTextRulesSourceID: String?
    private(set) var translationRulesVersion = 0
    private(set) var translationRulesSourceID: String?
    private var aiSnapshot: AiSettingsSnapshotView?

    /// A sync can change a rule or move the open article's subscription to
    /// another folder. Ignore ordinary list updates, including unread counts.
    private func checkReadingRules(_ overview: Overview) {
        let old = aiSnapshot
        if let next = overview.aiSettings, next != old { aiSnapshot = next }
        guard let itemID = currentItemID else { return }
        if old == aiSnapshot, sources.elementsEqual(overview.sources, by: {
            $0.id == $1.id && $0.fullText == $1.fullText && $0.category == $1.category
        }) { return }

        let sourceID = item(itemID)?.sourceId
        let oldFeed = sources.first { $0.id == sourceID }
        let newFeed = overview.sources.first { $0.id == sourceID }
        if let oldFeed, let newFeed, oldFeed.fullText != newFeed.fullText {
            fullTextRulesSourceID = sourceID
            fullTextRulesVersion += 1
        }

        // A cache change only reads stored results. It must not also
        // launch rule-driven work for this open document.
        guard let previous = old?.settings, let next = aiSnapshot?.settings,
              previous.targetLanguage == next.targetLanguage, previous.glossary == next.glossary,
              (status?.mode == .server) == (overview.status?.mode == .server) else { return }
        func matching(_ settings: AiSettingsView, _ feed: SourceView?) -> Set<AutoRuleView> {
            Set(settings.rules.filter { $0.action == .translate && $0.scope.matches(sourceID: sourceID, category: feed?.category) })
        }
        let oldRules = matching(previous, oldFeed)
        let newRules = matching(next, newFeed)
        guard !oldRules.isEmpty || !newRules.isEmpty else { return }
        if oldRules != newRules || previous.translationProvider != next.translationProvider ||
            previous.localTranslationEnabled != next.localTranslationEnabled ||
            previous.translationDailyLimit != next.translationDailyLimit || old?.hasTranslationKey != aiSnapshot?.hasTranslationKey {
            translationRulesSourceID = sourceID
            translationRulesVersion += 1
        }
    }

    /// Gives the subscription its own full-text mode (a rule at the top),
    /// or `nil` to leave it to the other rules.
    func setFullText(source: SourceView, _ mode: FullTextModeView?) {
        do {
            try engine?.setSourceFullTextRule(sourceId: source.id, mode: mode)
            notifyFullTextRulesChanged(sourceID: source.id)
        } catch { report(error) }
    }

    /// Called after full-text rules are edited in Settings so open readers and
    /// sidebars reflect the change right away.
    func notifyFullTextRulesChanged(sourceID: String? = nil) {
        let priorVersion = fullTextRulesVersion
        reload()
        // The reload already notified the reader if the effective mode
        // changed. Keep explicit local changes observable in other cases.
        if fullTextRulesVersion == priorVersion {
            fullTextRulesSourceID = sourceID
            fullTextRulesVersion += 1
        }
    }

    func setGallery(source: SourceView, _ shown: Bool) {
        do { try engine?.setSourceGallery(sourceId: source.id, shown: shown) } catch { report(error) }
        reload()
    }

    /// Off the main thread: the engine reads each item's media, and its
    /// article when that has no thumbnail yet.
    func galleryItems(_ scope: GalleryScopeView, unreadOnly: Bool, offset: Int, limit: Int = 200) async -> [GalleryEntryView] {
        guard let engine else { return [] }
        return await Task.detached(priority: .userInitiated) {
            (try? engine.galleryItems(scope: scope, unreadOnly: unreadOnly, limit: UInt32(limit), offset: UInt32(offset))) ?? []
        }.value
    }

    /// The Gallery's grid is moving. Lists reload once it comes to rest:
    /// reloading under it holds the scroll up.
    @ObservationIgnored var galleryScrolling = false

    /// Unread items in a part of the Gallery.
    func galleryUnread(_ scope: GalleryScopeView) -> Int {
        _ = revision
        return Int((try? engine?.galleryCount(scope: scope, unreadOnly: true)) ?? 0)
    }

    func resolveMedia(_ itemID: String, force: Bool = false) async -> MediaSetView? {
        try? await engine?.resolveMedia(itemId: itemID, force: force)
    }

    /// Opens the viewer on an item whose link is media.
    func play(_ item: ItemView) {
        mediaRequest = MediaRequest(entry: GalleryEntryView(item: item, media: nil, thumbnail: nil))
    }

    func showPictures(_ pictures: [ArticlePicture], at index: Int, in item: ItemView) {
        guard pictures.indices.contains(index) else { return }
        let images = pictures.map {
            MediaItemView(kind: .image, src: $0.url, poster: nil, width: nil, height: nil,
                          duration: nil, hasAudio: false, provider: nil)
        }
        mediaRequest = MediaRequest(
            entry: GalleryEntryView(item: item, media: nil, thumbnail: pictures[index].url),
            selection: MediaSetView(status: .ready, items: images, thumbnail: pictures[index].url),
            initialPage: index, refererPage: item.url, captions: pictures.map(\.caption)
        )
    }

    /// Opens the viewer on one video of an article (an `eddy-media:` link).
    func play(link: URL, in item: ItemView) {
        let query = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in query.first { $0.name == name }?.value }
        guard let src = value("src") else { return }
        let kind: MediaTypeView = value("kind") == "embed" ? .embed : .video
        let video = MediaItemView(kind: kind, src: src, poster: value("poster"), width: nil, height: nil, duration: nil, hasAudio: true, provider: nil)
        let set = MediaSetView(status: .ready, items: [video], thumbnail: value("poster"))
        mediaRequest = MediaRequest(
            entry: GalleryEntryView(item: item, media: nil, thumbnail: value("poster")),
            selection: set
        )
    }

    /// After a thumbnail fails: drops the media the sites removed.
    func verifyMedia(_ itemID: String) async -> MediaSetView? {
        (try? await engine?.verifyMedia(itemId: itemID)) ?? nil
    }

    func prefetchMedia(_ itemIDs: [String]) {
        guard let engine, !itemIDs.isEmpty else { return }
        Task { await engine.prefetchMedia(itemIds: itemIDs) }
    }

    // MARK: AI

    struct TranslationCacheKey: Equatable {
        let language: String?
        let glossary: String?
        let paired: Bool
    }

    struct SummaryCacheKey: Equatable {
        let language: String?
        let paired: Bool
    }

    // These also change for articles without any matching automatic rule.
    var translationCacheKey: TranslationCacheKey {
        TranslationCacheKey(language: aiSnapshot?.settings.targetLanguage,
                            glossary: aiSnapshot?.settings.glossary, paired: status?.mode == .server)
    }

    var summaryCacheKey: SummaryCacheKey {
        SummaryCacheKey(language: aiSnapshot?.settings.summaryLanguage, paired: status?.mode == .server)
    }

    var translationConfigured: Bool {
        aiSnapshot?.settings.localTranslationEnabled == true && aiSnapshot?.hasTranslationKey == true && aiSnapshot?.settings.translationProvider != nil
    }

    /// Live pages never go through the server, even when paired.
    var localSummaryConfigured: Bool {
        aiSnapshot?.settings.localSummaryEnabled == true && aiSnapshot?.hasSummaryKey == true && aiSnapshot?.settings.summaryProvider != nil
    }

    var summaryConfigured: Bool {
        status?.mode == .server || localSummaryConfigured
    }

    /// Returns what is translated, and whether that is all of it: a
    /// cancelled translation returns once the batch in flight is done.
    func translate(_ id: String, force: Bool = false, automatic: Bool = false, server: Bool? = nil, acceptChange: Bool = false, onBatch: @escaping @MainActor ([String: String]) -> Void) async throws -> (segments: [String: String], complete: Bool) {
        guard let engine else { return ([:], false) }
        let result = try await engine.translateRouted(itemId: id, force: force, automatic: automatic, server: server, acceptChange: acceptChange, listener: BatchListener(onBatch))
        return (result.segments, result.complete)
    }

    /// Splits rich prose (such as an AI summary) into inline runs and
    /// standalone display formulas (`$$…$$`, `\[…\]`).
    func richTextParts(_ text: String) -> [TextPartView] {
        engine?.richTextParts(text: text)
            ?? [.inline(runs: [RunView(text: text, style: 0, link: nil, math: false, image: nil)])]
    }

    func cancelTranslation(_ id: String) {
        engine?.cancelTranslation(itemId: id)
    }

    @ObservationIgnored private var translatingPages: Set<String> = []

    /// Translates text that isn't stored content (a web page's paragraphs);
    /// nothing is kept. `key` is for `cancelTranslation`.
    func translateText(_ key: String, _ segments: [SegmentView], onBatch: @escaping @MainActor ([String: String]) -> Void) async throws -> [String: String] {
        guard let engine else { return [:] }
        translatingPages.insert(key)
        defer { if engine === self.engine { translatingPages.remove(key) } }
        return try await engine.translateText(key: key, segments: segments, listener: BatchListener(onBatch))
    }

    /// The block being read; a running translation continues from there.
    func setTranslationFocus(_ id: String, blockID: String) {
        engine?.setTranslationFocus(itemId: id, blockId: blockID)
    }

    /// The stored translation, or the part of one that was stopped.
    func cachedTranslation(_ id: String, hash: String?) -> (segments: [String: String], complete: Bool) {
        guard let hash, let cached = try? engine?.cachedTranslation(itemId: id),
              cached.contentHash == hash, cached.targetLanguage == translationCacheKey.language
        else { return ([:], false) }
        return (cached.segments, cached.complete)
    }

    // MARK: Lifecycle

    private func observeActivation() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.becameActive() }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engine?.stopLiveSync() }
        }
        // So the command line finds nobody here rather than a dead socket.
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine?.stopControlServer() }
        }
    }

    private func becameActive() {
        guard let engine, let status else { return }
        if status.mode == .server {
            Task {
                guard engine === self.engine else { return }
                await engine.startLiveSync()
                guard engine === self.engine else { engine.stopLiveSync(); return }
                await refreshServerCapability()
            }
        }
        Task { await refreshVideoJobs(initial: false) }
        let stale = status.lastRefresh.map { Date().timeIntervalSince1970 * 1000 - Double($0) > 10 * 60 * 1000 } ?? true
        if status.mode != .unconfigured, stale { Task { await refresh(quiet: true) } }
    }

    // MARK: Video-to-Book Jobs

    var activeVideoJobsCount: Int {
        videoJobs.filter { $0.status == "queued" || $0.status == "running" }.count
    }

    func requestVideoConvert(source: String = "", title: String? = nil) {
        videoConversions.append(VideoConvertRequest(source: source, suggestedTitle: title))
        presentNextVideo()
    }

    private func presentNextVideo() {
        guard pendingVideoConvert == nil, !videoConversions.isEmpty else { return }
        pendingVideoConvert = videoConversions.removeFirst()
    }

    func updateServerSchema(from server: ServerStatusView?) {
        serverSchemaMismatch = ServerSchemaMismatch(server: server)
        if let server { syncServerMetadata(server.url) }
    }

    func refreshServerCapability() async {
        guard let engine, status?.mode == .server else {
            serverVideoCapable = false
            serverVideoStatus = nil
            serverAdminURL = nil
            serverSchemaMismatch = nil
            return
        }
        let srvStatus = try? await engine.serverStatus()
        guard engine === self.engine, status?.mode == .server else { return }
        updateServerSchema(from: srvStatus)
        if let base = srvStatus?.url.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
            serverAdminURL = URL(string: "\(trimmed)/admin")
        } else {
            serverAdminURL = nil
        }
        let videoStatus = try? await engine.serverVideoStatus()
        guard engine === self.engine, status?.mode == .server else { return }
        if let videoStatus {
            serverVideoStatus = videoStatus
            serverVideoCapable = videoStatus.capable
        } else {
            serverVideoStatus = nil
            serverVideoCapable = srvStatus?.videoCapable ?? false
        }
    }

    func scheduleVideoJobsRefresh() {
        guard videoJobsRefreshTask == nil else { return }
        videoJobsRefreshTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            videoJobsRefreshTask = nil
            await refreshVideoJobs(initial: false)
        }
    }

    var hasUnseenVideoJobs: Bool { videoHistory.hasUnseen(in: videoJobs) }

    func markVideoJobsViewed() {
        videoHistory.markSeen(videoJobs)
    }

    func refreshVideoJobs(initial: Bool) async {
        guard let engine else { return }
        // Activation and listener callbacks must not invalidate the launch
        // request. Replay one refresh after it, including changes mid-fetch.
        if !videoJobsSeeded && !initial && videoSeedPending {
            refreshAfterSeed = true
            return
        }
        let baseline = videoJobsSeeded ? nil : Int64(Date().timeIntervalSince1970 * 1000)
        videoSeedPending = !videoJobsSeeded
        videoJobsGeneration += 1
        let generation = videoJobsGeneration
        let result = try? await engine.videoJobs()
        guard generation == videoJobsGeneration else { return }
        videoSeedPending = false
        if refreshAfterSeed {
            refreshAfterSeed = false
            scheduleVideoJobsRefresh()
        }
        // On failure the next request is still a silent baseline.
        guard let latest = result else { return }
        videoJobsSeeded = true
        for job in latest where job.status == "queued" || job.status == "running" {
            if activeVideoIDs.insert(job.id).inserted { videoHistory.forget(job.id) }
        }
        let finished = videoHistory.acknowledge(latest, active: activeVideoIDs, baseline: baseline)
        for job in latest where job.status != "queued" && job.status != "running" {
            activeVideoIDs.remove(job.id)
        }
        videoJobs = latest
        guard let done = finished.max(by: { $0.updatedAt < $1.updatedAt }) else { return }
        if finished.contains(where: { $0.target == .server }) {
            _ = try? await engine.refresh()
            guard engine === self.engine else { return }
        }
        reload()
        if let itemID = done.resultItemId {
            notice = Notice(text: String(localized: "Converted “\(done.title)”"), kind: .saved(itemID: itemID))
        } else {
            message = String(localized: "Converted “\(done.title)”")
        }
    }

    func startVideoJob(_ request: StartVideoJobRequestView) async {
        guard let engine else { return }
        do {
            _ = try await engine.startVideoJob(request: request)
            guard engine === self.engine else { return }
            await refreshVideoJobs(initial: false)
            guard engine === self.engine else { return }
            showingVideoJobs = true
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
    }

    func retryVideoJob(_ job: VideoJobView, from stage: VideoRetryStageView = .resume) async {
        guard let engine else { return }
        do {
            _ = try await engine.retryVideoJob(id: job.id, target: job.target, fromStage: stage)
            guard engine === self.engine else { return }
            videoHistory.forget(job.id)
            await refreshVideoJobs(initial: false)
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
    }

    func cancelVideoJob(_ job: VideoJobView) async {
        guard let engine else { return }
        do {
            _ = try await engine.cancelVideoJob(id: job.id, target: job.target)
            guard engine === self.engine else { return }
            await refreshVideoJobs(initial: false)
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
    }

    func dismissVideoJob(_ job: VideoJobView) async {
        guard let engine else { return }
        do {
            try await engine.dismissVideoJob(id: job.id, target: job.target)
            guard engine === self.engine else { return }
            activeVideoIDs.remove(job.id)
            videoHistory.forget(job.id)
            await refreshVideoJobs(initial: false)
        } catch {
            guard engine === self.engine else { return }
            report(error)
        }
    }
}

/// Forwards background video job updates to the main actor.
final class VideoJobBridge: VideoJobListener, @unchecked Sendable {
    private let handler: @MainActor () -> Void

    init(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    func onChange() {
        let handler = handler
        Task { @MainActor in handler() }
    }
}

/// Forwards "a background sync changed something" and "a long sync moved"
/// to the main actor.
final class SyncBridge: SyncListener, @unchecked Sendable {
    private let change: @MainActor () -> Void
    private let progress: @MainActor () -> Void

    init(change: @escaping @MainActor () -> Void, progress: @escaping @MainActor () -> Void) {
        self.change = change
        self.progress = progress
    }

    func onChange() {
        let change = change
        Task { @MainActor in change() }
    }

    func onProgress() {
        let progress = progress
        Task { @MainActor in progress() }
    }
}

extension SyncProgressView {
    /// 0...1, or nil when the server does not say how much there is.
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }

    /// The full sentence, for Settings.
    var detail: String {
        let count = total.map { "\(done.formatted()) of \($0.formatted())" } ?? done.formatted()
        switch phase {
        case .uploading: return "Uploading… \(count) changes"
        case .downloading: return "Downloading… \(count) changes"
        case .fetchingContent: return "Fetching articles for offline reading… \(count)"
        }
    }

    /// One short line, for the sidebar.
    var summary: String {
        let percent = fraction.map { " \(Int(($0 * 100).rounded(.down)))%" } ?? ""
        switch phase {
        case .uploading: return "Uploading…\(percent)"
        case .downloading: return "Syncing…\(percent)"
        case .fetchingContent: return "Fetching articles…\(percent)"
        }
    }
}

/// Forwards history progress to the main actor.
final class HistoryProgress: HistoryListener, @unchecked Sendable {
    private let handler: @MainActor (Int) -> Void

    init(_ handler: @escaping @MainActor (Int) -> Void) {
        self.handler = handler
    }

    func onProgress(added: UInt32) {
        let handler = handler
        Task { @MainActor in handler(Int(added)) }
    }
}

/// Forwards translation batches to the main actor.
final class BatchListener: TranslationListener, @unchecked Sendable {
    private let handler: @MainActor ([String: String]) -> Void

    init(_ handler: @escaping @MainActor ([String: String]) -> Void) {
        self.handler = handler
    }

    func onBatch(segments: [String: String]) {
        let handler = handler
        Task { @MainActor in handler(segments) }
    }
}
