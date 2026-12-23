import AVKit
import Combine
import EddyKit
import SwiftUI
import UIKit
import WebKit

/// Vertical pages are posts. Only the current post's current horizontal page
/// owns a player, so a neighboring page cannot start audio in the background.
struct GalleryViewer: View {
    let listing: GalleryListing
    let position: GalleryBrowser.Position
    private var currentID: String? { position.openedID }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: CGFloat = 0
    @State private var mediaFrame: CGRect?
    @State private var landing: CGRect?
    @State private var closing = false
    @State private var faded = false
    @FocusState private var focused: Bool

    @State private var browser: BrowserLink?
    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .global)
            let media = mediaFrame ?? frame
            let motion = GalleryMotion(viewport: frame, media: media, drag: drag, landing: landing)
            viewer(listing.posts, motion: motion)
                .onPreferenceChange(GalleryMediaFrame.self) { rect in
                    // The pager crosses a UIKit coordinate-space boundary. Keep
                    // the unscaled image bounds until the gesture ends.
                    if !closing, drag == 0 { mediaFrame = rect }
                }
                .scaleEffect(reduceMotion ? 1 : motion.scale)
                .offset(reduceMotion ? .zero : motion.offset)
                .opacity(faded ? 0 : 1)
                .background(Color.black.opacity(closing ? 0 : 1 - 0.94 * motion.progress).ignoresSafeArea())
                .contentShape(Rectangle())
        }
        .gesture(PaneSwipe(leftEdgeOnly: true, update: { distance in
            if !position.hideTile { position.hideTile = true }
            drag = distance
        }) { _, commit in
            if commit {
                close()
            } else {
                withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.32, bounce: 0.12)) {
                    drag = 0
                }
            }
        })
        .onChange(of: closing) { if closing { finishClose() } }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { close(); return .handled }
        .accessibilityAction(.escape) { close() }
        .allowsHitTesting(!closing)
        .presentationBackground(.clear)
        .environment(\.openURL, OpenURLAction { url in
            guard let link = BrowserLink(url) else { return .discarded }
            browser = link
            return .handled
        })
        .sheet(item: $browser) { InAppBrowser(url: $0.url, engine: listing.engine) }
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
        .alert("Couldn’t Update Media", isPresented: Binding(
            get: { listing.updateFailed }, set: { listing.updateFailed = $0 }
        )) {}
    }

    private func close() {
        guard !closing else { return }
        position.hideTile = true
        let tile = !reduceMotion && position.tile?.id == currentID ? position.tile?.frame : nil
        withAnimation(tile != nil ? .spring(duration: 0.36, bounce: 0.05) : .easeOut(duration: 0.18)) {
            landing = tile
            closing = true
        }
    }

    private func finishClose() {
        // Finish on the grid's own cover, even if a different photo in the
        // album was being viewed. Suppress the modal's second slide animation.
        withAnimation(.easeInOut(duration: 0.14).delay(landing == nil ? 0 : 0.21), completionCriteria: .removed) {
            position.hideTile = false
            faded = true
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }

    private func viewer(_ posts: [GalleryPost], motion: GalleryMotion) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .paneButton()
                if let post = posts.first(where: { $0.id == currentID }) {
                    heading(post)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .opacity(motion.controlsOpacity)

            GeometryReader { viewport in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(posts) { post in
                            GalleryAlbum(listing: listing, post: post, active: currentID == post.id, motion: motion,
                                         page: Binding(get: { position.pages[post.id] ?? 0 },
                                                       set: { position.pages[post.id] = $0 }))
                                .frame(width: viewport.size.width, height: viewport.size.height)
                                .clipped()
                                .accessibilityHidden(currentID != post.id)
                                .onAppear { listing.resolve(post) }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.vertical, 0, for: .scrollContent)
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollPosition(id: Binding(get: { currentID }, set: { id in
                    // SwiftUI briefly reports no target while the viewport resizes.
                    if let id, position.openedID != nil { position.openedID = id }
                }), anchor: .center)
                .onChange(of: currentID, initial: true) { _, id in
                    guard let id, let index = posts.firstIndex(where: { $0.id == id }) else { return }
                    listing.setRead(posts[index], true)
                    if index >= posts.count - 8 { listing.loadMore() }
                }
            }
        }
        .foregroundStyle(.white)
    }

    private func heading(_ post: GalleryPost) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(post.item.title).font(.headline).lineLimit(2, reservesSpace: true)
                Text(post.item.kind == .feed ? post.item.mobileSource : "Saved Media")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(post.starred ? "Unstar" : "Star", systemImage: post.starred ? "star.fill" : "star") {
                listing.toggleStar(post)
            }
            .foregroundStyle(post.starred ? Theme.star : .white)
            .disabled(post.settingStar)
            .paneButton()

            Menu {
                GalleryReadActions(post: post, listing: listing)
                if let url = galleryWebURL(post.item.url) {
                    Link("Open in Eddy", destination: url)
                    Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
                }
                Button("Reload Media", systemImage: "arrow.clockwise") { listing.resolve(post, force: true) }
                    .disabled(post.resolving)
            } label: {
                Label("More actions", systemImage: "ellipsis")
            }
            .paneButton()
        }
        .labelStyle(.iconOnly)
    }
}

