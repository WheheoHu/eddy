import SwiftUI
import UIKit
import WebKit
import os

/// Zero when the reader fills the available space, one when the list is
/// open. Interpolate the distance first so a tap and a drag use the same
/// two phases, including when a short drag reverses.
struct PaneControlTransition: ViewModifier, Animatable {
    enum Surface { case reader, list }
    var cover: CGFloat
    let surface: Surface
    var top = false
    var drawer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var animatableData: CGFloat {
        get { cover }
        set { cover = newValue }
    }

    static func reveal(_ surface: Surface, at cover: CGFloat) -> CGFloat {
        let phase = surface == .reader ? 1 - cover / 0.36 : (cover - 0.42) / 0.58
        let t = min(1, max(0, phase))
        return t * t * (3 - 2 * t)
    }

    func body(content: Content) -> some View {
        let amount = Self.reveal(surface, at: cover)
        let retreat = reduceMotion ? 0 : 1 - amount
        // Glass buttons carried offscreen by an iPad drawer can keep
        // stale hit regions on return. Reinsert them as the drawer opens.
        // The fixed phone dock stays mounted throughout the gesture.
        if !drawer || amount > 0 {
            content
                .opacity(amount)
                .scaleEffect(1 - 0.12 * retreat, anchor: top ? .top : .bottom)
                .offset(y: (top ? -12 : 18) * retreat)
                .transition(.identity)
        }
    }
}

struct DockIconButtonStyle: ButtonStyle {
    var size = Theme.paneControlSize

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 19, weight: .medium))
            .frame(width: size, height: size)
            .contentShape(Circle())
    }
}

struct PaneDock<Content: View>: View, Animatable {
    @Environment(\.paneInsets) private var insets
    @Environment(\.duoSplit) private var split
    var side: CGFloat = 0
    @ViewBuilder let content: (CGFloat) -> Content

    // Interpolate progress itself so taps and snap-back use the same handoff as a drag.
    var animatableData: CGFloat {
        get { side }
        set { side = newValue }
    }

    var body: some View {
        PaneControls { content(min(1, max(0, side))) }
            .labelStyle(.iconOnly)
            .frame(maxWidth: 432)
            .frame(height: Theme.paneControlSize)
            .padding(.horizontal, split ? 18 : 12)
            .padding(.bottom, split ? max(18, insets.bottom + 6) : insets.bottom + 6)
    }
}

struct PaneColumnBars: ViewModifier {
    @Environment(\.paneControlsOnRail) private var onRail
    @Environment(\.readerTrackpad) private var trackpad
    @Environment(\.duoSplit) private var split
    @Environment(\.duoStatusWidth) private var statusWidth
    @Environment(\.paneInsets) private var insets
    let title: String
    let visible: Bool
    var isList = false
    var onSidebar: (() -> Void)?
    var searching = false
    var toggleSearch: (() -> Void)?

    func body(content: Content) -> some View {
        let compact = statusWidth > 0 && !trackpad
        let showButtons = !onRail || trackpad
        let hasDock = !onRail && !(trackpad && isList)
        let top = compact ? max(6, (insets.top - 46) / 2) : (trackpad ? 6 : max(split ? 18 : 6, insets.top + 6))
        content
            .paneBar(edge: .top, pinnedTitle: isList) {
                HStack(spacing: 12) {
                    if showButtons, let onSidebar {
                        Button("Sidebar", systemImage: "sidebar.left", action: onSidebar)
                            .labelStyle(.iconOnly)
                            .paneButton(scale: 0.92)
                    }
                    Text(title)
                        .font(.system(size: compact ? 23 : (isList ? 32 : 28), weight: isList || compact ? .semibold : .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, minHeight: isList ? 46 : 40, alignment: .leading)
                    if showButtons, let toggleSearch {
                        Button(searching ? "Close Search" : "Search", systemImage: searching ? "xmark" : "magnifyingglass", action: toggleSearch)
                            .labelStyle(.iconOnly)
                            .paneButton(scale: 0.92)
                    }
                }
                .padding(.leading, !showButtons || onSidebar == nil ? 20 : (compact || split ? 18 : 12))
                .padding(.trailing, compact && isList ? statusWidth : 16)
                .accessibilityHidden(!visible)
                .padding(.top, top)
                .padding(.bottom, isList && !compact ? 12 : 4)
            }
            // Reserve the same scroll clearance with a shared or per-column dock.
            .paneBar(edge: .bottom) {
                Color.clear.frame(height: insets.bottom + (hasDock ? Theme.paneControlSize + (split ? 24 : 12) : 0))
                    .allowsHitTesting(false)
            }
    }
}

/// The dismissal area spans all panes, including the adjacent columns on
/// iPad. Only the confirmation capsule itself receives taps through it.
private struct ReadConfirmationKey: PreferenceKey {
    struct Target {
        let bounds: Anchor<CGRect>
        let cancel: () -> Void
    }

