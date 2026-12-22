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
                Button(post.read ? "Mark as Unread" : "Mark as Read", systemImage: post.read ? "envelope" : "envelope.open") {
                    listing.setRead(post, !post.read)
                }
                .disabled(post.settingRead)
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
                if items.count > 1 { strip(items).opacity(motion.controlsOpacity) }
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
                GalleryVideo(url: url, source: galleryWebURL(post.item.url)).id(url)
            case .embed:
                if url.scheme == "https", ["www.youtube-nocookie.com", "player.vimeo.com"].contains(url.host ?? "") {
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

    private func strip(_ items: [MediaItemView]) -> some View {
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
                                            GalleryImage(listing: listing, post: post, url: preview, pixels: 160, thumbnail: true)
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
                            .accessibilityLabel("Photo \(index + 1)")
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
    @State private var zoom: UnitPoint?

    var body: some View {
        GeometryReader { bounds in
            GalleryImage(listing: listing, post: post, url: src, pixels: 2400)
                .background {
                    if selected {
                        GeometryReader { image in
                            Color.clear.preference(key: GalleryMediaFrame.self, value: image.frame(in: .global))
                        }
                    }
                }
                .clipShape(crop)
                .frame(width: bounds.size.width, height: bounds.size.height)
                .scaleEffect(zoom == nil ? 1 : 2, anchor: zoom ?? .center)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in
                    guard bounds.size.width > 0, bounds.size.height > 0 else { return }
                    let anchor = UnitPoint(x: point.x / bounds.size.width, y: point.y / bounds.size.height)
                    withAnimation(.snappy) { zoom = zoom == nil ? anchor : nil }
                }
        }
    }
}

private struct GalleryVideo: View {
    let url: URL
    let source: URL?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if failed {
                VStack(spacing: 14) {
                    Label("Couldn’t play this video.", systemImage: "video.slash")
                    Button("Try Again", action: play).paneAction()
                    if let source { Link("Open in Eddy", destination: source) }
                }
            } else if let player, let item = player.currentItem {
                VideoPlayer(player: player)
                    .onReceive(item.publisher(for: \.status).receive(on: DispatchQueue.main)) { status in
                        if status == .failed { failed = true }
                    }
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: play)
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func play() {
        failed = false
        let next = AVPlayer(url: url)
        next.isMuted = true
        player = next
        next.play()
    }
}

private struct EmbeddedVideo: UIViewRepresentable {
    let url: URL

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
