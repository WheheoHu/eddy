import Combine
import PDFKit
import SwiftUI
import WebKit

/// Drive the actual viewport. The trackpad has no content or scroll position
/// of its own, so direct touches, the scrubber and inertial scrolling agree.
@MainActor
final class DuoScrollDriver {
    private weak var moving: UIScrollView?
    private var timer: CADisplayLink?
    private var lastTime: CFTimeInterval = 0
    private var velocity: CGFloat = 0

    static func range(_ view: UIScrollView) -> ClosedRange<CGFloat> {
        let start = -view.adjustedContentInset.top
        return start...max(start, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
    }

    static func fraction(_ view: UIScrollView) -> Double {
        let bounds = range(view)
        let length = bounds.upperBound - bounds.lowerBound
        guard length > 0 else { return 1 }
        return min(1, max(0, (view.contentOffset.y - bounds.lowerBound) / length))
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        moving = nil
    }

    func seek(_ fraction: Double, in view: UIScrollView) {
        stop()
        let bounds = Self.range(view)
        let y = bounds.lowerBound + (bounds.upperBound - bounds.lowerBound) * fraction
        move(y - view.contentOffset.y, in: view)
    }

    func beginScrubbing(_ view: UIScrollView) {
        stop()
        view.stopScrollingAndZooming()
        // Resolve offscreen height estimates once per drag for short text.
        // Keep long documents lazy to avoid blocking the gesture.
        if let text = view as? ArticleTextView.ReaderTextView, text.textStorage.length <= 32_000,
           let manager = text.textLayoutManager {
            manager.ensureLayout(for: manager.documentRange)
            text.layoutIfNeeded()
        }
    }

    @discardableResult
    func move(_ delta: CGFloat, in view: UIScrollView) -> Bool {
        guard !view.isTracking, !view.isZooming else { return false }
        let bounds = Self.range(view)
        let y = min(bounds.upperBound, max(bounds.lowerBound, view.contentOffset.y + delta))
        guard y != view.contentOffset.y else { return false }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
        if let text = view as? ArticleTextView.ReaderTextView,
           let coordinator = text.delegate as? ArticleTextView.Coordinator {
            coordinator.report(text)
        }
        return true
    }

    func coast(_ speed: CGFloat, in view: UIScrollView) {
        stop()
        guard abs(speed) > 40 else { return }
        velocity = speed
        moving = view
        lastTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        timer = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let view = moving, view.window != nil, !view.isDragging, !view.isDecelerating else {
            stop()
            return
        }
        // UIKit's deceleration rate is per millisecond. Integrate over the
        // elapsed frame time so 60 and 120 Hz displays travel the same distance.
        let dt = min(0.05, max(0, link.targetTimestamp - lastTime))
        lastTime = link.targetTimestamp
        guard dt > 0 else { return }
        let decay = -1000 * log(UIScrollView.DecelerationRate.normal.rawValue)
        let next = velocity * exp(-decay * dt)
        let distance = (velocity - next) / decay
        velocity = next
        if abs(next) < 8 || !move(distance, in: view) { stop() }
    }
}

private struct PadSurface: UIViewRepresentable {
    let driver: DuoScrollDriver
    let scroll: () -> UIScrollView?
    let turn: (Bool) -> Void

    final class TouchArea: UIView {
        var pad: PadSurface
        init(_ pad: PadSurface) {
            self.pad = pad
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
            for direction: UISwipeGestureRecognizer.Direction in [.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
                swipe.numberOfTouchesRequired = 2
                swipe.direction = direction
                addGestureRecognizer(swipe)
            }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            pad.driver.stop()
            pad.scroll()?.stopScrollingAndZooming()
            super.touchesBegan(touches, with: event)
        }

        @objc private func panned(_ gesture: UIPanGestureRecognizer) {
            guard let scroll = pad.scroll() else { return }
            switch gesture.state {
            case .began, .changed:
                pad.driver.move(-gesture.translation(in: self).y, in: scroll)
                gesture.setTranslation(.zero, in: self)
            case .ended:
                pad.driver.coast(-gesture.velocity(in: self).y, in: scroll)
            default: pad.driver.stop()
            }
        }

        @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
            pad.driver.stop()
            pad.turn(gesture.direction == .left)
        }
    }

    func makeUIView(context: Context) -> TouchArea { TouchArea(self) }
    func updateUIView(_ view: TouchArea, context: Context) { view.pad = self }
    static func dismantleUIView(_ view: TouchArea, coordinator: ()) { view.pad.driver.stop() }
}

@MainActor @Observable
final class WebScrollProgress {
    private(set) var fraction = 0.0
    @ObservationIgnored private weak var observed: UIScrollView?
    @ObservationIgnored private var observation: AnyCancellable?

