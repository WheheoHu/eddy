import EddyKit
import SwiftUI
import UIKit

struct ArticleImageItem: Identifiable, Equatable {
    let id: String
    let src: String
    let alt: String
    let caption: String?
}

struct ArticleImageGallery: Identifiable, Equatable {
    let id = UUID()
    let images: [ArticleImageItem]
    let initialIndex: Int
    let pageURL: String?
}

struct ArticleImageViewer: View {
    let engine: EddyEngine
    let gallery: ArticleImageGallery
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // The reader and its thumbnail cache stay mounted behind this cover.
    @State private var cache = MobileImageCache(maximumMB: 32)
    @State private var selection: Int
    @State private var chrome = true
    @State private var drag: CGFloat = 0
    @State private var closing = false
    @FocusState private var focused: Bool

    init(engine: EddyEngine, gallery: ArticleImageGallery) {
        self.engine = engine
        self.gallery = gallery
        _selection = State(initialValue: max(0, min(gallery.initialIndex, gallery.images.count - 1)))
    }

    var body: some View {
        let progress = min(1, drag / 300)
        ZStack {
            Color.black.opacity(closing ? 0 : 1 - progress * 0.8).ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(gallery.images.indices, id: \.self) { index in
                    // Keep only the visible page and its swipe neighbors alive.
                    ZStack {
                        if abs(selection - index) <= 1 {
                            ArticleImagePage(item: gallery.images[index], pageURL: gallery.pageURL, engine: engine,
                                             cache: cache, active: selection == index, toggle: {
                                withAnimation(.easeInOut(duration: 0.16)) { chrome.toggle() }
                            }, move: { drag = $0 }, release: release)
                        }
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .scaleEffect(reduceMotion ? 1 : 1 - progress * 0.12)
            .offset(y: reduceMotion ? 0 : drag)
            .opacity(closing ? 0 : 1)

            VStack {
                ZStack {
                    if gallery.images.count > 1 {
                        Text("\(selection + 1) / \(gallery.images.count)")
                            .monospacedDigit().font(.headline)
                    }
                    HStack {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly).paneButton()
                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.55))
                Spacer()
                if gallery.images.indices.contains(selection),
                   let caption = gallery.images[selection].caption, !caption.mobileTrimmed.isEmpty {
                    Text(caption).font(.subheadline).multilineTextAlignment(.center)
                        .lineLimit(5)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.65))
                }
            }
            .foregroundStyle(.white)
            .opacity(chrome ? max(0, 1 - progress * 4) : 0)
            .allowsHitTesting(chrome && drag == 0)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .accessibilityAction(.escape) { dismiss() }
        .allowsHitTesting(!closing)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .preferredColorScheme(.dark)
        .statusBarHidden(!chrome)
    }

    private func release(_ commit: Bool) {
        guard commit else {
            withAnimation(.spring(duration: 0.3, bounce: 0.12)) { drag = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.17)) {
            drag = max(375, drag + 160)
            closing = true
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }
}

private struct ArticleImagePage: View {
    let item: ArticleImageItem
    let pageURL: String?
    let engine: EddyEngine
    let cache: MobileImageCache
    let active: Bool
    let toggle: () -> Void
    let move: (CGFloat) -> Void
    let release: (Bool) -> Void
    @State private var picture: MobileImageCache.Picture?
    @State private var failed = false

    var body: some View {
        ZStack {
            ZoomableArticleImage(picture: picture, alt: item.alt, active: active,
                                 toggle: toggle, move: move, release: release)
            if failed {
                ContentUnavailableView("Couldn’t load image", systemImage: "photo",
                                       description: Text(item.alt))
                    .allowsHitTesting(false)
            } else if picture == nil {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
        }
        .task(id: item.id) {
            let result = await cache.picture(engine: engine, url: item.src, page: pageURL, pixels: 2560, animate: true)
            guard !Task.isCancelled else { return }
            picture = result
            failed = result == nil
        }
    }
}

private struct ZoomableArticleImage: UIViewRepresentable {
    let picture: MobileImageCache.Picture?
    let alt: String
    let active: Bool
    let toggle: () -> Void
    let move: (CGFloat) -> Void
    let release: (Bool) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.toggle = toggle
        view.move = move
        view.release = release
        view.photo.accessibilityLabel = alt.isEmpty ? "Image" : alt
        view.show(picture, active: active)
    }

    final class Surface: UIScrollView, UIScrollViewDelegate {
        let photo = UIImageView()
        var toggle: (() -> Void)?
        var move: ((CGFloat) -> Void)?
        var release: ((Bool) -> Void)?
        private var picture: MobileImageCache.Picture?
        private var playing: Task<Void, Never>?
        private var active = false
        private var viewport = CGSize.zero
        private lazy var down = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))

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

            let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
            let double = UITapGestureRecognizer(target: self, action: #selector(zoomed(_:)))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            addGestureRecognizer(single)
            addGestureRecognizer(double)
            down.maximumNumberOfTouches = 1
            addGestureRecognizer(down)
        }

        required init?(coder: NSCoder) { nil }
        deinit { playing?.cancel() }

        func show(_ picture: MobileImageCache.Picture?, active: Bool) {
            guard self.picture !== picture || self.active != active else { return }
            self.active = active
            playing?.cancel()
            if !active || self.picture !== picture { setZoomScale(1, animated: false) }
            if self.picture !== picture {
                self.picture = picture
                viewport = .zero
                setNeedsLayout()
            }
            photo.image = picture?.image
            guard active, let animation = picture?.animation else { return }
            playing = Task { [weak photo] in
                var index = 0
                while !Task.isCancelled {
                    let start = ContinuousClock.now
                    guard let next = await animation.next(after: index) else { return }
                    try? await Task.sleep(until: start + .seconds(next.delay), clock: .continuous)
                    guard !Task.isCancelled else { return }
                    photo?.image = next.image
                    index = next.index
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard viewport != bounds.size, !bounds.isEmpty, let size = picture?.naturalSize else { return }
            viewport = bounds.size
            setZoomScale(1, animated: false)
            let scale = min(viewport.width / size.width, viewport.height / size.height)
            photo.frame = CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
            contentSize = photo.frame.size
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

        @objc private func tapped() { toggle?() }

        @objc private func zoomed(_ tap: UITapGestureRecognizer) {
            guard picture != nil else { return }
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
            if gesture === down {
                let v = down.velocity(in: window)
                return active && zoomScale <= 1.01 && !isZooming && v.y > abs(v.x)
            }
            // At 1x horizontal swipes belong to the surrounding page view.
            if gesture === panGestureRecognizer && zoomScale <= 1.01 { return false }
            return super.gestureRecognizerShouldBegin(gesture)
        }

        @objc private func dragged(_ pan: UIPanGestureRecognizer) {
            let distance = max(0, pan.translation(in: window).y)
            switch pan.state {
            case .began, .changed:
                move?(distance)
            case .ended:
                let v = pan.velocity(in: window).y
                release?(v >= 850 || (distance >= 100 && v > -150))
            default:
                release?(false)
            }
        }
    }
}
