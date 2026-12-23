import AVKit
import EddyKit
import SwiftUI
import WebKit

/// Shows media over the whole window, one item at a time: pictures that
/// zoom, GIFs that move, videos that play (muted and looping until
/// unmuted), YouTube and Vimeo in their own players.
///
/// Scrolling up and down (in the system's direction, so with natural
/// scrolling the next item comes up from below) and Up and Down step
/// between items. Scrolling sideways and Left and Right go through the
/// pictures of an item, which also show as a strip of thumbnails, or seek
/// in a video.
///
/// The item on screen is named by ID: `entries` may grow underneath the
/// viewer, and items found to have no media stay in it and are stepped
/// over, so the one being looked at never changes by itself.
struct MediaViewer: View {
    @Environment(AppModel.self) private var model
    let entries: [GalleryEntryView]
    @Binding var current: String
    let media: GalleryMedia
    let request: MediaRequest?
    let close: () -> Void

    init(entries: [GalleryEntryView], current: Binding<String>, media: GalleryMedia,
         request: MediaRequest? = nil, close: @escaping () -> Void) {
        self.entries = entries
        self._current = current
        self.media = media
        self.request = request
        self.close = close
        self._playback = State(initialValue: MediaPlayback(page: request?.initialPage ?? 0))
    }

    @AppStorage("viewer.muted") private var muted = true
    @State private var playback: MediaPlayback
    @State private var scroll = ViewerScroll()
    /// How far the items are dragged up (negative) or down.
    @State private var dragOffset: CGFloat = 0
    @State private var stageHeight: CGFloat = 600
    @State private var stageWidth: CGFloat = 800
    /// An item is sliding into place; drags and steps wait.
    @State private var sliding = false
    /// How far an item's pictures are dragged left (negative) or right.
    @State private var pageOffset: CGFloat = 0
    /// A picture is sliding into place.
    @State private var turning = false
    @State private var motionGeneration = 0
    @FocusState private var focused: Bool

    /// Seconds a Left or Right press moves a video.
    private static let seekStep = 5.0

    /// Room for the bar over the stage and, under an item with several
    /// pictures, the strip of them.
    fileprivate static func insets(pictures: Int) -> EdgeInsets {
        EdgeInsets(top: Theme.strip, leading: 0, bottom: pictures > 1 ? 96 : Theme.strip, trailing: 0)
    }

