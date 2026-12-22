import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var readerEdge: Edge? = nil
    @Entry var readerFocus: Binding<Bool>? = nil
    @Entry var showReaderSources: Binding<Bool>? = nil
}

/// UIKit updates the preferred edge when posture, multitasking or the
/// user's handedness changes, even if the window dimensions stay the same.
struct BarEdgeObserver: UIViewRepresentable {
    @Binding var edge: Edge?

    final class Probe: UIView {
        var changed: ((Edge?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { update() }
        }

        func update() {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                switch traitCollection.verticalBarEdge {
                case .leading: changed?(.leading)
                case .trailing: changed?(.trailing)
                default: changed?(nil)
                }
            }
            #endif
        }
    }

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.changed = { value in
            DispatchQueue.main.async { if value != edge { edge = value } }
        }
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            view.registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) {
                (view: Probe, _: UITraitCollection) in view.update()
            }
        }
        #endif
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.update() }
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
