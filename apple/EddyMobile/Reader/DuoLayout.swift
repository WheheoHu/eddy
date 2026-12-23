import CoreImage
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var readerBar: ReaderBarRegion? = nil
    @Entry var readerFocus: Binding<Bool>? = nil
    @Entry var paneControlsOnRail = false
    @Entry var readerBarPinned = false
    @Entry var readerInlineBrowser = false
    @Entry var readerTrackpad = false
    @Entry var duoSplit = false
    @Entry var duoStatusWidth: CGFloat = 0
}

/// A window-relative bar slot. The safe area has already excluded its width.
struct ReaderBarRegion: Equatable {
    let edge: Edge
    let frame: CGRect
}

/// The reader owns the actions, but they need to be drawn outside the
/// clipped panes, including when the system puts them on the list side.
struct ReaderBarContent: PreferenceKey {
    static var defaultValue: AnyView? { nil }

    static func reduce(value: inout AnyView?, nextValue: () -> AnyView?) {
        value = value ?? nextValue()
    }
}

struct BarEdgeObserver: UIViewRepresentable {
    @Binding var region: ReaderBarRegion?

    final class Probe: UIView {
        var changed: ((ReaderBarRegion?) -> Void)?
        private var lastRegion: ReaderBarRegion?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, !bounds.isEmpty else { return }
            let next = barRegion()
            guard next != lastRegion else { return }
            lastRegion = next
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastRegion == next else { return }
                self.changed?(next)
            }
        }

        private func barRegion() -> ReaderBarRegion? {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                let edge: NSDirectionalRectEdge
                switch traitCollection.verticalBarEdge {
                case .leading: edge = .leading
                case .trailing: edge = .trailing
                default: return nil
                }
                let bar: UIView.LayoutRegion
                if #available(iOS 27.2, *) {
                    bar = .bar(onEdge: edge)
                } else {
                    bar = .bar(onEdge: edge, extent: Theme.paneControlSize)
                }
                let frame = bounds.inset(by: edgeInsets(for: bar))
                guard !frame.isEmpty else { return nil }
                return ReaderBarRegion(edge: edge == .leading ? .leading : .trailing, frame: frame)
            }
            #endif
            return nil
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.changed = { region = $0 }
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            view.registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
                (view: Probe, _: UITraitCollection) in view.setNeedsLayout()
            }
        }
        #endif
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.setNeedsLayout() }
}

struct ReaderColumns {
    let duo: Bool
    let split: Bool
    let width: CGFloat
    let listWidth: CGFloat
    let gap: CGFloat
    let range: ClosedRange<CGFloat>
    let locked: Bool
    let horizontalFold: CGRect?

    init(size: CGSize, edge: Edge?, division: CGRect?, hasInactiveDivision: Bool = false,
         preferred: CGFloat = 0, knownDuo: Bool = false) {
        // Ignore a stale rectangle from the preceding orientation during rotation.
        let divider = division.flatMap {
            $0.height > $0.width && $0.minX > 0 && $0.maxX < size.width && size.width > size.height ? $0 : nil
        }
        horizontalFold = division.flatMap {
            $0.width > $0.height && $0.minY > 0 && $0.maxY < size.height && size.height > size.width ? $0 : nil
        }
        duo = knownDuo || edge != nil || division != nil || hasInactiveDivision
        split = (knownDuo || edge != nil || divider != nil) && size.width >= 760 && size.width > size.height
        locked = divider != nil && split
        gap = max(1, divider?.width ?? 0)
        // Four 44pt segments, two 50pt buttons, two gaps and 18pt margins.
        range = 332...max(332, size.width - gap - 380)
        let initial = preferred > 0 ? preferred : size.width * 0.35
        width = size.width
        listWidth = divider?.minX ?? min(range.upperBound, max(range.lowerBound, initial))
    }