    private var index: Int { entries.firstIndex { $0.id == current } ?? 0 }
    private var entry: GalleryEntryView { entries[index] }
    private var items: [MediaItemView] { (request?.selection ?? media.set(for: entry))?.items ?? [] }
    private var refererPage: String? { request?.refererPage ?? entry.item.url }
    private var caption: String? {
        guard let captions = request?.captions, captions.indices.contains(playback.page),
              !captions[playback.page].isEmpty else { return nil }
        return captions[playback.page]
    }
    private var stageInsets: EdgeInsets {
        var insets = Self.insets(pictures: items.count)
        if caption != nil { insets.bottom += items.count > 1 ? 64 : 20 }
        return insets
    }
    private var currentItem: MediaItemView? { items.indices.contains(playback.page) ? items[playback.page] : nil }
    private var starred: Bool { model.item(entry.item.id)?.starred ?? entry.item.starred }
    private var scrubs: Bool { items.count <= 1 && currentItem?.kind == .video }

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()
            ZStack {
                // The items before and after wait just out of view and come
                // in with the drag, or with a key: always there, so that one
                // asked for by a key has a place to slide in from.
                if let before = neighbor(-1) { NeighborPreview(entry: entries[before], media: media).offset(y: dragOffset - stageHeight) }
                if let after = neighbor(1) { NeighborPreview(entry: entries[after], media: media).offset(y: dragOffset + stageHeight) }
                // In an item with several pictures, the ones before and
                // after wait to its sides the same way.
                let insets = stageInsets
                if items.count > 1 {
                    if items.indices.contains(playback.page - 1) {
                        PicturePreview(item: items[playback.page - 1], insets: insets, refererPage: refererPage).offset(x: pageOffset - stageWidth, y: dragOffset)
                    }
                    if items.indices.contains(playback.page + 1) {
                        PicturePreview(item: items[playback.page + 1], insets: insets, refererPage: refererPage).offset(x: pageOffset + stageWidth, y: dragOffset)
                    }
                }
                MediaStage(entry: entry, media: media, playback: playback, muted: $muted, insets: insets, request: request)
                    .offset(x: pageOffset, y: dragOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                stageHeight = max($0.height, 1)
                stageWidth = max($0.width, 1)
            }
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) {
            VStack(spacing: 0) {
                if let caption {
                    Text(caption).font(Theme.body).foregroundStyle(.white)
                        .multilineTextAlignment(.center).lineLimit(3)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
                        .padding(.horizontal, 36).padding(.bottom, 6)
                        .help(caption)
                }
                if items.count > 1 {
                    MediaStrip(items: items, page: Binding(get: { playback.page }, set: { page in
                        guard items.indices.contains(page) else { return }
                        cancelMotion()
                        playback.page = page
                    }), refererPage: refererPage)
                    .background(.black.opacity(0.4))
                }
            }
        }
        .overlay(alignment: .trailing) { if entries.count > 1 { itemButtons } }
        .overlay(alignment: .leading) { if items.count > 1, items.indices.contains(playback.page - 1) { MediaPageButton(by: -1, turn: turn) } }
        .overlay(alignment: .trailing) { if items.count > 1, items.indices.contains(playback.page + 1) { MediaPageButton(by: 1, turn: turn).padding(.trailing, entries.count > 1 ? 52 : 0) } }
        .background(WindowReader { scroll.window = $0 })
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            configureScroll()
            scroll.start()
        }
        .onDisappear {
            cancelMotion()
            scroll.stop()
            model.viewedItemID = nil
        }
        .onChange(of: entry.item.id, initial: true) { _, id in model.viewedItemID = id }
        .onKeyPress(.escape) { close(); return .handled }
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.leftArrow) { sideways(-1) }
        .onKeyPress(.rightArrow) { sideways(1) }
        .onKeyPress(.space) { playback.playing.toggle(); return .handled }
        .onKeyPress(characters: CharacterSet(charactersIn: "mMsS")) { press in
            if press.characters.lowercased() == "m" { muted.toggle() } else { toggleStar() }
            return .handled
        }
        .onChange(of: playback.scale) {
            if playback.scale > 1, dragOffset != 0 || pageOffset != 0 { cancelMotion() }
        }
        .onChange(of: scrubs) { configureScroll() }
        .onChange(of: entries.map(\.id)) { configureScroll() }
        // What the scroll does is worked out from the item showing: told
        // again when that changes, or a swipe would still start from the
        // item before and land back on this one.
        .onChange(of: current) {
            cancelMotion()
            playback.page = 0
            playback.zoom(to: 1)
            configureScroll()
        }
        .onChange(of: items.count) {
            if !items.indices.contains(playback.page) {
                cancelMotion()
                playback.page = 0
            }
        }
    }

    private func cancelMotion() {
        motionGeneration += 1
        sliding = false
        turning = false
        dragOffset = 0
        pageOffset = 0
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.item.title).lineLimit(1)
                if let source = entry.item.sourceTitle {
                    Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if currentItem?.kind == .image { zoomControls }
            if items.count > 1 || request?.isArticleAlbum == true {
                Text("\(playback.page + 1) / \(items.count)").monospacedDigit().foregroundStyle(Theme.text2).fixedSize()
            }
            if currentItem?.kind == .video {
                Button { muted.toggle() } label: { Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
                    .help(muted ? "Unmute (M)" : "Mute (M)")
            }
            Button(action: toggleStar) { Image(systemName: starred ? "star.fill" : "star") }
                .help(starred ? "Unstar (S)" : "Star (S)")
            if let url = entry.item.webURL {
                Button { NSWorkspace.shared.open(url) } label: { BrowserIcon() }
                    .help("Open in Browser")
                    .accessibilityLabel("Open in Browser")
            }
            Button(action: close) { Image(systemName: "xmark") }.help("Close (Esc)")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
        // Clear of the window's buttons, which sit over its leading end.
        .padding(.leading, WindowChrome.inset + WindowChrome.buttonsWidth)
        .padding(.trailing, 14)
        .frame(height: Theme.strip)
        .background(WindowTitleBar())
        .background(.black.opacity(0.4))
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            Button { playback.zoom(to: playback.scale / 1.25) } label: {
                Image(systemName: "minus").frame(width: 24, height: 28)
            }
            .disabled(playback.scale <= 1)
            .help("Zoom out (−)")
            Button { playback.zoom(to: 1) } label: {
                Text("\(Int((playback.scale * 100).rounded()))%").monospacedDigit().frame(width: 46)
            }
            .help("Fit to window (0)")
            Button { playback.zoom(to: playback.scale * 1.25) } label: {
                Image(systemName: "plus").frame(width: 24, height: 28)
            }
            .disabled(playback.scale >= 6)
            .help("Zoom in (+)")
        }
        .fixedSize()
        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    /// Previous and next item, one above the other.
    private var itemButtons: some View {
        VStack(spacing: 8) {
            Button { _ = step(-1) } label: { Image(systemName: "chevron.up").frame(width: 36, height: 36) }
                .disabled(neighbor(-1) == nil)
                .help("Previous (Up, or scroll up)")
            Button { _ = step(1) } label: { Image(systemName: "chevron.down").frame(width: 36, height: 36) }
                .disabled(neighbor(1) == nil)
                .help("Next (Down, or scroll down)")
        }
        .buttonStyle(.plain)
        .font(.title2)
        .foregroundStyle(.white.opacity(0.7))
        .padding(.trailing, 10)
    }

    /// The nearest item `by` steps away that still has media, if any.
    private func neighbor(_ by: Int) -> Int? {
        var i = index + by
        while entries.indices.contains(i) {
            if media.set(for: entries[i])?.status != .noMedia { return i }
            i += by
        }
        return nil
    }

    private func step(_ by: Int) -> KeyPress.Result {
        slide(by)
        return .handled
    }

    /// The items follow the fingers; past the ends they give a little.
    private func drag(_ travelled: CGFloat) {
        guard !sliding, !turning else { return }
        let toward = travelled < 0 ? 1 : -1
        dragOffset = neighbor(toward) != nil ? travelled : travelled * 0.25
    }

    /// Lets go: on to the neighbor when dragged far or flicked, else back.
    /// `speed` is in points per second.
    private func release(_ travelled: CGFloat, speed: CGFloat) {
        guard !sliding else { return }
        let far = abs(travelled) > stageHeight * 0.15
        let flicked = abs(speed) > 600 && abs(travelled) > 30
        if far || flicked {
            slide(travelled < 0 ? 1 : -1)
        } else {
            withAnimation(.spring(duration: 0.3)) { dragOffset = 0 }
        }
    }

    /// The system started scrolling on by itself after the fingers left:
    /// that was a flick, whatever the speed at release looked like. Moves
    /// on if the release didn't already.
    private func momentum(_ travelled: CGFloat) {
        guard !sliding, abs(travelled) > 30 else { return }
        slide(travelled < 0 ? 1 : -1)
    }

    /// Slides the next (`by` 1) or previous item into place, from wherever
    /// a drag left things; at the ends the items spring back.
    private func slide(_ by: Int) {
        guard !sliding, !turning else { return }
        guard let target = neighbor(by) else {
            withAnimation(.spring(duration: 0.3)) { dragOffset = 0 }
            return
        }
        sliding = true
        motionGeneration += 1
        let generation = motionGeneration
        let source = current
        let id = entries[target].id
        withAnimation(.easeOut(duration: 0.22)) {
            dragOffset = by > 0 ? -stageHeight : stageHeight
        } completion: {
            guard generation == motionGeneration, source == current else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                playback.page = 0
                pageOffset = 0
                dragOffset = 0
                current = id
            }
            sliding = false
        }
    }

    /// Slides the next (`by` 1) or previous picture of the item into
    /// place, from wherever a drag left things; at the ends they spring
    /// back.
    private func turn(_ by: Int) {
        guard !turning, !sliding else { return }
        let target = playback.page + by
        guard items.indices.contains(target) else {
            withAnimation(.spring(duration: 0.3)) { pageOffset = 0 }
            return
        }
        turning = true
        motionGeneration += 1
        let generation = motionGeneration
        let source = current
        withAnimation(.easeOut(duration: 0.22)) {
            pageOffset = by > 0 ? -stageWidth : stageWidth
        } completion: {
            guard generation == motionGeneration, source == current else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                if items.indices.contains(target) { playback.page = target }
                pageOffset = 0
            }
            turning = false
        }
    }

    /// The pictures follow the fingers sideways; past the ends they give a
    /// little. A single picture stays where it is.
    private func dragPictures(_ travelled: CGFloat) {
        guard !turning, !sliding, items.count > 1 else { return }
        let toward = travelled < 0 ? 1 : -1
        pageOffset = items.indices.contains(playback.page + toward) ? travelled : travelled * 0.25
    }

    /// Lets go: on to the neighbor when dragged far or flicked, else back.
    private func releasePictures(_ travelled: CGFloat, speed: CGFloat) {
        guard !turning, items.count > 1 else { return }
        let far = abs(travelled) > stageWidth * 0.15
        let flicked = abs(speed) > 600 && abs(travelled) > 30
        if far || flicked {
            turn(travelled < 0 ? 1 : -1)
        } else {
            withAnimation(.spring(duration: 0.3)) { pageOffset = 0 }
        }
    }

    /// Left and Right: through the pictures of an item with several, else
    /// seeking a video. A single picture has nothing to its sides; Up and
    /// Down are what move between items.
    private func sideways(_ by: Int) -> KeyPress.Result {
        if items.count > 1 {
            turn(by)
        } else if currentItem?.kind == .video {
            playback.seek = playback.seek.by(Double(by) * Self.seekStep)
        }
        return .handled
    }

    /// The reader can reclaim AppKit focus behind the overlay. Handle viewer
    /// keys in its window before they reach the text view or the list.
    private func viewerKey(_ event: NSEvent) -> Bool {
        guard !model.overlayVisible, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if event.keyCode == 53 { close(); return true }
        guard currentItem?.kind == .image else { return false }
        switch event.specialKey {
        case .leftArrow: _ = sideways(-1)
        case .rightArrow: _ = sideways(1)
        default:
            switch event.characters {
            case "+", "=": playback.zoom(to: playback.scale * 1.25)
            case "-": playback.zoom(to: playback.scale / 1.25)
            case "0": playback.zoom(to: 1)
            default: return false
            }
        }
        return true
    }

    private func configureScroll() {
        scroll.onKey = viewerKey
        scroll.onZoom = { event in
            guard currentItem?.kind == .image else { return false }
            let wheel = !event.hasPreciseScrollingDeltas || (event.phase.isEmpty && event.momentumPhase.isEmpty)
            let dy = event.scrollingDeltaY
            if event.modifierFlags.contains(.control) || (wheel && abs(dy) >= abs(event.scrollingDeltaX)) {
                if event.momentumPhase.isEmpty, dy != 0 {
                    let delta = event.hasPreciseScrollingDeltas ? dy * 0.01 : dy * 0.15
                    playback.zoom(to: playback.scale * exp(min(0.4, max(-0.4, delta))))
                }
                return true
            }
            return playback.scale > 1
        }
        scroll.onVertical = { slide($0) }
        scroll.onDrag = { drag($0) }
        scroll.onRelease = { release($0, speed: $1) }
        scroll.onMomentum = { momentum($0) }
        scroll.onSideways = { turn($0) }
        scroll.onPictureDrag = { dragPictures($0) }
        scroll.onPictureRelease = { releasePictures($0, speed: $1) }
        scroll.onPictureMomentum = { travelled in
            // A flick, whatever the speed at release looked like.
            if !turning, items.count > 1, abs(travelled) > 30 { turn(travelled < 0 ? 1 : -1) }
        }
        scroll.onScrub = scrubs ? { playback.seek = playback.seek.by($0) } : nil
    }

    private func toggleStar() {
        model.setStarred(model.item(entry.item.id) ?? entry.item, !starred)
    }
}

