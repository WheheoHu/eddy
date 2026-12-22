import EddyKit
import SwiftUI
import UIKit

struct ReadingTravel {
    private var distance: CGFloat = 0

    mutating func update(_ delta: CGFloat) -> Bool? {
        if distance * delta < 0 { distance = 0 }
        distance += delta
        guard distance > 36 || distance < -22 else { return nil }
        defer { distance = 0 }
        return distance < 0
    }
}

/// The distance is measured in the scroll view's rubber-banded coordinates.
/// The glass grows at both ends of the list too. Only an actual neighbor
/// can produce a haptic and a turn on release.
struct ReadingPull: Equatable {
    let next: Bool
    let targetID: String?
    let progress: CGFloat
    var reachedThreshold: Bool { progress >= 1 }
    var armed: Bool { targetID != nil && reachedThreshold }

    init?(offset: CGFloat, limit: CGFloat, previousID: String?, nextID: String?) {
        let distance: CGFloat
        if offset > limit + 20 {
            next = true
            targetID = nextID
            distance = offset - limit - 20
        } else if offset < -24 {
            next = false
            targetID = previousID
            distance = -offset - 24
        } else {
            return nil
        }
        progress = min(1, distance / 72)
    }
}

struct ArticleTextView: UIViewRepresentable {
    let session: ReadingSession
    let item: ItemView
    let document: DocumentView
    let style: MobileTextStyle
    let target: ReadingTarget?
    let visible: Bool
    let width: CGFloat
    let insets: UIEdgeInsets
    let previous: ItemView?
    let next: ItemView?
    let navigate: (String) -> Void
    let onTap: () -> Void
    let onScroll: (Bool) -> Void
    let onPositioned: (UIView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// A newly mounted chapter can spend a run loop at zero width during a
    /// pane transition. Wait for TextKit's first real viewport before restoring
    /// the position or deciding whether the whole chapter fits.
    final class ReaderTextView: UITextView {
        var afterLayout: (() -> Void)?
        var onResize: (() -> Void)?
        private var lastLimit: CGFloat?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, bounds.width > 0,
                  bounds.height > 80, contentSize.height > 0 else { return }
            let limit = max(0, contentSize.height - bounds.height)
            defer { lastLimit = limit }
            if let afterLayout {
                self.afterLayout = nil
                DispatchQueue.main.async(execute: afterLayout)
            } else if limit != lastLimit, let onResize {
                DispatchQueue.main.async(execute: onResize)
            }
        }
    }

