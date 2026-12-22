import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var readerBar: ReaderBarRegion? = nil
    @Entry var readerFocus: Binding<Bool>? = nil
    @Entry var readerBarPinned = false
    @Entry var readerInlineBrowser = false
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
    let baseWidth: CGFloat
    let listWidth: CGFloat
    let gap: CGFloat
    let range: ClosedRange<CGFloat>

    init(size: CGSize, edge: Edge?, division: CGRect?, hasInactiveDivision: Bool = false,
         preferred: CGFloat = 0, resizing: CGFloat = 0) {
        let divider = division.flatMap { $0.height > $0.width ? $0 : nil }
        duo = edge != nil || division != nil || hasInactiveDivision
        split = (edge != nil || divider != nil) && size.width >= 760 && size.width > size.height
        gap = max(1, divider?.width ?? 0)
        range = 280...max(280, size.width - gap - 380)
        let initial = preferred > 0 ? preferred : divider?.minX ?? size.width * 0.35
        baseWidth = min(range.upperBound, max(range.lowerBound, initial))
        listWidth = min(range.upperBound, max(range.lowerBound, baseWidth + resizing))
    }

    init(_ geo: GeometryProxy, edge: Edge?, preferred: CGFloat, resizing: CGFloat) {
        var division: CGRect?
        var hasInactiveDivision = false
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            // A flat display can still have a fold. Only an active division
            // should reserve space or determine the default list width.
            let divisions = geo.reservedRegions(kind: .division, options: .includeInactive)
            division = divisions.first(where: { $0.isActive })?.frame
            hasInactiveDivision = division == nil && !divisions.isEmpty
        }
        #endif
        self.init(size: geo.size, edge: edge, division: division, hasInactiveDivision: hasInactiveDivision,
                  preferred: preferred, resizing: resizing)
    }
}

/// The list and sidebar share a leading edge. Only the second reveal
/// covers an already docked reader, whose text width stays unchanged.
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

struct DuoDivider: View {
    let columns: ReaderColumns
    let resize: GestureState<CGFloat>
    let setWidth: (CGFloat) -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.line).frame(width: columns.gap)
            Capsule().fill(Theme.text3).frame(width: 4, height: 40)
        }
        .frame(width: 26)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating(resize) { value, state, _ in state = value.translation.width }
            .onEnded { value in setWidth(columns.baseWidth + value.translation.width) })
        .accessibilityElement()
        .accessibilityLabel("Article list width")
        .accessibilityIdentifier("Duo.divider")
        .accessibilityValue("\(Int(columns.listWidth))")
        .accessibilityAdjustableAction { direction in
            setWidth(columns.listWidth + (direction == .increment ? 24 : -24))
        }
    }
}