/// What is going on with the item on screen: which of its pictures shows,
/// whether its video plays, a seek asked for. Shared by the stage and the
/// controls around it.
@Observable
@MainActor
final class MediaPlayback {
    var page: Int {
        didSet { if page != oldValue { scale = 1 } }
    }
    private(set) var scale: CGFloat = 1

    init(page: Int = 0) { self.page = page }

    func zoom(to value: CGFloat) { scale = min(6, max(1, value)) }

    var playing = true
    var seek = SeekRequest()
    var resolving = false

    func turn(_ by: Int, of count: Int) {
        let target = page + by
        if (0..<count).contains(target) { page = target }
    }
}

/// One item's media, as the full-window viewer and the reader's media pane
/// both show it: the picture or player, or why there is none. Resolves the
/// item's media when it isn't known yet.
struct MediaStage: View {
    @Environment(AppModel.self) private var model
    let entry: GalleryEntryView
    let media: GalleryMedia
    let playback: MediaPlayback
    @Binding var muted: Bool
    /// Room left for the controls laid over the stage.
    var insets = EdgeInsets()

    var request: MediaRequest?
    private var mediaSet: MediaSetView? { request?.selection ?? media.set(for: entry) }
    private var items: [MediaItemView] { mediaSet?.items ?? [] }
    private var current: MediaItemView? { items.indices.contains(playback.page) ? items[playback.page] : nil }