    func makeUIView(context: Context) -> UITextView {
        let view = ReaderTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.textContainer.lineFragmentPadding = 0
        view.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26, *) {
            view.topEdgeEffect.style = .soft
            view.bottomEdgeEffect.style = .soft
        }
        let coordinator = context.coordinator
        view.delegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = coordinator
        view.addGestureRecognizer(tap)
        coordinator.textView = view
        view.onResize = { [weak coordinator] in coordinator?.measure() }
        return view
    }

    func updateUIView(_ text: UITextView, context: Context) {
        text.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        let coordinator = context.coordinator
        let old = coordinator.owner
        coordinator.owner = self
        if coordinator.article == nil || old.style.palette != style.palette {
            text.backgroundColor = style.palette.page
            text.linkTextAttributes = [.foregroundColor: style.palette.accent, .underlineStyle: NSUnderlineStyle.single.rawValue]
            text.tintColor = style.palette.accent
        }
        let rebuild = coordinator.article == nil || old.document.contentHash != document.contentHash || old.style != style
        let jump = coordinator.lastTarget != target?.token
        let resize = old.width != width || text.textContainerInset != insets
        guard rebuild || jump || resize else { return }
        let anchor = jump ? target : coordinator.pendingAnchor ?? coordinator.position()
        coordinator.lastTarget = target?.token
        if resize { text.textContainerInset = insets }
        if rebuild {
            let builder = MobileArticleBuilder(engine: session.engine, item: item, style: style,
                                               translation: session.translation, illustrations: coordinator.illustrations)
            MobilePerformance.measure("Build article text") {
                let article = builder.build(document)
                coordinator.article = article
                text.attributedText = article.text
            }
        }
        coordinator.restore(anchor, userJump: jump && !rebuild, reflow: old.width != width)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        weak var textView: ReaderTextView?
        var owner: ArticleTextView
        var article: ReaderArticle?
        // Keep visible artwork decoded across typography and language changes.
        let illustrations = MobileImageCache()
        var lastTarget: UUID?
        private var layoutRevision = 0
        private var positioning = false
        private(set) var pendingAnchor: ReadingTarget?
        private var tapStart = CGPoint.zero
        private var travel = ReadingTravel()
        private var lastY: CGFloat = 0

        init(_ owner: ArticleTextView) { self.owner = owner }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            tapStart = touch.location(in: nil)
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }

        @objc func tap(_ tap: UITapGestureRecognizer) {
            guard let view = textView, owner.visible, view.selectedRange.length == 0 else { return }
            let end = tap.location(in: nil)
            guard hypot(end.x - tapStart.x, end.y - tapStart.y) < 12 else { return }
            if let p = view.closestPosition(to: tap.location(in: view)) {
                let index = view.offset(from: view.beginningOfDocument, to: p)
                if index >= 0, index < view.textStorage.length,
                   view.textStorage.attribute(.link, at: index, effectiveRange: nil) != nil { return }
            }
            owner.onTap()
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content, url.scheme == "epub" else { return defaultAction }
            guard let id = try? owner.session.engine.itemForLink(url: url.absoluteString) else { return nil }
            return UIAction(title: "Open Chapter") { [weak self] _ in self?.owner.navigate(id) }
        }

        // TextKit locations are UTF-16. Keep the first line at the reading edge,
        // including its offset within a long paragraph.
        func position() -> ReadingTarget? {
            guard let view = textView, let article, let layout = view.textLayoutManager else { return nil }
            let y = view.contentOffset.y
            guard y > 0, let fragment = layout.textLayoutFragment(for: CGPoint(x: 2, y: y + 1)) else { return nil }
            let within = y + 1 - fragment.layoutFragmentFrame.minY
            let line = fragment.textLineFragments.last { $0.typographicBounds.minY <= within }
            let start = layout.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
            return article.anchor(at: start + (line?.characterRange.location ?? 0))
        }

        func restore(_ target: ReadingTarget?, userJump: Bool, reflow: Bool) {
            positioning = true
            pendingAnchor = target
            layoutRevision += 1
            let revision = layoutRevision
            textView?.afterLayout = { [weak self] in
                guard let self, self.layoutRevision == revision, let view = self.textView else { return }
                view.layoutIfNeeded()
                if let target, let location = self.article?.location(of: target) {
                    self.scroll(view, to: location)
                    // TextKit can adjust estimated fragment heights again after
                    // a width change. Verify once after the new viewport settles.
                    if reflow, self.position()?.block != target.block {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.layoutRevision == revision else { return }
                            view.layoutIfNeeded()
                            if !view.isDragging, !view.isDecelerating, self.position()?.block != target.block {
                                if let manager = view.textLayoutManager {
                                    manager.invalidateLayout(for: manager.documentRange)
                                }
                                self.scroll(view, to: location)
                            }
                            self.didPosition(view, target: target, userJump: userJump)
                        }
                        return
                    }
                } else {
                    view.setContentOffset(.zero, animated: false)
                }
                self.didPosition(view, target: target, userJump: userJump)
            }
            textView?.setNeedsLayout()
        }

        private func didPosition(_ view: UITextView, target: ReadingTarget?, userJump: Bool) {
            pendingAnchor = nil
            positioning = false
            measure()
            if userJump || (target == nil && view.contentSize.height <= view.bounds.height) {
                report(view)
            }
            owner.onPositioned(view)
        }

        private func scroll(_ view: UITextView, to offset: Int) {
            guard let manager = view.textLayoutManager,
                  let location = manager.location(manager.documentRange.location, offsetBy: offset) else { return }
            if let prefix = NSTextRange(location: manager.documentRange.location, end: location) {
                manager.ensureLayout(for: prefix)
                view.layoutIfNeeded()
            }
            guard let fragment = manager.textLayoutFragment(for: location) else {
                view.scrollRangeToVisible(NSRange(location: offset, length: 1))
                return
            }
            let start = manager.offset(from: manager.documentRange.location, to: fragment.rangeInElement.location)
            let line = fragment.textLineFragments.first { NSLocationInRange(offset - start, $0.characterRange) }
            let desired = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0)
            let limit = max(0, view.contentSize.height - view.bounds.height)
            view.setContentOffset(CGPoint(x: 0, y: min(max(0, desired), limit)), animated: false)
        }

        func measure() {
            guard let view = textView, !positioning, view.window != nil,
                  view.bounds.height > 80, view.contentSize.height > 0 else { return }
            owner.session.updateViewport(offset: view.contentOffset.y, limit: view.contentSize.height - view.bounds.height)
        }

        private func report(_ view: UITextView) {
            guard owner.visible, !positioning, view.window != nil, view.bounds.height > 80, view.contentSize.height > 0,
                  let first = article?.blocks.first else { return }
            measure()
            let anchor = position() ?? ReadingTarget(block: first.id)
            owner.session.report(block: anchor.block, offset: anchor.offset)
        }

        func scrollViewWillBeginDragging(_ scroll: UIScrollView) {
            owner.session.pull = nil
            lastY = scroll.contentOffset.y
            travel = ReadingTravel()
        }

        func scrollViewDidScroll(_ scroll: UIScrollView) {
            guard owner.visible, !positioning, let view = textView, scroll.isDragging || scroll.isDecelerating else { return }
            report(view)
            guard scroll.isDragging else { return }
            let y = scroll.contentOffset.y
            let limit = max(0, scroll.contentSize.height - scroll.bounds.height)
            let show = travel.update(y - lastY)
            lastY = y
            // The dock needs to clear the center before the glass emerges,
            // even when the entire article fits on one screen.
            if y <= 0 { owner.onScroll(true) }
            else if y > limit + 8 { owner.onScroll(false) }
            else if let show, show || y > 44 { owner.onScroll(show) }

            let hint = ReadingPull(offset: y, limit: limit,
                                   previousID: owner.previous?.id, nextID: owner.next?.id)
            guard hint != owner.session.pull else { return }
            if hint?.armed == true && owner.session.pull?.armed != true { Haptics.medium() }
            owner.session.pull = hint
        }

        func scrollViewDidEndDragging(_ scroll: UIScrollView, willDecelerate decelerate: Bool) {
            let pull = owner.session.pull
            owner.session.pull = nil
            guard owner.visible, let pull, pull.armed, let id = pull.targetID,
                  scroll.panGestureRecognizer.state != .cancelled,
                  id == (pull.next ? owner.next : owner.previous)?.id else { return }
            owner.navigate(id)
        }
    }
}
