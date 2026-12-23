import SwiftUI
import UIKit

/// Eddy's visual language ported to iOS/iPadOS: flat two-tone surfaces,
/// hairline rules, crisp square-ish corners,
/// paired with touch-sized controls (44pt minimum targets).
enum Theme {
    // Surfaces, left to right: each column slightly lighter than the last.
    static let side = Color(light: 0xECECEF, dark: 0x19191B)
    static let list = Color(light: 0xF6F6F7, dark: 0x202022)
    static let page = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let card = Color(light: 0xFFFFFF, dark: 0x242427)

    static let text1 = Color(light: 0x111113, dark: 0xF2F2F3)
    static let text2 = Color(light: 0x5F5F65, dark: 0xA6A6AC)
    static let text3 = Color(light: 0x77777D, dark: 0x7C7C83)

    static let line = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.10, darkAlpha: 0.10)
    static let outline = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.14, darkAlpha: 0.16)

    static let track = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.075, darkAlpha: 0.11)
    static let press = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.14, darkAlpha: 0.20)
    static let knob = Color(light: 0xFFFFFF, dark: 0x48484D)
    static let knobEdge = Color(light: 0x000000, dark: 0x000000, lightAlpha: 0.12, darkAlpha: 0.45)

    static let accent = Color(light: 0x1F5FBF, dark: 0x7DB0FF)
    static let star = Color(light: 0xD99A00, dark: 0xF2B93B)
    static let danger = Color(light: 0xC23A2B, dark: 0xFF7B6B)
    static let ok = Color(light: 0x2F9E5B, dark: 0x4FBF7C)
    static let warn = Color(light: 0xD98A1F, dark: 0xF0A63C)

    static let highlightFill = Color(light: 0xFFE58F, dark: 0x6B5200, lightAlpha: 0.55, darkAlpha: 0.55)
    static let scrim = Color(light: 0x000000, dark: 0x000000, lightAlpha: 0.20, darkAlpha: 0.45)
    static let well = Color(light: 0xA3A5AC, dark: 0x000000)

    static let paneControlSize: CGFloat = 50

    enum Radius {
        static let control: CGFloat = 8
        static let track: CGFloat = 9
        static let knob: CGFloat = 6.5
        static let row: CGFloat = 8
        static let card: CGFloat = 10
        static let cover: CGFloat = 6
    }

    static func uiColor(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> UIColor {
        UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            return uiColor(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        }
    }

    static func uiColor(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static let uiPage = uiColor(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let uiText1 = uiColor(light: 0x111113, dark: 0xF2F2F3)
    static let uiText2 = uiColor(light: 0x5F5F65, dark: 0xA6A6AC)
    static let uiText3 = uiColor(light: 0x77777D, dark: 0x7C7C83)
    static let uiAccent = uiColor(light: 0x1F5FBF, dark: 0x7DB0FF)
    static let uiCodeBg = uiColor(light: 0xF4F4F6, dark: 0x26262A)
    static let uiCodeBorder = uiColor(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.12)
    static let uiQuoteBar = uiColor(light: 0x1F5FBF, dark: 0x7DB0FF, lightAlpha: 0.45, darkAlpha: 0.55)
    static let uiHighlight = uiColor(light: 0xFFE58F, dark: 0x7D5E00, lightAlpha: 0.55, darkAlpha: 0.55)
    static let uiTranslationBg = uiColor(light: 0x1F5FBF, dark: 0x7DB0FF, lightAlpha: 0.055, darkAlpha: 0.09)
}

extension Color {
    init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        self.init(uiColor: Theme.uiColor(
            light: light,
            dark: dark,
            lightAlpha: CGFloat(lightAlpha),
            darkAlpha: CGFloat(darkAlpha)
        ))
    }

    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

struct Hairline: View {
    @Environment(\.displayScale) private var scale
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(width: vertical ? 1 / scale : nil, height: vertical ? nil : 1 / scale)
    }
}

struct FlatKeyButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(prominent ? Color.white : Theme.text1)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(
                fill(pressed: configuration.isPressed),
                in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .strokeBorder(prominent ? Color.clear : Theme.outline, lineWidth: 1)
            )
            .contentShape(Rectangle())
    }

    private func fill(pressed: Bool) -> Color {
        if prominent {
            return pressed ? Theme.accent.opacity(0.82) : Theme.accent
        }
        return pressed ? Theme.press : Theme.page
    }
}