    var body: some View {
        @Bindable var playback = playback
        Group {
            if let current {
                MediaItemPlayer(item: current, muted: $muted, playing: $playback.playing, seek: playback.seek,
                                playback: playback, refererPage: request?.refererPage ?? entry.item.url)
                    .id("\(entry.id)#\(playback.page)")
                    .padding(insets)
            } else if playback.resolving || mediaSet == nil {
                ProgressView().controlSize(.large)
            } else if mediaSet?.status == .needsSignIn {
                message("lock", "This post is only shown to signed-in visitors.") {
                    Button("Sign In…") {
                        model.showSettings(.accounts)
                    }
                    Button("Try Again") { Task { await retry() } }
                }
            } else if mediaSet?.status == .failed {
                message("exclamationmark.triangle", "The site didn’t answer.") {
                    Button("Try Again") { Task { await retry() } }
                }
            } else {
                message("photo", "Nothing to show here.") { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: entry.id) {
            if request?.isArticleAlbum != true { model.markOpened(entry.item.id) }
            guard request?.selection == nil else { return }
            playback.page = 0
            playback.playing = true
            playback.resolving = false
            guard entry.media == nil || mediaSet?.status == .failed else { return }
            playback.resolving = true
            await media.resolve(entry.item.id)
            guard !Task.isCancelled else { return }
            playback.resolving = false
        }
    }

    private func message<Actions: View>(_ symbol: String, _ text: LocalizedStringKey, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
            Text(text).foregroundStyle(.secondary)
            HStack { actions() }
            if let url = entry.item.webURL {
                Link("Open in Browser", destination: url)
            }
        }
    }

    private func retry() async {
        playback.resolving = true
        await media.resolve(entry.item.id, force: true)
        playback.resolving = false
    }
}

/// The pictures of an item as a row of thumbnails; the one shown is
/// outlined, and clicking one shows it.
struct MediaStrip: View {
    let items: [MediaItemView]
    @Binding var page: Int
    var refererPage: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        StripThumbnail(item: item, selected: i == page, refererPage: refererPage)
                            .id(i)
                            .onTapGesture { page = i }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel(Text("Picture \(i + 1)"))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(minWidth: 0)
            }
            .frame(maxWidth: .infinity).frame(height: 84)
            .onChange(of: page, initial: true) { _, now in
                guard items.indices.contains(now) else { return }
                withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(now, anchor: .center) }
            }
        }
    }
}