    func attach(_ view: UIScrollView?) {
        guard observed !== view || (view == nil && observation != nil) else { return }
        observation = nil
        observed = view
        guard let view else { return }
        fraction = DuoScrollDriver.fraction(view)
        observation = view.publisher(for: \.contentOffset).map { _ in () }
            .merge(with: view.publisher(for: \.contentSize).map { _ in () },
                   view.publisher(for: \.bounds).map { _ in () })
            .receive(on: RunLoop.main)
            .compactMap { [weak view] in view.map { DuoScrollDriver.fraction($0) } }
            .removeDuplicates()
            .sink { [weak self] in self?.fraction = $0 }
    }
}

struct DuoTrackpad: View {
    let session: ReadingSession
    let web: BrowserPage?
    let viewport: () -> UIView?
    let actions: AnyView
    let turn: (Bool) -> Void
    let confirming: Bool
    let checked: Bool
    let hold: () -> Void
    let confirm: () -> Void
    let cancel: () -> Void
    @Environment(\.paneInsets) private var insets
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var driver = DuoScrollDriver()
    @State private var webProgress = WebScrollProgress()

    private func scroll() -> UIScrollView? {
        if let web { return web.view.scrollView }
        let view = viewport()
        if let pdf = view as? PDFView { return pdf.readingScrollView }
        return view as? UIScrollView
    }

    private var pageCount: Int? {
        guard web == nil, session.showsPDF, let pdf = session.pdf, pdf.pageCount > 0 else { return nil }
        return pdf.pageCount
    }

    private var fraction: Double {
        if web != nil { return webProgress.fraction }
        if let pageCount { return pageCount == 1 ? 1 : Double(session.page) / Double(pageCount - 1) }
        return min(1, max(0, session.progress))
    }

    private func seek(_ value: Double) {
        driver.stop()
        if let pageCount {
            let index = Int((value * Double(pageCount - 1)).rounded())
            if index != session.page { session.showPage(index) }
        } else if let view = scroll() {
            driver.seek(value, in: view)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            actions
                .buttonStyle(DockIconButtonStyle())
                .labelStyle(.iconOnly)
                .foregroundStyle(Theme.text1)
                .tint(Theme.accent)
            PadSurface(driver: driver, scroll: scroll, turn: turn)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .fill(Theme.track)
                        .stroke(Theme.line, lineWidth: 1)
                }
                .overlay {
                    VStack(spacing: 14) {
                        Image(systemName: "chevron.up")
                        Image(systemName: "hand.draw").font(.system(size: 30, weight: .light))
                        Image(systemName: "chevron.down")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Reading trackpad")
                .accessibilityIdentifier("Duo.trackpad")
                .accessibilityHint("Swipe vertically to scroll. Swipe left or right with two fingers to change articles.")
                .accessibilityAdjustableAction { direction in
                    if let view = scroll() {
                        driver.stop()
                        driver.move(view.bounds.height * (direction == .increment ? 0.8 : -0.8), in: view)
                    }
                }
                .accessibilityAction(named: "Previous") { turn(false) }
                .accessibilityAction(named: "Next") { turn(true) }
            progress
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, max(10, insets.bottom))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
        .onChange(of: web?.view.scrollView, initial: true) { _, view in
            driver.stop()
            webProgress.attach(view)
        }
        .onChange(of: session.showsPDF) { driver.stop() }
        .onDisappear { driver.stop(); webProgress.attach(nil) }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            if !confirming {
                Slider(value: Binding(get: { fraction }, set: seek), in: 0...1) { editing in
                    if editing, let view = scroll() { driver.beginScrubbing(view) }
                }
                    .tint(Theme.accent)
                    .accessibilityLabel("Reading position")
                    .accessibilityIdentifier("Duo.scrubber")
                let value = pageCount.map { "\(session.page + 1) / \($0)" }
                    ?? fraction.formatted(.percent.precision(.fractionLength(0)))
                Group {
                    if checked {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                    } else {
                        Text(value)
                    }
                }
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.text1)
                .frame(minWidth: 48, minHeight: 44)
                .contentShape(Rectangle())
                .onLongPressGesture(minimumDuration: 0.45) { driver.stop(); hold() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Reading progress")
                .accessibilityValue(checked ? "Completed" : value)
                .accessibilityIdentifier("Duo.progress")
                .accessibilityAction(named: "Mark as Read", hold)
            } else {
                ReadConfirmation(title: "Mark as Read", confirm: confirm, cancel: cancel)
                    .frame(width: 154)
                    .paneGlass(interactive: true)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .trailing)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: Theme.paneControlSize)
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: confirming)
    }
}
