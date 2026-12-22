import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var readerBar: ReaderBarRegion? = nil
    @Entry var readerFocus: Binding<Bool>? = nil
    @Entry var showReaderSources: Binding<Bool>? = nil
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
    let split: Bool
    let listWidth: CGFloat
    let gap: CGFloat

    init(size: CGSize, edge: Edge?, division: CGRect?) {
        let divider = division.flatMap { $0.height > $0.width ? $0 : nil }
        split = (edge != nil || divider != nil) && size.width >= 760 && size.width > size.height
        listWidth = min(max(280, divider?.minX ?? size.width * 0.35), max(280, size.width - 380))
        gap = max(1, divider?.width ?? 0)
    }

    init(_ geo: GeometryProxy, edge: Edge?) {
        var division: CGRect?
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            division = geo.reservedRegions(kind: .division).first(where: { $0.isActive })?.frame
        }
        #endif
        self.init(size: geo.size, edge: edge, division: division)
    }
}
