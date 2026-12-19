import SwiftUI
import UIKit

/// Both entry points and the open article observe the same preferences.
struct ReaderTypographyPreferences: DynamicProperty {
    @AppStorage("reader.fontSize") private var fontSize = 17.0
    @AppStorage("reader.lineHeight") private var lineHeight = 1.38
    @AppStorage("reader.serif") private var serif = true
    @AppStorage("reader.wenKai") private var wenKai = true
    @AppStorage("reader.weight") private var weight = ReaderWeight.regular
    @AppStorage("reader.tracking") private var tracking = 0.0
    @AppStorage("reader.paragraphSpacing") private var paragraphSpacing = 0.8
    @AppStorage("reader.cjkLatinSpacing") private var mixedSpacing = true

    var style: ReaderTypography {
        ReaderTypography(size: fontSize, lineHeight: lineHeight, serif: serif, wenKai: wenKai,
                         weight: weight, tracking: tracking, paragraphSpacing: paragraphSpacing,
                         mixedSpacing: mixedSpacing)
    }

    func apply(_ style: ReaderTypography) {
        fontSize = style.size
        lineHeight = style.lineHeight
        serif = style.serif
        wenKai = style.wenKai
        weight = style.weight
        tracking = style.tracking
        paragraphSpacing = style.paragraphSpacing
        mixedSpacing = style.mixedSpacing
    }
}

struct TypographySettings: View {
    private var preferences = ReaderTypographyPreferences()

    var body: some View {
        TypographyPanel(style: preferences.style, apply: preferences.apply)
    }
}

struct TypographyPanel: View {
    @State var style: ReaderTypography
    let apply: (ReaderTypography) -> Void
    @State private var dragging = false
    @State private var license = false
    @AppStorage("reader.appearance") private var appearance = MobileAppearance.system
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Keep the sliders still as the preview reflows. On short screens
        // the two scrollable regions sit side by side.
        GeometryReader { geo in
            let wide = geo.size.width >= 600 && geo.size.height < 450
            let layout = wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                TypographySample(style: style)
                    .frame(width: wide ? geo.size.width * 0.42 : nil,
                           height: wide ? nil : min(geo.size.height * 0.35, geo.size.width > 480 ? 146 : 176))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.outline))
                    .environment(\.colorScheme, appearance.scheme ?? scheme)
                controls
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 20)
        .frame(maxWidth: 760)
        // Preview each step, but reflow long documents only when the thumb lifts.
        .onChange(of: style) { if !dragging { apply(style) } }
        .onChange(of: dragging) { if !dragging { apply(style) } }
        .onDisappear { if dragging { apply(style) } }
        .sheet(isPresented: $license) { WenKaiLicense() }
    }

    private var controls: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 0) {
                    LabeledContent("Latin") {
                        Picker("Latin", selection: $style.serif) {
                            Text("Serif").tag(true)
                            Text("Sans Serif").tag(false)
                        }
                        .labelsHidden()
                    }
                    .frame(minHeight: 44)
                    Hairline()
                    LabeledContent("Chinese") {
                        Picker("Chinese", selection: $style.wenKai) {
                            Text("LXGW WenKai").tag(true)
                            Text("System").tag(false)
                        }
                        .labelsHidden()
                    }
                    .frame(minHeight: 44)
                    Hairline()
                    LabeledContent("Weight") {
                        Picker("Weight", selection: $style.weight) {
                            ForEach(ReaderWeight.allCases, id: \.self) { weight in
                                Text(weight.rawValue).tag(weight)
                            }
                        }
                        .labelsHidden()
                    }
                    .frame(minHeight: 44)
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))

                VStack(spacing: 0) {
                    adjustment("Text size", $style.size, 13...28, step: 1, unit: "pt")
                    adjustment("Letter spacing", $style.tracking, -0.5...3, step: 0.1, unit: "pt")
                    adjustment("Line height", $style.lineHeight, 1.1...1.9, step: 0.02, unit: "×")
                    adjustment("Paragraph spacing", $style.paragraphSpacing, 0...1.8, step: 0.1, unit: "em")
                    Hairline().padding(.vertical, 8)
                    Toggle("Space between Chinese and Latin", isOn: $style.mixedSpacing)
                }
                .padding(16)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))

                HStack {
                    Button("Reset to Defaults") { style = ReaderTypography() }
                        .disabled(style == ReaderTypography())
                    Spacer()
                    Button("Font License") { license = true }
                }
                .font(.subheadline)
                .frame(minHeight: 44)
            }
            .padding(.bottom, 22)
        }
    }

    private func adjustment(_ title: LocalizedStringKey, _ value: Binding<CGFloat>,
                            _ range: ClosedRange<CGFloat>, step: CGFloat, unit: String) -> some View {
        let formatted = Double(value.wrappedValue).formatted(.number.precision(.fractionLength(0...2)))
        return VStack(spacing: 1) {
            HStack {
                Text(title)
                Spacer()
                Text("\(formatted) \(unit)").monospacedDigit().foregroundStyle(Theme.text2)
            }
            .accessibilityHidden(true)
            Slider(value: value, in: range, step: step) { Text(title) } onEditingChanged: { dragging = $0 }
                .labelsHidden()
                .accessibilityValue("\(formatted) \(unit)")
        }
        .padding(.vertical, 5)
    }
}

private struct TypographySample: UIViewRepresentable {
    let style: ReaderTypography

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.accessibilityIdentifier = "Typography.preview"
        view.isEditable = false
        view.isSelectable = false
        view.backgroundColor = Theme.uiPage
        view.contentInsetAdjustmentBehavior = .never
        view.textContainer.lineFragmentPadding = 0
        view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        let sample = NSMutableAttributedString(string: """
        清晨6点，Bluebird号缓缓驶出港湾。
        The sea was calm. 我在航海日志的第12页画下了远处的灯塔。
        """, attributes: [
            .font: style.font(size: style.size), .kern: style.tracking,
            .paragraphStyle: style.paragraph(), .foregroundColor: Theme.uiText1
        ])
        style.typeset(sample)
        view.attributedText = sample
    }
}

private struct WenKaiLicense: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("LXGW WenKai Lite").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.paneAction()
            }
            ScrollView {
                if let url = Bundle.main.url(forResource: "OFL", withExtension: "txt"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: text)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(22)
        .foregroundStyle(Theme.text1)
    }
}
