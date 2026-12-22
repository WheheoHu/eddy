import SwiftUI

@Observable final class PaneDrag {
    var distance: CGFloat = 0
}

/// Only presentation modifiers read the observable distance. Keep the pane
/// contents, gestures and reader session independent of per-frame changes.
struct PaneTrack {
    enum Place { case sidebar, list, reader }

    let drag: PaneDrag
    let place: Place
    let width: CGFloat
    let sidebar: CGFloat
    let canRead: Bool

    init(drag: PaneDrag, place: Place, width: CGFloat, sidebar: CGFloat = 0, canRead: Bool) {
        self.drag = drag
        self.place = place
        self.width = width
        self.sidebar = sidebar
        self.canRead = canRead
    }

    var offset: CGFloat {
        let origin: CGFloat = switch place {
        case .sidebar: sidebar
        case .list: 0
        case .reader: -width
        }
        let lower: CGFloat = place == .sidebar || !canRead ? 0 : -width
        let upper: CGFloat = place == .reader ? 0 : sidebar
        return min(upper, max(lower, origin + drag.distance))
    }

    var cover: CGFloat { 1 + min(0, offset) / width }
    var side: CGFloat { sidebar > 0 ? max(0, offset) / sidebar : 0 }
}

struct PaneBackdrop: View {
    let drag: PaneDrag
    let place: PaneTrack.Place

    var body: some View {
        let resting = place == .reader ? Theme.page : (place == .list ? Theme.list : Theme.well)
        (drag.distance == 0 ? resting : Theme.well).ignoresSafeArea()
    }
}

struct ReaderDepth: ViewModifier {
    let track: PaneTrack?
    let compact: Bool

    func body(content: Content) -> some View {
        let amount = track?.cover ?? 0
        content
            .scaleEffect(1 - (compact ? 0.04 : 0.03) * amount)
            .clipShape(RoundedRectangle(cornerRadius: (compact ? 14 : 12) * amount, style: .continuous))
            .overlay(Theme.scrim.opacity(amount).allowsHitTesting(false))
    }
}

struct ListDepth: ViewModifier {
    let track: PaneTrack

    func body(content: Content) -> some View {
        let amount = track.side
        let shape = RoundedRectangle(cornerRadius: 12 * amount, style: .continuous)
        let scale = 1 - 0.03 * amount
        content
            .scaleEffect(scale)
            .clipShape(shape)
            .overlay(Theme.scrim.opacity(amount * 0.65).allowsHitTesting(false))
            // Cast the shadow from a simple surface, not the scroll view and glass.
            .background {
                shape.fill(Theme.list)
                    .shadow(color: .black.opacity(0.14 * track.cover), radius: 14, x: 4)
                    .scaleEffect(scale)
            }
            .background(Theme.well)
    }
}

struct PaneOffset: ViewModifier {
    let track: PaneTrack
    var sidebar = false

    func body(content: Content) -> some View {
        content.offset(x: sidebar ? (track.side - 1) * track.sidebar : track.offset)
    }
}

struct DrawerBackground: View {
    let track: PaneTrack

    var body: some View {
        Theme.list.shadow(color: .black.opacity(0.18 * track.cover), radius: 16, x: 4)
    }
}

struct SlidingControls: ViewModifier {
    let track: PaneTrack?
    let surface: PaneControlTransition.Surface
    var top = false
    var drawer = false

    func body(content: Content) -> some View {
        let cover = track?.cover ?? (surface == .reader ? 0 : 1)
        content.modifier(PaneControlTransition(cover: cover, surface: surface, top: top, drawer: drawer))
    }
}