enum Haptics {
    @MainActor static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    @MainActor static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

// Keep the scrollable surfaces flat. Only the controls above them use glass.
extension EnvironmentValues {
    @Entry var paneInsets = EdgeInsets()
    @Entry var readerPalette = ReaderPalette.standard
}

extension View {
    @ViewBuilder
    func paneBar<Bar: View>(edge: VerticalEdge, pinnedTitle: Bool = false, @ViewBuilder content: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            // The list's large title stays pinned. Use the uniform system
            // blur across its full height so a bold row can't show through it.
            safeAreaBar(edge: edge, spacing: 0, content: content)
                .scrollEdgeEffectStyle(pinnedTitle ? .hard : .soft, for: edge == .top ? .top : .bottom)
        } else {
            safeAreaInset(edge: edge, spacing: 0) {
                if pinnedTitle {
                    content().background(.bar)
                } else {
                    content().background(Theme.list)
                }
            }
        }
    }

    @ViewBuilder
    func paneGlass(interactive: Bool = false, visible: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(visible ? .regular.interactive(interactive) : .identity, in: Capsule())
        } else {
            background(visible ? Theme.card : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(visible ? Theme.outline : .clear))
        }
    }

    func paneButton(scale: CGFloat = 1) -> some View {
        buttonStyle(PaneIconButtonStyle(scale: scale))
    }

    @ViewBuilder
    func paneAction(prominent: Bool = false, enabled: Bool = true) -> some View {
        if #available(iOS 26, *), enabled {
            if prominent {
                buttonStyle(.glassProminent).controlSize(.large)
            } else {
                buttonStyle(.glass).controlSize(.large)
            }
        } else {
            buttonStyle(FlatKeyButtonStyle(prominent: prominent))
        }
    }
}

private struct PaneIconButtonStyle: ButtonStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        let size = Theme.paneControlSize * scale
        configuration.label
            .font(.system(size: 19 * scale, weight: .medium))
            .frame(width: size, height: size)
            .contentShape(Circle())
            .paneGlass(interactive: true)
    }
}

struct PaneControls<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8, content: content)
        } else {
            content()
        }
    }
}

/// Leave the selection lens, touch tracking and release animation to UIKit.
struct PanePicker<Value: Hashable>: UIViewRepresentable {
    let selection: Value
    struct Option {
        let value: Value
        let title: String
        let symbol: String?
    }
    let options: [Option]
    let select: (Value) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(select) }

    func makeUIView(context: Context) -> UISegmentedControl {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        let actions = options.map { option in
            var image = option.symbol.flatMap { UIImage(systemName: $0, withConfiguration: config) }
            // The Duo rail turns the native control so its selection lens
            // tracks a vertical drag. Keep the individual symbols upright.
            if context.environment.paneControlsOnRail, let icon = image {
                let size = CGSize(width: icon.size.height, height: icon.size.width)
                image = UIGraphicsImageRenderer(size: size).image { context in
                    context.cgContext.translateBy(x: 0, y: size.height)
                    context.cgContext.rotate(by: -.pi / 2)
                    icon.draw(at: .zero)
                }.withRenderingMode(.alwaysTemplate)
            }
            image?.accessibilityLabel = option.title
            return UIAction(title: option.title, image: image) { [weak coordinator = context.coordinator] _ in
                coordinator?.select(option.value)
            }
        }
        return UISegmentedControl(frame: .zero, actions: actions)
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        control.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        context.coordinator.select = select
        // A pane or scroll update must not reset the lens under the finger.
        if let index = options.firstIndex(where: { $0.value == selection }),
           !control.isTracking, control.selectedSegmentIndex != index {
            control.selectedSegmentIndex = index
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? CGFloat(options.count) * 64, height: Theme.paneControlSize)
    }

    final class Coordinator {
        var select: (Value) -> Void
        init(_ select: @escaping (Value) -> Void) { self.select = select }
    }
}

