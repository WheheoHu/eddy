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

struct ReaderBrowserActive: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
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

    static let collapsePull: CGFloat = 76

    struct ResizePreview: Equatable {
        let width: CGFloat
        let atMinimum: Bool
        let willCollapse: Bool
        let collapseProgress: CGFloat

        static func bounded(_ width: CGFloat) -> Self {
            Self(width: width, atMinimum: false, willCollapse: false, collapseProgress: 0)
        }
    }

    // Raw, undamped travel. The grip needs the full overshoot even when
    // the finger travels beyond the left edge of the pane.
    func previewWidth(translation: CGFloat, canRead: Bool) -> CGFloat {
        min(range.upperBound, max(canRead ? 0 : range.lowerBound, listWidth + translation))
    }

    func resizePreview(translation: CGFloat, canRead: Bool) -> ResizePreview {
        let proposed = listWidth + translation
        let minimum = range.lowerBound
        guard canRead, proposed < minimum else {
            return ResizePreview(width: previewWidth(translation: translation, canRead: canRead),
                                 atMinimum: canRead && proposed <= minimum, willCollapse: false, collapseProgress: 0)
        }
        let overshoot = minimum - proposed
        let armed = overshoot >= Self.collapsePull
        let damped = armed ? 42 + (overshoot - Self.collapsePull) * 0.55 : 42 * (1 - exp(-overshoot / 52))
        return ResizePreview(width: max(0, minimum - damped), atMinimum: true, willCollapse: armed,
                             collapseProgress: min(1, overshoot / Self.collapsePull))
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
    let sidebar: CGFloat

    init?(fold: CGRect?, size: CGSize, fraction: Double) {
        guard let fold, size.width >= 520, fold.minY >= 160, size.height - fold.maxY >= 180 else { return nil }
        top = fold.minY
        bottom = size.height - fold.maxY
        width = size.width
        list = Self.clamp(size.width * fraction, width: size.width)
        sidebar = min(276, max(236, size.width * 0.44))
    }

    func resized(_ distance: CGFloat) -> CGFloat {
        Self.clamp(list + distance, width: width)
    }

    private static func clamp(_ value: CGFloat, width: CGFloat) -> CGFloat {
        // Keep room for five touch targets in the browser and a readable title.
        min(width - 270, max(230, value))
    }
}

/// The middle pane fills the space between two fixed-width neighbors.
/// Both boundaries move with the same progress, including on snap-back.
struct DuoPadBottomLayout {
    let sidebarX, sidebarWidth: CGFloat
    let middleX, middleWidth: CGFloat
    let trackpadX, trackpadWidth: CGFloat

    init(pad: DuoPadLayout, progress: CGFloat) {
        let p = min(1, max(0, progress))
        sidebarWidth = pad.sidebar
        sidebarX = (p - 1) * sidebarWidth
        middleX = p * sidebarWidth
        trackpadWidth = pad.width - pad.list
        trackpadX = pad.list + trackpadWidth * p
        middleWidth = trackpadX - middleX
    }
}

struct DuoPadLayer: ViewModifier {
    enum Pane { case sidebar, middle, trackpad, divider }

    let pane: Pane
    let pad: DuoPadLayout
    let track: PaneTrack

    func body(content: Content) -> some View {
        let layout = DuoPadBottomLayout(pad: pad, progress: track.side)
        let (x, width): (CGFloat, CGFloat) = switch pane {
        case .sidebar: (layout.sidebarX, layout.sidebarWidth)
        case .middle: (layout.middleX, layout.middleWidth)
        case .trackpad: (layout.trackpadX, layout.trackpadWidth)
        case .divider: (0, pad.width)
        }
        content
            .frame(width: width, height: pad.bottom)
            .clipped()
            .opacity(pane == .divider ? max(0, 1 - track.side * 4) : 1)
            .offset(x: x)
            .frame(width: pad.width, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .bottom)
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
                      collapseBelow: sidebar || !track.canRead ? 0 : columns.range.lowerBound,
                      resize: { delta in
            if sidebar { return .bounded(columns.clampedSidebarWidth(track.sidebar + delta)) }
            return columns.resizePreview(translation: delta, canRead: track.canRead)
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
    let resize: (CGFloat) -> ReaderColumns.ResizePreview
    let commit: (CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Preview {
        let images: (UIImage, UIImage)?
        var result: ReaderColumns.ResizePreview
        var hitMinimum = false
    }
    @State private var source = DuoCapture.Source()
    @GestureState private var preview: Preview?

    private func finish(_ translation: CGFloat) {
        let result = resize(translation)
        commit(result.willCollapse ? 0 : max(collapseBelow, result.width))
    }

    private func cue(armed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: armed ? "arrow.up.left.and.arrow.down.right" : "arrow.left.to.line")
                .foregroundStyle(armed ? Theme.accent : Theme.text2)
            Text(armed ? "Release for Full Screen" : "Drag further for Full Screen")
                .foregroundStyle(armed ? Theme.text1 : Theme.text2)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.subheadline.weight(armed ? .semibold : .medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        // The preview behind the glass can use the opposite reader scheme.
        .background(Theme.card.opacity(0.84), in: Capsule())
        .paneGlass()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("Duo.collapseCue")
        .allowsHitTesting(false)
    }

    var body: some View {
        let current = preview?.result.width ?? leadingWidth
        let atMinimum = collapseBelow > 0 && preview?.result.atMinimum == true
        let armed = preview?.result.willCollapse == true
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
                .overlay(alignment: .leading) {
                    if armed { Color.black.opacity(0.28).frame(width: current) }
                }
                .transition(.asymmetric(insertion: .identity,
                    removal: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.14))))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if atMinimum {
                cue(armed: armed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.leading, current + 40)
                    .padding(.trailing, 16)
            }
            ZStack {
                Rectangle().fill(Theme.line).frame(width: max(1, gap))
                Capsule().fill(armed ? Theme.accent : (atMinimum ? Theme.text2 : Theme.text3))
                    .frame(width: armed ? 6 : 4, height: armed ? 54 : 40)
            }
            .frame(width: 26, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($preview) { value, state, _ in
                    let next = resize(value.translation.width)
                    let wasArmed = state?.result.willCollapse ?? false
                    if state == nil {
                        state = Preview(images: source.snapshot(leadingWidth: leadingWidth, gap: gap), result: next)
                    } else { state?.result = next }
                    if next.collapseProgress > 0, state?.hitMinimum == false {
                        state?.hitMinimum = true
                        Haptics.light()
                    }
                    if next.willCollapse != wasArmed {
                        if next.willCollapse { Haptics.medium() } else { Haptics.light() }
                    }
                }
                .onEnded { finish($0.translation.width) })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .accessibilityValue("\(Int(current))")
            .accessibilityAdjustableAction { direction in
                finish(direction == .increment ? 24 : -24)
            }
            .accessibilityActions {
                if collapseBelow > 0 { Button("Full Screen") { commit(0) } }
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