/// A chevron at the side of the stage that turns to the previous (`by`
/// -1) or next picture.
struct MediaPageButton: View {
    let by: Int
    let turn: (Int) -> Void

    var body: some View {
        Button { turn(by) } label: {
            Image(systemName: by < 0 ? "chevron.left" : "chevron.right").font(.title).foregroundStyle(.white.opacity(0.7)).frame(width: 44, height: 88)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }
}

/// A relative seek for the video on screen; each new one gets a new token.
struct SeekRequest: Equatable {
    var seconds = 0.0
    var token = 0

    func by(_ seconds: Double) -> SeekRequest {
        SeekRequest(seconds: seconds, token: token + 1)
    }
}

/// Scrolling over the viewer. Up and down on a trackpad drags the items
/// (`onDrag` with the distance so far, in the direction content moves) and
/// `onRelease` decides where they land, like flicking through short
/// videos; the gesture's momentum is swallowed, so one flick is one item,
/// but its arrival is reported (`onMomentum`), since the system only sends
/// it after a flick. A mouse wheel steps a notch at a time. Sideways
/// scrolling steps through pictures, or scrubs a video.
@MainActor
final class ViewerScroll {
    weak var window: NSWindow?
    var onKey: ((NSEvent) -> Bool)?
    var onZoom: ((NSEvent) -> Bool)?
    var onDrag: (CGFloat) -> Void = { _ in }
    /// Distance travelled and the speed at the end, in points per second.
    var onRelease: (CGFloat, CGFloat) -> Void = { _, _ in }
    /// The system began scrolling on after the fingers left a vertical
    /// drag, with the distance it had travelled.
    var onMomentum: (CGFloat) -> Void = { _ in }
    /// A mouse wheel notch.
    var onVertical: (Int) -> Void = { _ in }
    var onSideways: (Int) -> Void = { _ in }
    /// A sideways drag on a trackpad, where it doesn't scrub: the distance
    /// so far, then the release with its speed, then momentum if the
    /// system sends any, as for a vertical drag.
    var onPictureDrag: (CGFloat) -> Void = { _ in }
    var onPictureRelease: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onPictureMomentum: (CGFloat) -> Void = { _ in }
    /// Seconds to seek by; set when sideways scrolling scrubs.
    var onScrub: ((Double) -> Void)?

