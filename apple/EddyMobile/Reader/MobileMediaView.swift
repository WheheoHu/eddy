import EddyKit
import SwiftUI
import UIKit

func isDirectPlayableMedia(_ url: URL) -> Bool {
    guard BrowserLink(url) != nil else { return false }
    return ["mp4", "m4v", "mov", "webm", "m3u8", "mp3", "m4a", "aac", "wav", "ogg", "flac"]
        .contains(url.pathExtension.lowercased())
}

struct PlayableMediaURL: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

struct ArticleVideoPlayer: View {
    let engine: EddyEngine
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var browser: BrowserLink?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).paneButton()
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            MediaPlayerView(url: url, source: url, muted: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .accessibilityAction(.escape) { dismiss() }
        .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { gesture in
            let delta = gesture.translation
            if delta.height > 80, delta.height > abs(delta.width) * 1.5 { dismiss() }
        })
        .environment(\.openURL, OpenURLAction { url in
            guard let link = BrowserLink(url) else { return .discarded }
            browser = link
            return .handled
        })
        .sheet(item: $browser) { InAppBrowser(url: $0.url, engine: engine) }
    }
}

struct MobileMediaView: View {
    let engine: EddyEngine
    let item: ItemView
    let media: MediaSetView
    let topInset: CGFloat
    let bottomInset: CGFloat
    let onReload: () -> Void
    let onTapChrome: () -> Void
    let onOpenImage: (ArticleImageGallery) -> Void
    @State private var cache = MobileImageCache(maximumMB: 32)
    @State private var page = 0
    @State private var retry = 0

    var body: some View {
        let items = media.items
        VStack(spacing: 8) {
            if media.status == .ready, !items.isEmpty {
                TabView(selection: $page) {
                    ForEach(items.indices, id: \.self) { index in
                        ZStack {
                            Color.black.onTapGesture(perform: onTapChrome)
                            stage(items[index], index: index)
                                .id(retry)
                        }
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .onChange(of: items.count, initial: true) { if !items.indices.contains(page) { page = 0 } }
                if items.count > 1 {
                    MediaStrip(items: items, page: $page) { preview in
                        MediaThumbnail(engine: engine, cache: cache, url: preview, postURL: item.url)
                    }
                }
            } else {
                unavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
        .padding(.bottom, bottomInset)
        .background(Color.black.onTapGesture(perform: onTapChrome))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func stage(_ entry: MediaItemView, index: Int) -> some View {
        if entry.kind == .image {
            InlinePicture(engine: engine, cache: cache, item: entry, postURL: item.url, selected: index == page,
                          onOpen: { openImage(at: index) }, unavailable: unavailable)
                .id(entry.src)
        } else if index != page {
            Image(systemName: "play.rectangle").font(.largeTitle)
        } else if let url = galleryWebURL(entry.src) {
            if entry.kind == .video {
                MediaPlayerView(url: url, source: galleryWebURL(item.url) ?? url, onReload: reload)
                    .id(url)
            } else if EmbeddedVideo.supports(url) {
                EmbeddedVideo(url: url)
                    .id(url)
                    .aspectRatio(16 / 9, contentMode: .fit)
            } else {
                unavailable
            }
        } else {
            unavailable
        }
    }

    private func reload() {
        // Even a fresh resolution can return the same URL for a failed load.
        retry += 1
        onReload()
    }

    func openImage(at index: Int) {
        let indices = media.items.indices.filter { media.items[$0].kind == .image }
        guard let initial = indices.firstIndex(of: index) else { return }
        let images = indices.map { i in
            ArticleImageItem(id: "\(item.id)#\(i)", src: media.items[i].src, alt: item.title, caption: nil)
        }
        onOpenImage(ArticleImageGallery(images: images, initialIndex: initial, pageURL: item.url))
    }

    private var unavailable: some View {
        VStack(spacing: 14) {
            if media.status == .needsSignIn {
                Label("Sign in on the original site to view this media.", systemImage: "lock")
            } else if media.status == .noMedia || (media.status == .ready && media.items.isEmpty) {
                Label("No media found.", systemImage: "photo")
            } else {
                Label("Couldn’t load this media.", systemImage: "exclamationmark.triangle")
            }
            Button("Try Again", action: reload).paneAction()
            if let source = galleryWebURL(item.url) { Link("Open in Eddy", destination: source) }
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

private struct MediaThumbnail: View {
    let engine: EddyEngine
    let cache: MobileImageCache
    let url: String
    let postURL: String?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo")
            }
        }
        .task(id: url) {
            let result = await cache.image(engine: engine, url: url, page: postURL, pixels: 160)
            if !Task.isCancelled { image = result }
        }
    }
}

private struct InlinePicture<Unavailable: View>: View {
    let engine: EddyEngine
    let cache: MobileImageCache
    let item: MediaItemView
    let postURL: String?
    let selected: Bool
    let onOpen: () -> Void
    let unavailable: Unavailable
    @State private var picture: MobileImageCache.Picture?
    @State private var failed = false

    var body: some View {
        Group {
            if let picture {
                Button(action: onOpen) {
                    Frames(picture: picture, selected: selected)
                        .aspectRatio(picture.naturalSize, contentMode: .fit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open image")
            } else if failed {
                unavailable
            } else {
                ProgressView()
            }
        }
        .task(id: item.src) {
            let result = await cache.picture(engine: engine, url: item.src, page: postURL, pixels: 2048, animate: true)
            guard !Task.isCancelled else { return }
            picture = result
            failed = result == nil
        }
    }

    private struct Frames: UIViewRepresentable {
        let picture: MobileImageCache.Picture
        let selected: Bool

        func makeUIView(context: Context) -> MediaFrameView {
            let view = MediaFrameView()
            view.contentMode = .scaleAspectFit
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            return view
        }

        func updateUIView(_ view: MediaFrameView, context: Context) {
            view.show(picture, selected: selected)
        }
    }
}

/// Keep animated frames out of SwiftUI's layout pass. A cached page stops
/// decoding as soon as it loses selection or leaves the view hierarchy.
final class MediaFrameView: UIImageView {
    private var picture: MobileImageCache.Picture?
    private var selected = false
    private var playing: Task<Void, Never>?

    deinit { playing?.cancel() }

    func show(_ picture: MobileImageCache.Picture, selected: Bool) {
        guard self.picture !== picture || self.selected != selected else { return }
        self.picture = picture
        self.selected = selected
        updatePlayback()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        playing?.cancel()
        image = picture?.image
        guard selected, window != nil, let animation = picture?.animation else { return }
        playing = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                let start = ContinuousClock.now
                guard let next = await animation.next(after: index) else { return }
                try? await Task.sleep(until: start + .seconds(next.delay), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.image = next.image
                index = next.index
            }
        }
    }
}
