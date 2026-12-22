import PDFKit
import SwiftUI

extension PDFView {
    var readingScrollView: UIScrollView? {
        var node = documentView?.superview
        while let parent = node, parent !== self {
            if let scroll = parent as? UIScrollView { return scroll }
            node = parent.superview
        }
        return nil
    }
}

struct PageReader: UIViewRepresentable {
    let document: PDFDocument
    let target: PageTarget?
    let visible: Bool
    let top: CGFloat
    let bottom: CGFloat
    let onPage: (Int) -> Void
    let onTap: () -> Void
    let onScroll: (Bool) -> Void
    let onPositioned: (UIView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        let coordinator = context.coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.changed(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        view.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        // The paper around a fixed-layout PDF can change. Its artwork stays untouched.
        let page = context.environment.readerPalette.page
        if view.backgroundColor != page { view.backgroundColor = page }
        let coordinator = context.coordinator
        let insetChanged = coordinator.owner.top != top || coordinator.owner.bottom != bottom
        coordinator.owner = self
        if view.document !== document { view.document = document }
        if insetChanged, let scroll = view.readingScrollView {
            scroll.contentInset.top = top
            scroll.contentInset.bottom = bottom
        }
        guard let target, coordinator.lastToken != target.token, let page = document.page(at: target.page) else { return }
        coordinator.lastToken = target.token
        coordinator.settling = true
        DispatchQueue.main.async { [weak view, weak coordinator] in
            guard let view, let coordinator, coordinator.lastToken == target.token else { return }
            view.layoutIfNeeded()
            view.go(to: page)
            coordinator.prepare(view, page)
            coordinator.settling = false
            coordinator.owner.onPositioned(view)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var owner: PageReader
        var settling = true
        var lastToken: UUID?
        private var travel = ReadingTravel()
        private var lastPoint = CGPoint.zero
        private weak var pan: UIPanGestureRecognizer?

        init(_ owner: PageReader) { self.owner = owner }

        @objc func tap() { if owner.visible { owner.onTap() } }

        @objc func changed(_ note: Notification) {
            guard owner.visible, !settling, let view = note.object as? PDFView, view.window != nil,
                  view.bounds.height > 80, let page = view.currentPage else { return }
            let index = owner.document.index(for: page)
            let target = lastToken
            DispatchQueue.main.async { [weak self] in
                guard let self, self.owner.visible, !self.settling, self.lastToken == target else { return }
                self.owner.onPage(index)
            }
        }

        // Follow PDFKit's existing scroll gesture, leaving zoom and pan intact.
        func prepare(_ view: PDFView, _ page: PDFPage) {
            guard let scroll = view.readingScrollView else { return }
            if pan !== scroll.panGestureRecognizer {
                pan = scroll.panGestureRecognizer
                pan?.addTarget(self, action: #selector(moved(_:)))
            }
            scroll.contentInset.top = owner.top
            scroll.contentInset.bottom = owner.bottom
            let y = view.convert(page.bounds(for: view.displayBox), from: page).minY
            let offset = scroll.contentOffset.y + y - owner.top
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: max(-scroll.adjustedContentInset.top, offset)), animated: false)
        }

        @objc func moved(_ pan: UIPanGestureRecognizer) {
            let point = pan.translation(in: pan.view)
            defer { lastPoint = point }
            if pan.state == .began { travel = ReadingTravel() }
            guard owner.visible, pan.state == .changed, pan.numberOfTouches == 1 else { return }
            let delta = lastPoint.y - point.y
            if abs(delta) > abs(lastPoint.x - point.x), let show = travel.update(delta) { owner.onScroll(show) }
        }
    }
}