    private var monitor: Any?
    private var travelled = CGSize.zero
    private var axis: Axis?
    /// A drag has begun, up and down or sideways, and not been released.
    private var dragging: Axis?
    /// Movement along the drag in the last moments, for the speed at release.
    private var recent: [(time: TimeInterval, delta: CGFloat)] = []
    private var lastWheelStep = Date.distantPast

    /// Points a trackpad gesture travels before it steps.
    private static let threshold: CGFloat = 40
    /// Video seconds per point of sideways travel.
    private static let scrubRate = 0.1
    /// How far back the speed at release looks.
    private static let speedWindow: TimeInterval = 0.1

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window else { return false }
                if event.type == .keyDown { return self.onKey?(event) == true }
                if self.onZoom?(event) == true {
                    self.axis = nil
                    self.dragging = nil
                    self.travelled = .zero
                    self.recent.removeAll()
                } else {
                    self.handle(event)
                }
                return true
            }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onKey = nil
        onZoom = nil
        // The callbacks close over the viewer, which owns this tracker.
        onDrag = { _ in }
        onRelease = { _, _ in }
        onMomentum = { _ in }
        onVertical = { _ in }
        onSideways = { _ in }
        onPictureDrag = { _ in }
        onPictureRelease = { _, _ in }
        onPictureMomentum = { _ in }
        onScrub = nil
    }

    private func handle(_ event: NSEvent) {
        if !event.momentumPhase.isEmpty {
            if event.momentumPhase.contains(.began), let was = axis {
                // The release has been reported; one momentum per gesture.
                axis = nil
                if was == .vertical { onMomentum(travelled.height) } else { onPictureMomentum(travelled.width) }
            }
            return
        }
        guard event.hasPreciseScrollingDeltas else {
            wheel(event)
            return
        }
        if event.phase.contains(.began) {
            // A new gesture before the last was let go of (its end was
            // lost): settle the last first, so nothing is left half-way.
            if dragging != nil { finishDrag() }
            travelled = .zero
            axis = nil
            recent = []
        }
        travelled.width += event.scrollingDeltaX
        travelled.height += event.scrollingDeltaY
        if axis == nil, max(abs(travelled.width), abs(travelled.height)) > 4 {
            axis = abs(travelled.width) > abs(travelled.height) ? .horizontal : .vertical
        }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        switch axis {
        case .vertical:
            dragging = .vertical
            if event.scrollingDeltaY != 0 {
                recent.append((event.timestamp, event.scrollingDeltaY))
                recent.removeAll { event.timestamp - $0.time > Self.speedWindow }
            }
            onDrag(travelled.height)
            if ended { finishDrag() }
        case .horizontal:
            if let onScrub {
                onScrub(-Double(event.scrollingDeltaX) * Self.scrubRate)
                if ended { axis = nil }
            } else {
                // The pictures follow the fingers and can be held part-way,
                // like the items up and down.
                dragging = .horizontal
                if event.scrollingDeltaX != 0 {
                    recent.append((event.timestamp, event.scrollingDeltaX))
                    recent.removeAll { event.timestamp - $0.time > Self.speedWindow }
                }
                onPictureDrag(travelled.width)
                if ended { finishDrag() }
            }
        case nil:
            break
        }
    }

    /// Reports the release of a drag with its speed: the distance
    /// of the last moments over the time they took.
    private func finishDrag() {
        let was = dragging
        dragging = nil
        var speed: CGFloat = 0
        if let first = recent.first, let last = recent.last, last.time > first.time {
            speed = recent.dropFirst().reduce(0) { $0 + $1.delta } / CGFloat(last.time - first.time)
        }
        if was == .horizontal { onPictureRelease(travelled.width, speed) } else { onRelease(travelled.height, speed) }
        // `axis` stays as it was until momentum arrives, or the next gesture.
    }

    private func wheel(_ event: NSEvent) {
        let (dx, dy) = (event.scrollingDeltaX, event.scrollingDeltaY)
        if abs(dx) > abs(dy), let onScrub {
            onScrub(-Double(dx) * 2)
            return
        }
        guard Date().timeIntervalSince(lastWheelStep) > 0.3, max(abs(dx), abs(dy)) > 0 else { return }
        lastWheelStep = Date()
        if abs(dy) >= abs(dx) {
            onVertical(dy < 0 ? 1 : -1)
        } else {
            onSideways(dx < 0 ? 1 : -1)
        }
    }
}