    // Only the preview can shrink below the normal minimum. Keep the last
    // docked width when a drag is released in the full-screen region.
    func previewWidth(translation: CGFloat, canRead: Bool) -> CGFloat {
        min(range.upperBound, max(canRead ? 0 : range.lowerBound, listWidth + translation))
    }

    // At 320 pt the two buttons leave 176 pt for the three mode segments.
    // Keep at least the normal list minimum on the other side of the grip.
    func clampedSidebarWidth(_ proposed: CGFloat) -> CGFloat {
        locked ? listWidth : max(320, min(proposed, width - range.lowerBound))
    }

    func expandedListWidth(sidebar: CGFloat, progress: CGFloat) -> CGFloat {
        listWidth + (width - sidebar - listWidth) * progress
    }

    // The SDK reports occlusions and folds, but no dedicated status kind.
    // Leave space for the trailing clock even when there is no cutout.
    func statusWidth(_ geo: GeometryProxy, bar: ReaderBarRegion?) -> CGFloat {
        guard duo, !split, bar == nil, geo.size.width >= 520, geo.size.height > geo.size.width else { return 0 }
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            let corner = geo.reservedRegions(kind: .occlusion)
                .filter { $0.isActive && $0.frame.midX > geo.size.width / 2 && $0.frame.minY <= 0 }
                .map { geo.size.width - $0.frame.minX }.max() ?? 0
            return max(148, corner)
        }
        #endif
        return 148
    }

    init(_ geo: GeometryProxy, edge: Edge?, preferred: CGFloat, knownDuo: Bool) {
        var division: CGRect?
        var hasInactiveDivision = false
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            // A flat display can still have a fold. Only an active division
            // should reserve space or determine the default list width.
            let divisions = geo.reservedRegions(kind: .division, options: .includeInactive)
            // The panes extend behind the status area, but the proxy's
            // reserved regions start inside it.
            division = divisions.first(where: { $0.isActive })?.frame.offsetBy(dx: 0, dy: geo.safeAreaInsets.top)
            hasInactiveDivision = division == nil && !divisions.isEmpty
        }
        #endif
        let size = CGSize(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
        self.init(size: size, edge: edge, division: division, hasInactiveDivision: hasInactiveDivision,
                  preferred: preferred, knownDuo: knownDuo)
    }
}

struct DuoPadLayout {
    let top: CGFloat
    let bottom: CGFloat
    let width: CGFloat
    let list: CGFloat

    init?(fold: CGRect?, size: CGSize, fraction: Double) {
        guard let fold, size.width >= 520, fold.minY >= 160, size.height - fold.maxY >= 180 else { return nil }
        top = fold.minY
        bottom = size.height - fold.maxY
        width = size.width
        list = Self.clamp(size.width * fraction, width: size.width)
    }

    func resized(_ distance: CGFloat) -> CGFloat {
        Self.clamp(list + distance, width: width)
    }

    private static func clamp(_ value: CGFloat, width: CGFloat) -> CGFloat {
        // Keep room for five touch targets in the browser and a readable title.
        min(width - 270, max(230, value))
    }
}

/// The sidebar pushes the list over. The list takes the remaining space.
struct DuoListSize: ViewModifier {
    let columns: ReaderColumns
    let track: PaneTrack
    let gallery: Bool

    func body(content: Content) -> some View {
        let available = columns.width - track.sidebar * track.side
        content.frame(width: gallery ? available : columns.expandedListWidth(sidebar: track.sidebar, progress: track.side))
    }
}

struct DuoLayer: ViewModifier {
    let track: PaneTrack

    func body(content: Content) -> some View {
        content.offset(x: track.offset - track.sidebar)
    }
}

extension PaneTrack {
    func duoDestination(for distance: CGFloat) -> Place {
        guard distance != 0 else { return place }
        switch place {
        case .reader: return distance > 0 ? .list : .reader
        case .list: return distance > 0 ? .sidebar : (canRead ? .reader : .list)
        case .sidebar: return distance < 0 ? .list : .sidebar
        }
    }
}

