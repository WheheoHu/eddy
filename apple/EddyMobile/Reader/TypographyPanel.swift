import EddyKit
import SwiftUI
import UIKit

/// Both entry points and the open article observe the same preferences.
struct ReaderTypographyPreferences: DynamicProperty {
    @AppStorage("reader.fontSize") private var fontSize = 17.0
    @AppStorage("reader.lineHeight") private var lineHeight = 1.38
    @AppStorage("reader.serif") private var serif = true
    @AppStorage("reader.wenKai") private var usedWenKai = true
    @AppStorage("reader.chineseFont") private var chineseFont: String?
    @AppStorage("reader.weight") private var weight = ReaderWeight.regular
    @AppStorage("reader.tracking") private var tracking = 0.0
    @AppStorage("reader.paragraphSpacing") private var paragraphSpacing = 0.8
    @AppStorage("reader.cjkLatinSpacing") private var mixedSpacing = true

    @AppStorage(ReaderPageMargin.storageKey) private var pageMargin = ReaderPageMargin.defaultPreset

    var style: ReaderTypography {
        let chinese = chineseFont.flatMap(ReaderChineseFont.init(rawValue:)) ?? (usedWenKai ? .wenKai : .system)
        return ReaderTypography(size: fontSize, lineHeight: lineHeight, serif: serif, chinese: chinese,
                                weight: weight, tracking: tracking, paragraphSpacing: paragraphSpacing,
                                mixedSpacing: mixedSpacing, margin: pageMargin)
    }

    func apply(_ style: ReaderTypography) {
        fontSize = style.size
        lineHeight = style.lineHeight
        serif = style.serif
        chineseFont = style.chinese.rawValue
        weight = style.weight
        tracking = style.tracking
        paragraphSpacing = style.paragraphSpacing
        mixedSpacing = style.mixedSpacing
        pageMargin = style.margin
    }
}

struct TypographySettings: View {
    var appScheme: ColorScheme?
    private var preferences = ReaderTypographyPreferences()
    @AppStorage("app.appearance") private var appAppearance = MobileAppearance.system
    @Environment(\.colorScheme) private var inheritedScheme
    @State private var systemScheme: ColorScheme?

    var body: some View {
        // A sheet opened from Comfort inherits light traits even in a dark app.
        TypographyPanel(style: preferences.style, apply: preferences.apply,
                        appScheme: appScheme ?? appAppearance.scheme ?? systemScheme ?? inheritedScheme)
            .background(SceneAppearance(scheme: $systemScheme).allowsHitTesting(false))
    }
}

struct TypographyPanel: View {
    @State var style: ReaderTypography
    let apply: (ReaderTypography) -> Void
    let appScheme: ColorScheme
    @State private var dragging = false
    @State private var license = false
    @AppStorage("reader.appearance") private var appearance = ReaderAppearance.auto

    var body: some View {
        // Keep the sliders still as the preview reflows. On short screens
        // the two scrollable regions sit side by side.
        GeometryReader { geo in
            let wide = geo.size.width >= 600 && geo.size.height < 450
            let layout = wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 12))
            layout {
                TypographySample(style: style, appearance: appearance, appScheme: appScheme)
                    .frame(width: wide ? geo.size.width * 0.42 : nil,
                           height: wide ? nil : min(geo.size.height * 0.35, geo.size.width > 480 ? 146 : 176))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.outline))
                    .padding(.horizontal, 20)
                controls
            }
        }
        .padding(.top, 8)
        .frame(maxWidth: 760)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        // Preview each step, but reflow long documents only when the thumb lifts.
        .onChange(of: style) { if !dragging { apply(style) } }
        .onChange(of: dragging) { if !dragging { apply(style) } }
        .onDisappear { if dragging { apply(style) } }
        .sheet(isPresented: $license) { ReaderFontLicenses() }
    }

    private var controls: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Page Margin")
                    HStack(spacing: 2) {
                        ForEach(ReaderPageMargin.allCases) { margin in
                            Button {
                                style.margin = margin
                            } label: {
                                Text(margin.label)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.68)
                                    .padding(.horizontal, 3)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .foregroundStyle(style.margin == margin ? Color.white : Theme.text1)
                                    .background(style.margin == margin ? Theme.accent : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(style.margin == margin ? .isSelected : [])
                        }
                    }
                    .padding(3)
                    .background(Theme.track, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(.vertical, 4)
            }
            Section {
                LabeledContent("Latin") {
                    Picker("Latin", selection: $style.serif) {
                        Text("Serif").tag(true)
                        Text("Sans Serif").tag(false)
                    }
                    .labelsHidden()
                }
                .frame(minHeight: 44)
                HStack(spacing: 8) {
                    Text("Chinese").lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Chinese", selection: $style.chinese) {
                            ForEach(ReaderChineseFont.allCases, id: \.self) { family in
                                Text(family.title).tag(family)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 5) {
                            Text(style.chinese.title)
                                .lineLimit(1)
                                .allowsTightening(true)
                                .minimumScaleFactor(0.68)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                        .padding(.trailing, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Chinese")
                    .accessibilityValue(style.chinese.title)
                    .accessibilityIdentifier("Typography.chinese")
                }
                .frame(minHeight: 44)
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
            Section {
                adjustment("Text size", $style.size, 13...28, step: 1, unit: "pt")
                adjustment("Letter spacing", $style.tracking, -0.5...3, step: 0.1, unit: "pt")
                adjustment("Line height", $style.lineHeight, 1.1...1.9, step: 0.02, unit: "×")
                adjustment("Paragraph spacing", $style.paragraphSpacing, 0...1.8, step: 0.1, unit: "em")
                Toggle("Space between Chinese and Latin", isOn: $style.mixedSpacing)
            }
            Section {
                Button("Reset to Defaults") { style = ReaderTypography() }
                    .disabled(style == ReaderTypography())
                Button("Font License") { license = true }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .contentMargins(.top, 0, for: .scrollContent)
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

struct TypographySample: UIViewRepresentable {
    let style: ReaderTypography
    let appearance: ReaderAppearance
    let appScheme: ColorScheme

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.accessibilityIdentifier = "Typography.preview"
        view.isEditable = false
        view.isSelectable = false
        view.contentInsetAdjustmentBehavior = .never
        view.textContainer.lineFragmentPadding = 0
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let inset = style.margin.compactSideInset * 0.8
        view.textContainerInset = UIEdgeInsets(top: 12, left: inset, bottom: 12, right: inset)
        let scheme = appearance.scheme ?? appScheme
        let palette = appearance.palette(for: appScheme)
        view.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        view.backgroundColor = palette.page
        let sample = NSMutableAttributedString(string: """
        清晨6点，Bluebird号缓缓驶出港湾。
        The sea was calm. 我在航海日志的第12页画下了远处的灯塔。
        """, attributes: [
            .font: style.font(size: style.size), .kern: style.tracking,
            .paragraphStyle: style.paragraph(), .foregroundColor: palette.ink
        ])
        style.typeset(sample)
        view.attributedText = sample
    }
}

private struct ReaderFontLicenses: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sourceHan = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Font Licenses").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.paneAction()
            }
            Picker("Font", selection: $sourceHan) {
                Text("LXGW WenKai Lite").tag(false)
                Text("Source Han Serif").tag(true)
            }
            .pickerStyle(.segmented)
            ScrollView {
                if let url = Bundle.main.url(forResource: sourceHan ? "SourceHanSerif-OFL" : "OFL", withExtension: "txt"),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(verbatim: text)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
            .id(sourceHan)
        }
        .padding(22)
        .foregroundStyle(Theme.text1)
    }
}