/// Hands the window a view is in to `found`.
private struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found(window)
        }
    }
}

/// The item above or below, as its picture, waiting to slide in. It works
/// out the item's media and decodes its picture ahead of time, so that the
/// stage has them the moment the item is the one shown: the picture is
/// then already where the stage draws it, and nothing blinks.
private struct NeighborPreview: View {
    @Environment(AppModel.self) private var model
    let entry: GalleryEntryView
    let media: GalleryMedia
    @State private var image: NSImage?

    private var mediaSet: MediaSetView? {
        return media.set(for: entry)
    }

    private var src: String? { mediaSet?.items.first?.preview ?? mediaSet?.thumbnail ?? entry.thumbnail }

    var body: some View {
        StillPicture(image: image ?? src.flatMap { model.cachedImage($0) })
            // Where the stage will draw it.
            .padding(MediaViewer.insets(pictures: mediaSet?.items.count ?? 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: entry.id) { await media.resolve(entry.item.id, known: entry.media) }
            .task(id: src) {
                if let src { image = await model.image(src, page: entry.item.url) }
            }
    }
}

/// The picture before or after the one shown in an item with several,
/// waiting to its side.
private struct PicturePreview: View {
    @Environment(AppModel.self) private var model
    let item: MediaItemView
    let insets: EdgeInsets
    let refererPage: String?
    @State private var image: NSImage?

    var body: some View {
        StillPicture(image: image ?? item.preview.flatMap { model.cachedImage($0) })
            .padding(insets)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: item.src) {
                if let src = item.preview { image = await model.image(src, page: refererPage) }
            }
    }
}

/// A picture fitted to the room it has, or nothing yet.
private struct StillPicture: View {
    let image: NSImage?

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Color.clear
        }
    }
}

/// One picture of an item in the viewer's strip.
private struct StripThumbnail: View {
    @Environment(AppModel.self) private var model
    let item: MediaItemView
    let selected: Bool
    let refererPage: String?
    @State private var image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(.white.opacity(0.08))
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFill() }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Color.white : .clear, lineWidth: 2)
            }
            .opacity(selected ? 1 : 0.6)
            .task(id: item.src) {
                if let src = item.preview { image = await model.image(src, page: refererPage, maxPixelSize: 160) }
            }
    }
}

extension MediaItemView {
    /// The picture that stands for it.
    var preview: String? { kind == .image ? src : poster }
}

/// One picture, video or embedded player.
struct MediaItemPlayer: View {
    @Environment(AppModel.self) private var model
    let item: MediaItemView
    @Binding var muted: Bool
    @Binding var playing: Bool
    var seek = SeekRequest()
    let playback: MediaPlayback
    let refererPage: String?
    /// The video has a frame to show.
    @State private var videoReady = false

    var body: some View {
        switch item.kind {
        case .image:
            ZoomableImage(src: item.src, refererPage: refererPage, playback: playback)
        case .video:
            if let url = URL(string: item.src) {
                VideoPlayerView(url: url, muted: muted, playing: playing, seek: seek) { videoReady = true }
                    // The player is black until it has a frame; its poster,
                    // which the item showed while it waited, stays till then.
                    .overlay {
                        if !videoReady, let poster = item.poster.flatMap({ model.cachedImage($0) }) {
                            Image(nsImage: poster).resizable().scaledToFit().allowsHitTesting(false)
                        }
                    }
            }
        case .embed:
            if let url = URL(string: item.src) {
                EmbedPlayerView(url: url)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .padding(.horizontal, 60)
            }
        }
    }
}