struct DuoReaderDepth: ViewModifier {
    let track: PaneTrack?

    func body(content: Content) -> some View {
        let depth = track?.side ?? 0
        content
            .clipShape(RoundedRectangle(cornerRadius: 14 * depth, style: .continuous))
            .overlay(Theme.scrim.opacity(depth).allowsHitTesting(false))
            .scaleEffect(1 - 0.04 * depth)
    }
}

/// Capture just the content area once. The divider and system bar stay sharp.
/// A window capture includes TextKit, PDFKit and WebKit surfaces.
private struct DuoCapture: UIViewRepresentable {
    final class Source {
        weak var view: UIView?
        private static let context = CIContext(options: [.cacheIntermediates: false])

        private func capture(fullWindow: Bool) -> CIImage? {
            guard let view, let window = view.window, !view.bounds.isEmpty else { return nil }
            let frame = fullWindow ? window.bounds : view.convert(view.bounds, to: window)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
                context.cgContext.translateBy(x: -frame.minX, y: -frame.minY)
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            return image.cgImage.map { CIImage(cgImage: $0) }
        }

        private func blur(_ source: CIImage, in rect: CGRect) -> UIImage? {
            let filtered = source.cropped(to: rect).clampedToExtent().applyingGaussianBlur(sigma: 6)
            return Self.context.createCGImage(filtered, from: rect).map { UIImage(cgImage: $0) }
        }

        func veil() -> UIImage? {
            guard let source = capture(fullWindow: true) else { return nil }
            return blur(source, in: source.extent)
        }

        func snapshot(leadingWidth: CGFloat, gap: CGFloat) -> (UIImage, UIImage)? {
            guard let source = capture(fullWindow: false) else { return nil }
            func blurred(from start: CGFloat, to end: CGFloat) -> UIImage? {
                let rect = CGRect(x: start.rounded(), y: 0, width: end.rounded() - start.rounded(),
                                  height: source.extent.height)
                return blur(source, in: rect)
            }
            guard let left = blurred(from: 0, to: leadingWidth),
                  let right = blurred(from: leadingWidth + gap, to: source.extent.width)
            else { return nil }
            return (left, right)
        }
    }

    let source: Source
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        source.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Hide the single layout jump at the hinge behind the last displayed frame.
/// The source stays mounted across both rotation and hinge changes.
struct DuoPostureTransition: ViewModifier {
    let folded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var source = DuoCapture.Source()
    @State private var image: UIImage?

    func body(content: Content) -> some View {
        content
            .transaction(value: folded) { transaction in
                transaction.disablesAnimations = true
                transaction.animation = nil
            }
            .background(DuoCapture(source: source))
            .overlay {
                if let image {
                    Image(uiImage: image).resizable()
                        .ignoresSafeArea(.container)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .onChange(of: folded) {
                var instant = Transaction(animation: nil)
                instant.disablesAnimations = true
                withTransaction(instant) { image = reduceMotion ? nil : source.veil() }
            }
            .task(id: folded) {
                guard image != nil else { return }
                try? await Task.sleep(for: .milliseconds(48))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.28)) { image = nil }
            }
    }
}

struct DuoDivider: View {
    let columns: ReaderColumns
    let track: PaneTrack
    let commit: (CGFloat) -> Void