private struct GalleryMediaFrame: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let frame = nextValue() { value = frame }
    }
}

/// Transform the live media without changing the layout of either pager.
/// The thumbnail and the image are in window coordinates.
struct GalleryMotion {
    let progress: CGFloat
    let scale: CGFloat
    let offset: CGSize
    let crop: GalleryCrop
    var controlsOpacity: Double { max(0, 1 - progress * 4) }

    init(viewport: CGRect, media: CGRect, drag: CGFloat, landing: CGRect?) {
        if let landing, !landing.isEmpty, !media.isEmpty, viewport.intersects(landing) {
            progress = 1
            scale = min(1, max(landing.width / media.width, landing.height / media.height))
            offset = CGSize(width: landing.midX - viewport.midX - (media.midX - viewport.midX) * scale,
                            height: landing.midY - viewport.midY - (media.midY - viewport.midY) * scale)
            // The current photo may have a different aspect ratio from the album cover.
            crop = GalleryCrop(x: max(0, media.width - landing.width / scale) / 2,
                               y: max(0, media.height - landing.height / scale) / 2,
                               radius: GalleryRow.cornerRadius / scale)
        } else {
            progress = min(1, drag / min(280, max(1, viewport.width * 0.64)))
            scale = 1 - 0.42 * progress
            offset = CGSize(width: min(drag * 0.42, viewport.width * 0.22), height: 0)
            crop = GalleryCrop(x: 0, y: 0, radius: progress * 18)
        }
    }
}

@Animatable
struct GalleryCrop: Shape {
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .path(in: rect.insetBy(dx: x, dy: y))
    }
}

private struct GalleryAlbum: View {
    let listing: GalleryListing
    let post: GalleryPost
    let active: Bool
    let motion: GalleryMotion
    @Binding var page: Int