enum MobileAppearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum ReaderAppearance: String, CaseIterable {
    // Auto already uses "system" in the saved reader preference.
    case auto = "system", light, dark, comfort

    var title: String { self == .auto ? "Auto" : rawValue.capitalized }

    var scheme: ColorScheme? {
        switch self {
        case .auto: nil
        case .light, .comfort: .light
        case .dark: .dark
        }
    }

    var palette: ReaderPalette { palette(for: .light) }

    func palette(for appScheme: ColorScheme) -> ReaderPalette {
        guard self == .comfort else { return .standard }
        return appScheme == .dark ? .comfortDark : .comfort
    }
}

/// Shared by TextKit, the paper behind the page, and both Settings previews.
/// Standard colors resolve against the reader's own light or dark traits.
struct ReaderPalette: Equatable {
    let page, ink, secondary, muted, accent: UIColor
    let codeBackground, keyword, literal, highlight: UIColor

    var text: Color { Color(uiColor: ink) }
    var detail: Color { Color(uiColor: secondary) }
    var tint: Color { Color(uiColor: accent) }

    static let standard = Self(
        page: Theme.uiPage, ink: Theme.uiText1, secondary: Theme.uiText2, muted: Theme.uiText3,
        accent: Theme.uiAccent, codeBackground: Theme.uiCodeBg, keyword: .systemPurple,
        literal: .systemOrange, highlight: UIColor.systemYellow.withAlphaComponent(0.28)
    )

    static let comfort = Self(
        page: Theme.uiColor(0xEFF0D6), ink: Theme.uiColor(0x623B30),
        secondary: Theme.uiColor(0x725348), muted: Theme.uiColor(0x775D4D),
        accent: Theme.uiColor(0x44614C), codeBackground: Theme.uiColor(0xE5E6CB),
        keyword: Theme.uiColor(0x6B446A), literal: Theme.uiColor(0x804627),
        highlight: Theme.uiColor(0xEADDAA)
    )

    static let comfortDark = Self(
        page: Theme.uiColor(0xC8C9AE), ink: Theme.uiColor(0x3D221B),
        secondary: Theme.uiColor(0x52382F), muted: Theme.uiColor(0x5C463A),
        accent: Theme.uiColor(0x2E4A36), codeBackground: Theme.uiColor(0xBEBFA4),
        keyword: Theme.uiColor(0x522E52), literal: Theme.uiColor(0x693418),
        highlight: Theme.uiColor(0xC7BA7E)
    )
}

/// A full-screen reader's status-bar preference also affects its window
/// scene's traits. Read the underlying display for the System setting.
struct SceneAppearance: UIViewRepresentable {
    @Binding var scheme: ColorScheme?

    func makeUIView(context: Context) -> Observer {
        let view = Observer()
        view.update = { scheme = $0 }
        return view
    }

    func updateUIView(_ uiView: Observer, context: Context) {}

    final class Observer: UIView {
        var update: ((ColorScheme) -> Void)?
        private weak var observedScene: UIWindowScene?
        private var registration: (any UITraitChangeRegistration)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let registration { observedScene?.unregisterForTraitChanges(registration) }
            NotificationCenter.default.removeObserver(self, name: UIScene.didActivateNotification, object: observedScene)
            observedScene = window?.windowScene
            guard let scene = observedScene else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(sceneActivated(_:)),
                                                   name: UIScene.didActivateNotification, object: scene)
            registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (_: UIWindowScene, _: UITraitCollection) in self?.publish()
            }
            DispatchQueue.main.async { [weak self] in self?.publish() }
        }

        @objc private func sceneActivated(_ notification: Notification) { publish() }

        private func publish() {
            guard let observedScene else { return }
            update?(observedScene.screen.traitCollection.userInterfaceStyle == .dark ? .dark : .light)
        }
    }
}
