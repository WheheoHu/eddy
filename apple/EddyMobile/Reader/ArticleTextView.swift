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
    var findRequest = 0
    let visible: Bool
    let trackpad: Bool
    let width: CGFloat
    let insets: UIEdgeInsets
    let previous: ItemView?
    let next: ItemView?
    let navigate: (String) -> Void
    let onTap: () -> Void
    let onScroll: (Bool) -> Void
    let onPositioned: (UIView) -> Void
    var onOpenImage: ((ArticleImageGallery) -> Void)? = nil
    var onOpenMedia: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// A newly mounted chapter can spend a run loop at zero width during a
    /// pane transition. Wait for TextKit's first real viewport before restoring
    /// the position or deciding whether the whole chapter fits.
    final class ReaderTextView: UITextView {
        var afterLayout: (() -> Void)?
        var onResize: (() -> Void)?
        private var lastLimit: CGFloat?
        private lazy var tables = VisibleTables()
        private var tableUpdateScheduled = false
        private var tableViewport: NSTextRange?
        private var tableContentSize = CGSize.zero
        private var tableInsets = UIEdgeInsets.zero
        var hasTables = false {
            didSet {
                tableViewport = nil
                if oldValue && !hasTables {
                    subviews.compactMap { $0 as? TableScrollView }.forEach { $0.removeFromSuperview() }
                    tables = VisibleTables()
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard window != nil, bounds.width > 0,
                  bounds.height > 80, contentSize.height > 0 else { return }
            // UIKit can defer viewport layout until after layoutSubviews.
            if hasTables && !tableUpdateScheduled {
                tableUpdateScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    tableUpdateScheduled = false
                    guard hasTables, let manager = textLayoutManager,
                          let viewport = manager.textViewportLayoutController.viewportRange else { return }
                    if let previous = tableViewport, previous.location.compare(viewport.location) == .orderedSame,
                       previous.endLocation.compare(viewport.endLocation) == .orderedSame,
                       tableContentSize == contentSize, tableInsets == textContainerInset { return }
                    tableViewport = viewport
                    tableContentSize = contentSize
                    tableInsets = textContainerInset
                    tables.update(in: self, manager: manager,
                                  origin: CGPoint(x: textContainerInset.left, y: textContainerInset.top))
                }
            }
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
        view.isFindInteractionEnabled = true
        view.textLayoutManager?.delegate = coordinator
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
        if old.findRequest != findRequest {
            text.findInteraction?.presentFindNavigator(showingReplace: false)
        }
        // Margins change TextKit’s line measure, not the attributed text.
        var priorStyle = old.style
        priorStyle.typography.margin = style.typography.margin
        let rebuild = coordinator.article == nil || old.document.contentHash != document.contentHash || priorStyle != style
        let jump = coordinator.lastTarget != target?.token
        let reflow = old.width != width || old.insets.left != insets.left || old.insets.right != insets.right
        let resize = reflow || text.textContainerInset != insets
        guard rebuild || jump || resize else { return }
        // Folding can switch between compact and wide margins at the same
        // outer width. Keep the precise offset if no lines actually rewrap.
        let folding = old.trackpad != trackpad && old.width == width && !rebuild && !jump
        let viewport = folding ? Coordinator.Viewport(text) : nil
        let anchor = jump ? target : coordinator.pendingAnchor ?? (resize ? coordinator.stableAnchor : nil) ?? coordinator.position()
        coordinator.lastTarget = target?.token
        if resize { text.textContainerInset = insets }
        if rebuild {
            let builder = MobileArticleBuilder(engine: session.engine, item: item, style: style,
                                               translation: session.translation, illustrations: coordinator.illustrations,
                                               displayScale: context.environment.displayScale)
            MobilePerformance.measure("Build article text") {
                let article = builder.build(document) { [weak coordinator] index in coordinator?.openImage(index) }
                coordinator.article = article
                coordinator.textView?.hasTables = article.hasTables
                text.attributedText = article.text
            }
        }
        coordinator.restore(anchor, userJump: jump && !rebuild, reflow: reflow, viewport: viewport)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, NSTextLayoutManagerDelegate {
        weak var textView: ReaderTextView?
        var owner: ArticleTextView
        var article: ReaderArticle?
        // Keep visible artwork decoded across typography and language changes.
        let illustrations = MobileImageCache()
        var lastTarget: UUID?
        private var layoutRevision = 0
        private var positioning = false
        private(set) var pendingAnchor: ReadingTarget?
        private(set) var stableAnchor: ReadingTarget?
        private var anchorY: CGFloat?
        private var lastMeasure: CFTimeInterval = 0
        private var measureScheduled = false
        private var tapStart = CGPoint.zero
        private var travel = ReadingTravel()
        private var lastY: CGFloat = 0

        init(_ owner: ArticleTextView) { self.owner = owner }

        nonisolated func textLayoutManager(_ manager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                                           in element: NSTextElement) -> NSTextLayoutFragment {
            if let p = element as? NSTextParagraph, p.attributedString.length > 0 {
                let attrs = p.attributedString.attributes(at: 0, effectiveRange: nil)
                if attrs[.readerLevel] != nil || attrs[.readerQuote] != nil || attrs[.readerDivider] != nil {
                    let fragment = ReplyFragment(textElement: element, range: element.elementRange)
                    fragment.level = attrs[.readerLevel] as? Int ?? 0
                    fragment.quotes = attrs[.readerQuote] as? Int ?? 0
                    fragment.divider = attrs[.readerDivider] != nil
                    fragment.color = attrs[.foregroundColor] as? UIColor
                    return fragment
                }
            }
            return NSTextLayoutFragment(textElement: element, range: element.elementRange)
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0 else { return nil }
            let text = textView.textStorage.noteText(in: range)
            let save = UIAction(title: "Save Selection as Note", image: UIImage(systemName: "note.text.badge.plus")) { [weak self] _ in
                guard let session = self?.owner.session else { return }
                Task { await session.saveSelection(text) }
            }
            return UIMenu(children: suggestedActions + [save])
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // A table photo has its own tap recognizer. Do not toggle the dock too.
            if touch.view is UIImageView, touch.view?.superview?.superview is TableScrollView { return false }
            tapStart = touch.location(in: nil)
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }

        func openImage(_ index: Int) {
            guard owner.visible, let article, article.images.indices.contains(index) else { return }
            owner.onOpenImage?(ArticleImageGallery(images: article.images, initialIndex: index, pageURL: owner.item.url))
        }

        // TextKit may return an empty attachment frame during relayout.
        // Block illustrations are centered, with tappable margins left clear.
        static func hitRect(_ raw: CGRect, in fragment: CGRect, measured: CGSize) -> CGRect {
            if !raw.isEmpty { return raw.offsetBy(dx: fragment.minX, dy: fragment.minY) }
            if measured == .zero { return fragment }
            return CGRect(x: fragment.midX - measured.width / 2, y: fragment.midY - measured.height / 2,
                          width: measured.width, height: measured.height)
        }

        @objc func tap(_ tap: UITapGestureRecognizer) {
            guard let view = textView, owner.visible, view.selectedRange.length == 0 else { return }
            let end = tap.location(in: nil)
            guard hypot(end.x - tapStart.x, end.y - tapStart.y) < 12 else { return }
            if let manager = view.textLayoutManager {
                let point = tap.location(in: view)
                let local = CGPoint(x: point.x - view.textContainerInset.left, y: point.y - view.textContainerInset.top)
                if let frag = manager.textLayoutFragment(for: local), frag.layoutFragmentFrame.contains(local) {
                    let start = manager.offset(from: manager.documentRange.location, to: frag.rangeInElement.location)
                    if start >= 0, start < view.textStorage.length {
                        let attrs = view.textStorage.attributes(at: start, effectiveRange: nil)
                        if let picture = attrs[.attachment] as? ReaderIllustration, picture.inlineSize == nil {
                            let raw = frag.frameForTextAttachment(at: frag.rangeInElement.location)
                            let frame = Self.hitRect(raw, in: frag.layoutFragmentFrame, measured: picture.lastMeasuredSize)
                            if frame.contains(local) {
                                if let index = picture.imageIndex, owner.onOpenImage != nil {
                                    openImage(index)
                                    return
                                }
                                if let src = picture.mediaSource, let url = URL(string: src), let link = BrowserLink(url) {
                                    if let openMedia = owner.onOpenMedia { openMedia(url) }
                                    else { owner.session.browser = link }
                                    return
                                }
                            }
                        }
                        if let id = attrs[.readerReply] as? String {
                            owner.session.thread.toggle(id)
                            return
                        }
                        if let id = attrs[.readerCode] as? String {
                            owner.session.codeMenu = id
                            return
                        }
                    }
                }
            }
            if let p = view.closestPosition(to: tap.location(in: view)) {
                let index = view.offset(from: view.beginningOfDocument, to: p)
                if index >= 0, index < view.textStorage.length,
                   view.textStorage.attribute(.link, at: index, effectiveRange: nil) != nil { return }
            }
            owner.onTap()
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else { return defaultAction }
            if isDirectPlayableMedia(url), let openMedia = owner.onOpenMedia {
                return UIAction(title: "Play Media") { _ in openMedia(url) }
            }
            if let link = BrowserLink(url) {
                return UIAction(title: "Open in Eddy") { [weak self] _ in self?.owner.session.browser = link }
            }
            guard url.scheme == "epub" else { return nil }
            guard let id = try? owner.session.engine.itemForLink(url: url.absoluteString) else { return nil }
            return UIAction(title: "Open Chapter") { [weak self] _ in self?.owner.navigate(id) }
        }

        // TextKit locations are UTF-16. Keep the first line at the reading edge,
        // including its offset within a long paragraph.
        func position() -> ReadingTarget? {
            guard let view = textView, let article, view.contentOffset.y > 0 else { return nil }
            let probe = CGPoint(x: view.textContainerInset.left + 2, y: view.contentOffset.y + view.textContainerInset.top + 1)
            guard let position = view.closestPosition(to: probe) else { return nil }
            return article.anchor(at: view.offset(from: view.beginningOfDocument, to: position))
        }

        struct Viewport {
            let offset: CGFloat
            let height: CGFloat
            let clearance: CGFloat

            @MainActor init(_ view: UITextView) {
                offset = view.contentOffset.y
                height = view.contentSize.height
                clearance = view.textContainerInset.top + view.textContainerInset.bottom
            }

            @MainActor func resolveReflow(in view: UITextView) -> Bool {
                // As for scrubbing, resolve estimates only for short documents.
                // Long ones always use their UTF-16 anchor after a width change.
                guard view.textStorage.length <= 32_000, let manager = view.textLayoutManager else { return false }
                manager.ensureLayout(for: manager.documentRange)
                view.layoutIfNeeded()
                // UIKit may retain an estimated height until the next scroll,
                // which would move the scrubber even with the same anchor.
                let measured = ceil(manager.usageBoundsForTextContainer.height)
                guard measured > 0 else { return false }
                let current = view.textContainerInset.top + view.textContainerInset.bottom
                view.contentSize.height = measured + current
                return abs(measured - (height - clearance)) < 1
            }

            @MainActor func restore(in view: UITextView) {
                // TextKit can retain the previous content height after the
                // insets shrink, until the next scroll. Only correct stale
                // bounds when no text or line widths have changed.
                let current = view.textContainerInset.top + view.textContainerInset.bottom
                if view.contentSize.height == height, current != clearance, height > clearance {
                    view.contentSize.height = height - clearance + current
                }
                let limit = max(0, view.contentSize.height - view.bounds.height)
                view.setContentOffset(CGPoint(x: 0, y: min(max(0, offset), limit)), animated: false)
            }
        }

        func restore(_ target: ReadingTarget?, userJump: Bool, reflow: Bool, viewport: Viewport?) {
            positioning = true
            pendingAnchor = target
            layoutRevision += 1
            let revision = layoutRevision
            textView?.afterLayout = { [weak self] in
                guard let self, self.layoutRevision == revision, let view = self.textView else { return }
                view.layoutIfNeeded()
                if let viewport, !reflow || viewport.resolveReflow(in: view) {
                    viewport.restore(in: view)
                } else if let target, let location = self.article?.location(of: target) {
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
            stableAnchor = target
            anchorY = nil
            positioning = false
            if userJump && target?.resetting != true {
                report(view, force: true)
            } else {
                measure(force: true)
                if owner.visible { owner.session.reportInitialViewport() }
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
            var desired = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0)
            // The viewport controller can still be using pre-fold fragment
            // estimates. Resolve the actual caret after the width has settled.
            if let caret = view.position(from: view.beginningOfDocument, offset: offset) {
                let rect = view.caretRect(for: caret)
                if !rect.isEmpty && rect.minY.isFinite {
                    desired = rect.midY - view.textContainerInset.top
                }
            }
            let limit = max(0, view.contentSize.height - view.bounds.height)
            view.setContentOffset(CGPoint(x: 0, y: min(max(0, desired), limit)), animated: false)
        }

        func measure(force: Bool = false) {
            guard let view = textView, !positioning, view.window != nil,
                  view.bounds.height > 80, view.contentSize.height > 0 else { return }
            let y = view.contentOffset.y
            let limit = view.contentSize.height - view.bounds.height
            let now = CACurrentMediaTime()
            let remaining = lastMeasure + 1.0 / 30 - now
            // Always publish both edges immediately. A trailing sample also
            // catches the end of trackpad inertia, which has no delegate event.
            if !force, remaining > 0, y > 0, y < limit - 1, !owner.session.atTextEnd, owner.session.progress > 0 {
                if !measureScheduled {
                    measureScheduled = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                        self?.measureScheduled = false
                        self?.measure()
                    }
                }
                return
            }
            lastMeasure = now
            owner.session.updateViewport(offset: y, limit: limit)
        }

        // Trackpad-driven changes don't set isDragging or isDecelerating.
        func report(_ view: UITextView, force: Bool = false) {
            guard owner.visible, !positioning, view.window != nil, view.bounds.height > 80, view.contentSize.height > 0,
                  let first = article?.blocks.first else { return }
            measure(force: force)
            let anchor = (anchorY == view.contentOffset.y ? stableAnchor : position()) ?? ReadingTarget(block: first.id)
            owner.session.report(block: anchor.block, offset: anchor.offset)
        }

        func scrollViewWillBeginDragging(_ scroll: UIScrollView) {
            owner.session.showRemoteResumeBanner = false
            owner.session.pull = nil
            lastY = scroll.contentOffset.y
            travel = ReadingTravel()
        }

        func scrollViewDidScroll(_ scroll: UIScrollView) {
            if !positioning, abs(scroll.bounds.width - owner.width) < 1 {
                stableAnchor = position()
                anchorY = scroll.contentOffset.y
            }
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
            if !decelerate, let textView { report(textView, force: true) }
            let pull = owner.session.pull
            owner.session.pull = nil
            guard owner.visible, let pull, pull.armed, let id = pull.targetID,
                  scroll.panGestureRecognizer.state != .cancelled,
                  id == (pull.next ? owner.next : owner.previous)?.id else { return }
            owner.navigate(id)
        }

        func scrollViewDidEndDecelerating(_ scroll: UIScrollView) {
            if let textView { report(textView, force: true) }
        }
    }
}

extension NSAttributedString.Key {
    static let readerLevel = Self("eddy.readerLevel")
    static let readerQuote = Self("eddy.readerQuote")
    static let readerDivider = Self("eddy.readerDivider")
    static let readerReply = Self("eddy.readerReply")
    static let readerCode = Self("eddy.readerCode")
}

private final class ReplyFragment: NSTextLayoutFragment {
    var level = 0
    var quotes = 0
    var divider = false
    var color: UIColor?

    override var renderingSurfaceBounds: CGRect {
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        return super.renderingSurfaceBounds.union(CGRect(x: -layoutFragmentFrame.minX, y: 0,
            width: width, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setFillColor((color ?? .label).cgColor)
        context.setAlpha(0.22)
        let frame = layoutFragmentFrame
        let left = point.x - frame.minX
        if divider {
            context.fill(CGRect(x: left, y: point.y + 2, width: textLayoutManager?.textContainer?.size.width ?? frame.width, height: 1))
        }
        for i in 0..<level {
            context.fill(CGRect(x: left + CGFloat(i * 12 + 1), y: point.y, width: 1, height: frame.height))
        }
        context.setAlpha(0.65)
        for i in 0..<quotes {
            context.fill(CGRect(x: left + CGFloat((level + i) * 12 + 1), y: point.y, width: 3, height: frame.height))
        }
        context.restoreGState()
        super.draw(at: point, in: context)
    }
}