    var body: some View {
        let sidebar = track.place == .sidebar
        let active = track.place != .reader
        let travel = abs(track.offset - (sidebar ? track.sidebar : 0))
        DuoResizeGrip(leadingWidth: sidebar ? track.sidebar : columns.listWidth,
                      gap: sidebar ? 0 : columns.gap,
                      label: sidebar ? "Sidebar width" : "Article list width",
                      identifier: sidebar ? "Duo.sidebarDivider" : "Duo.divider",
                      collapseBelow: sidebar ? 0 : columns.range.lowerBound,
                      width: { delta in
            if sidebar { return columns.clampedSidebarWidth(track.sidebar + delta) }
            return columns.previewWidth(translation: delta, canRead: track.canRead)
        }, commit: commit)
        .opacity(max(0, 1 - travel / 32))
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
    }
}

struct DuoResizeGrip: View {
    let leadingWidth: CGFloat
    let gap: CGFloat
    let label: LocalizedStringKey
    let identifier: String
    var collapseBelow: CGFloat = 0
    let width: (CGFloat) -> CGFloat
    let commit: (CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Preview {
        let images: (UIImage, UIImage)?
        var width: CGFloat
    }
    @State private var source = DuoCapture.Source()
    @GestureState private var preview: Preview?

    var body: some View {
        let current = preview?.width ?? leadingWidth
        let fullScreen = current < collapseBelow
        GeometryReader { geo in
            if let preview {
                HStack(spacing: gap) {
                    if let (left, right) = preview.images {
                        Image(uiImage: left).resizable().frame(width: current)
                        Image(uiImage: right).resizable()
                    } else {
                        Theme.list.frame(width: current)
                        Theme.page
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .background(Theme.line)
                .transition(.asymmetric(insertion: .identity,
                    removal: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.14))))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            ZStack {
                Rectangle().fill(Theme.line).frame(width: max(1, gap))
                Capsule().fill(fullScreen ? Theme.accent : Theme.text3).frame(width: 4, height: 40)
            }
            .frame(width: 26, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($preview) { value, state, _ in
                    let next = width(value.translation.width)
                    if state == nil {
                        state = Preview(images: source.snapshot(leadingWidth: leadingWidth, gap: gap), width: next)
                    } else { state?.width = next }
                }
                .onEnded { commit(width($0.translation.width)) })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .accessibilityValue("\(Int(current))")
            .accessibilityAdjustableAction { direction in
                commit(width(direction == .increment ? 24 : -24))
            }
            .position(x: current + gap / 2, y: geo.size.height / 2)
        }
        .background(DuoCapture(source: source).allowsHitTesting(false))
    }
}

/// Keep UIKit's rotated pickers mounted through an entire handoff. Each
/// stack needs its own accessibility container or a hidden ScrollView can
/// still intercept the active stack's VoiceOver and touch targets.
private struct RailVisibility: ViewModifier {
    let cover: CGFloat
    let surface: PaneControlTransition.Surface

    func body(content: Content) -> some View {
        let active = surface == .reader ? cover < 0.5 : cover >= 0.5
        content
            .modifier(PaneControlTransition(cover: cover, surface: surface))
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!active)
            .allowsHitTesting(active)
            .zIndex(active ? 0 : -1)
    }
}

/// Interpolate the same two phases as the phone dock. Keep the bar in
/// window coordinates while the underlying panes slide past it.
struct DuoRail<Actions: View, Add: View>: View {
    let track: PaneTrack
    let split: Bool
    let gallery: Bool
    let reader: AnyView?
    @ViewBuilder let actions: (Bool) -> Actions
    @ViewBuilder let add: () -> Add

    var body: some View {
        let cover = split ? (gallery ? 1 : track.side) : track.cover
        ZStack {
            if let reader {
                reader.modifier(PaneControlTransition(cover: cover, surface: .reader))
                    .transition(.opacity)
            }
            VStack(spacing: 6) {
                ZStack {
                    actions(false)
                        .modifier(RailVisibility(cover: split ? 0 : track.side, surface: .reader))
                    if !split {
                        actions(true)
                            .modifier(RailVisibility(cover: track.side, surface: .list))
                    }
                }
                .frame(maxHeight: .infinity)
                // The add menu stays anchored throughout the list/sidebar handoff.
                add()
            }
            .padding(.vertical, 4)
            .labelStyle(.iconOnly)
            .foregroundStyle(Theme.text1)
            .environment(\.paneControlsOnRail, true)
            .modifier(RailVisibility(cover: cover, surface: .list))
        }
    }
}