    var body: some View {
        let items = post.media?.items ?? []
        VStack(spacing: 8) {
            if !items.isEmpty {
                TabView(selection: $page) {
                    ForEach(items.indices, id: \.self) { index in
                        stage(items[index], selected: active && index == page)
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .onChange(of: items.count, initial: true) { if !items.indices.contains(page) { page = 0 } }
                if items.count > 1 {
                    MediaStrip(items: items, page: $page) { preview in
                        GalleryImage(listing: listing, post: post, url: preview, pixels: 160, thumbnail: true)
                    }
                    .opacity(motion.controlsOpacity)
                }
            } else if post.resolving || !post.resolved && post.media == nil {
                ProgressView()
            } else {
                unavailable
            }
        }
    }

    @ViewBuilder
    private func stage(_ item: MediaItemView, selected: Bool) -> some View {
        if item.kind == .image {
            GalleryPicture(listing: listing, post: post, src: item.src, selected: selected, crop: motion.crop)
                .id(item.src)
        } else if selected, let url = galleryWebURL(item.src) {
            switch item.kind {
            case .video:
                MediaPlayerView(url: url, source: galleryWebURL(post.item.url)).id(url)
            case .embed:
                if EmbeddedVideo.supports(url) {
                    EmbeddedVideo(url: url)
                        .id(url)
                        .aspectRatio(16 / 9, contentMode: .fit)
                } else {
                    unavailable
                }
            default:
                unavailable
            }
        } else if !selected {
            if let poster = item.poster {
                GalleryImage(listing: listing, post: post, url: poster, pixels: 960)
            } else {
                Image(systemName: "play.rectangle").font(.largeTitle)
            }
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        VStack(spacing: 14) {
            if let thumbnail = post.thumbnail {
                GalleryImage(listing: listing, post: post, url: thumbnail, pixels: 1280)
            }
            if post.media?.status == .needsSignIn {
                Label("Sign in on the original site to view this post.", systemImage: "lock")
            } else if post.media?.status == .noMedia {
                Label("This post no longer has media.", systemImage: "photo")
            } else {
                Label("Couldn’t load this post’s media.", systemImage: "exclamationmark.triangle")
            }
            Button("Try Again") { listing.resolve(post, force: true) }
                .paneAction()
            if let source = galleryWebURL(post.item.url) { Link("Open in Eddy", destination: source) }
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

struct MediaStrip<Thumbnail: View>: View {
    let items: [MediaItemView]
    @Binding var page: Int
    let thumbnail: (String) -> Thumbnail

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(items.indices, id: \.self) { index in
                            Button {
                                withAnimation(.snappy) { page = index }
                            } label: {
                                Rectangle().fill(.white.opacity(0.1))
                                    .frame(width: 46, height: 46)
                                    .overlay {
                                        if let preview = items[index].preview {
                                            thumbnail(preview)
                                        } else {
                                            Image(systemName: "play.fill")
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 9)
                                            .strokeBorder(.white, lineWidth: page == index ? 2 : 0)
                                    }
                                    .opacity(page == index ? 1 : 0.65)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Media \(index + 1)")
                            .accessibilityAddTraits(page == index ? .isSelected : [])
                        }
                    }
                }
                .frame(maxWidth: CGFloat(items.count) * 52 - 6, maxHeight: 46)
                .onChange(of: page) {
                    withAnimation(.snappy) { proxy.scrollTo(page, anchor: .center) }
                }
            }
            Text("\(page + 1) / \(items.count)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .fixedSize()
                .padding(.horizontal, 8)
        }
        .padding(8)
        .paneGlass()
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}

private struct GalleryPicture: View {
    let listing: GalleryListing
    let post: GalleryPost
    let src: String
    let selected: Bool
    let crop: GalleryCrop
    @State private var picture: MobileImageCache.Picture?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let picture {
                GeometryReader { bounds in
                    let viewport = bounds.frame(in: .local)
                    let fit = AVMakeRect(aspectRatio: picture.naturalSize, insideRect: viewport)
                    let global = bounds.frame(in: .global)
                    // Leave the whole viewport available to a zoomed photo.
                    // During dismissal, crop relative to the fitted image.
                    let mask = GalleryCrop(x: crop.x + (crop.radius > 0 ? fit.minX : 0),
                                           y: crop.y + (crop.radius > 0 ? fit.minY : 0), radius: crop.radius)
                    GalleryZoom(picture: picture, selected: selected, title: post.item.title)
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .clipShape(mask)
                        .preference(key: GalleryMediaFrame.self,
                                    value: selected ? fit.offsetBy(dx: global.minX, dy: global.minY) : nil)
                }
            } else if failed {
                Button("Reload Image", systemImage: "arrow.clockwise") {
                    listing.resolve(post, force: true)
                    retry += 1
                }
            } else {
                ProgressView()
            }
        }
        .task(id: retry) {
            failed = false
            let result = await listing.images.picture(engine: listing.engine, url: src, page: post.item.url,
                                                      pixels: 2560, animate: true)
            guard !Task.isCancelled else { return }
            picture = result
            failed = result == nil
        }
    }
}

struct GalleryZoom: UIViewRepresentable {
    let picture: MobileImageCache.Picture
    let selected: Bool
    let title: String

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.photo.accessibilityLabel = title
        view.show(picture, selected: selected)
    }

    final class Surface: UIScrollView, UIScrollViewDelegate {
        let photo = MediaFrameView()
        private var viewport = CGSize.zero
        private var picture: MobileImageCache.Picture?

        init() {
            super.init(frame: .zero)
            delegate = self
            minimumZoomScale = 1
            maximumZoomScale = 5
            showsHorizontalScrollIndicator = false
            showsVerticalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            photo.isAccessibilityElement = true
            photo.contentMode = .scaleAspectFit
            addSubview(photo)
            let double = UITapGestureRecognizer(target: self, action: #selector(zoomed(_:)))
            double.numberOfTapsRequired = 2
            addGestureRecognizer(double)
        }

        required init?(coder: NSCoder) { nil }

        func show(_ picture: MobileImageCache.Picture, selected: Bool) {
            if self.picture !== picture {
                self.picture = picture
                viewport = .zero
                setNeedsLayout()
            }
            if !selected, zoomScale != 1 { setZoomScale(1, animated: false) }
            photo.show(picture, selected: selected)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard viewport != bounds.size, !bounds.isEmpty, let picture else { return }
            viewport = bounds.size
            setZoomScale(1, animated: false)
            let fit = AVMakeRect(aspectRatio: picture.naturalSize, insideRect: CGRect(origin: .zero, size: viewport))
            photo.frame = CGRect(origin: .zero, size: fit.size)
            contentSize = fit.size
            centerPhoto()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }

        private func centerPhoto() {
            let x = max(0, (bounds.width - photo.frame.width) / 2)
            let y = max(0, (bounds.height - photo.frame.height) / 2)
            contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }

        @objc private func zoomed(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1.01 {
                setZoomScale(1, animated: true)
            } else {
                let point = tap.location(in: photo)
                let w = bounds.width / 2.5
                let h = bounds.height / 2.5
                zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), animated: true)
            }
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            // At 1x both pagers and the viewer's edge swipe own their pans.
            if gesture === panGestureRecognizer && zoomScale <= 1.01 { return false }
            return super.gestureRecognizerShouldBegin(gesture)
        }
    }
}