    static var defaultValue: Target? { nil }

    static func reduce(value: inout Target?, nextValue: () -> Target?) {
        value = value ?? nextValue()
    }
}

extension View {
    func dismissReadConfirmationOnOutsideTap() -> some View {
        overlayPreferenceValue(ReadConfirmationKey.self) { target in
            if let target {
                GeometryReader { proxy in
                    let outside = Path { path in
                        path.addRect(CGRect(origin: .zero, size: proxy.size))
                        path.addPath(Capsule().path(in: proxy[target.bounds]))
                    }
                    Color.clear
                        .contentShape(outside, eoFill: true)
                        .onTapGesture(perform: target.cancel)
                        .accessibilityHidden(true)
                }
                .ignoresSafeArea(.container)
                .transition(.identity)
            }
        }
    }
}

struct ReadConfirmation: View {
    let title: LocalizedStringKey
    var count: UInt32?
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        Button(action: confirm) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                if let count {
                    Text(count.formatted())
                        .font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 6)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(Theme.track, in: Capsule())
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(count.map { $0.formatted() } ?? "")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(named: "Cancel", cancel)
        .accessibilityAction(.escape, cancel)
        .anchorPreference(key: ReadConfirmationKey.self, value: .bounds) { .init(bounds: $0, cancel: cancel) }
    }
}

/// Lock to the initial horizontal direction. Vertical scroll, text selection and
/// zoomed PDF panning stay with their own recognizers.
struct PaneSwipe: UIGestureRecognizerRepresentable {
    static let browserEdge: CGFloat = 30

    static func yieldsToBrowser(x: CGFloat, canGoBack: Bool) -> Bool {
        canGoBack && (0...browserEdge).contains(x)
    }

    var leftEdgeOnly = false
    var enabled = true
    let update: (CGFloat) -> Void
    let finish: (_ distance: CGFloat, _ commit: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(leftEdgeOnly: leftEdgeOnly)
    }

    static func commits(distance: CGFloat, velocity: CGFloat) -> Bool {
        let flick = abs(distance) > 44 && abs(velocity) > 550 && distance * velocity > 0
        let reversing = abs(velocity) > 110 && distance * velocity < 0
        return !reversing && (abs(distance) > 80 || flick)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: nil).x
        let distance = context.coordinator.right ? max(dx, 0) : min(dx, 0)
        switch pan.state {
        case .began:
            let log = MobilePerformance.signposter
            context.coordinator.interval = log.beginInterval("Pane drag", id: log.makeSignpostID())
            update(distance)
        case .changed: update(distance)
        case .ended, .cancelled, .failed:
            if let interval = context.coordinator.interval {
                MobilePerformance.signposter.endInterval("Pane drag", interval)
                context.coordinator.interval = nil
            }
            if pan.state == .ended {
                finish(distance, Self.commits(distance: distance, velocity: pan.velocity(in: nil).x))
            } else {
                finish(0, false)
            }
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let leftEdgeOnly: Bool
        var right = true
        var interval: OSSignpostIntervalState?

        init(leftEdgeOnly: Bool) { self.leftEdgeOnly = leftEdgeOnly }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: nil)
            right = speed.x > 0
            return (!leftEdgeOnly || right) && abs(speed.x) > abs(speed.y) * 1.4
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Gallery reserves this strip before the album's pager starts
            // tracking. A short drag must leave the current photo in place.
            if leftEdgeOnly {
                guard let window = touch.window else { return false }
                return touch.location(in: window).x <= window.bounds.minX + 24
            }
            var view = touch.view
            var horizontalScroll = false
            while let node = view {
                if node is UISegmentedControl { return false }
                if let web = node as? WKWebView {
                    let x = touch.location(in: web).x - web.bounds.minX
                    if (0...PaneSwipe.browserEdge).contains(x) {
                        return !PaneSwipe.yieldsToBrowser(x: x, canGoBack: web.canGoBack)
                    }
                }
                if let text = node as? UITextView, text.selectedRange.length > 0 { return false }
                if let scroll = node as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 2 {
                    horizontalScroll = true
                }
                view = node.superview
            }
            return !horizontalScroll
        }

        // Resolve the axis once. A thumb moving in a shallow arc across a pane
        // shouldn't also scroll the content or expand the reading tools.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer
        }
    }
}