/// A picture that fits the window; pinch or double-click to zoom, drag to
/// look around. An animated GIF plays.
struct ZoomableImage: View {
    @Environment(AppModel.self) private var model
    let src: String
    let refererPage: String?
    let playback: MediaPlayback
    @State private var loaded: (image: NSImage, animated: Bool)?
    @State private var failed = false
    @State private var pinchStart: CGFloat?
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image = loaded?.image ?? model.cachedImage(src) {
                    picture(image, in: geometry.size)
                } else if failed {
                    Label("Image unavailable", systemImage: "photo")
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: src) {
            let result = await model.animatedImage(src, page: refererPage)
            guard !Task.isCancelled else { return }
            loaded = result
            failed = result == nil
        }
    }

    /// Pan only as far as the edge of the scaled, aspect-fitted image.
    static func limits(image: CGSize, viewport: CGSize, scale: CGFloat) -> CGSize {
        guard image.width > 0, image.height > 0, scale > 1 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height) * scale
        return CGSize(width: max(0, (image.width * fit - viewport.width) / 2),
                      height: max(0, (image.height * fit - viewport.height) / 2))
    }

    private func picture(_ image: NSImage, in viewport: CGSize) -> some View {
        let limit = Self.limits(image: image.size, viewport: viewport, scale: playback.scale)
        func clamped(_ point: CGSize) -> CGSize {
            CGSize(width: min(limit.width, max(-limit.width, point.width)),
                   height: min(limit.height, max(-limit.height, point.height)))
        }
        return ZStack {
            Color.clear
            if loaded?.animated == true {
                AnimatedImageView(image: image)
                    .allowsHitTesting(false)
                    .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
            } else {
                Image(nsImage: image).resizable().scaledToFit()
            }
        }
        .scaleEffect(playback.scale)
        .offset(clamped(offset))
        .frame(width: viewport.width, height: viewport.height)
        .contentShape(Rectangle())
        .onChange(of: limit) { offset = clamped(offset) }
        .gesture(MagnifyGesture()
            .onChanged { value in
                let start = pinchStart ?? playback.scale
                pinchStart = start
                playback.zoom(to: start * value.magnification)
            }
            .onEnded { _ in pinchStart = nil })
        .simultaneousGesture(DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard playback.scale > 1 else { return }
                let start = dragStart ?? offset
                dragStart = start
                offset = clamped(CGSize(width: start.width + value.translation.width,
                                        height: start.height + value.translation.height))
            }
            .onEnded { _ in dragStart = nil })
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.2)) {
                playback.zoom(to: playback.scale > 1 ? 1 : 2.5)
            }
        }
    }
}

/// Plays an animated image; SwiftUI's `Image` shows only its first frame.
private struct AnimatedImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = image
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

/// Plays a video file or HLS stream in a loop.
struct VideoPlayerView: NSViewRepresentable {
    let url: URL
    let muted: Bool
    let playing: Bool
    var seek = SeekRequest()
    /// The first frame is ready to show.
    var onReady: (() -> Void)?

    final class Coordinator {
        var looper: AVPlayerLooper?
        var seekToken = 0
        var ready: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let player = AVQueuePlayer()
        context.coordinator.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        context.coordinator.seekToken = seek.token
        player.isMuted = muted
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        let onReady = onReady
        context.coordinator.ready = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { view, _ in
            guard view.isReadyForDisplay else { return }
            DispatchQueue.main.async { onReady?() }
        }
        if playing { player.play() }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard let player = view.player else { return }
        player.isMuted = muted
        if playing, player.timeControlStatus == .paused { player.play() }
        if !playing, player.timeControlStatus != .paused { player.pause() }
        if seek.token != context.coordinator.seekToken {
            context.coordinator.seekToken = seek.token
            Self.seek(player, by: seek.seconds)
        }
    }

    /// Within the current loop of the clip.
    private static func seek(_ player: AVPlayer, by seconds: Double) {
        guard let item = player.currentItem else { return }
        let duration = item.duration.seconds
        var target = player.currentTime().seconds + seconds
        if duration.isFinite, duration > 0 { target = min(max(0, target), duration - 0.05) } else { target = max(0, target) }
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        view.player?.pause()
        coordinator.looper?.disableLooping()
        view.player = nil
    }
}

/// A third-party player page (YouTube, Vimeo). It is framed by a page of
/// Eddy's own so the player sees an embedding site, as it expects; the
/// default website data store carries the user's sign-ins.
struct EmbedPlayerView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width">
        <style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style></head>
        <body><iframe src="\(url.absoluteString)" allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
        view.loadHTMLString(html, baseURL: URL(string: "https://eddy.local/"))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: ()) {
        view.loadHTMLString("", baseURL: nil)
    }
}