struct MediaPlayerView: View {
    let url: URL
    let source: URL?
    var muted = true
    var onReload: (() -> Void)? = nil
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if failed {
                VStack(spacing: 14) {
                    Label("Couldn’t play this media.", systemImage: "video.slash")
                    Button("Try Again", action: onReload ?? play).paneAction()
                    if let source { Link("Open in Eddy", destination: source) }
                }
            } else if let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .failed { fail() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                     object: item)) { _ in fail() }
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: play)
        .onDisappear(perform: stop)
    }

    private func play() {
        guard player == nil else { return }
        failed = false
        let next = AVPlayer(url: url)
        next.isMuted = muted
        player = next
        next.play()
    }

    private func fail() {
        stop()
        failed = true
    }

    private func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

struct EmbeddedVideo: UIViewRepresentable {
    let url: URL

    static func supports(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" &&
            ["www.youtube-nocookie.com", "player.vimeo.com"].contains(url.host?.lowercased() ?? "")
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.isScrollEnabled = false
        view.isOpaque = false
        let src = url.absoluteString
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
        let html = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body,iframe{margin:0;border:0;width:100%;height:100%;background:black}</style>
        <iframe src="\(src)" allow="encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe>
        """
        view.loadHTMLString(html, baseURL: URL(string: "https://eddy.local/"))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: ()) {
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }
}
