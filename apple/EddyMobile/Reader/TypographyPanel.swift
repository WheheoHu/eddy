import SwiftUI
import UIKit

struct TypographyPanel: View {
    @State var style: ReaderTypography
    let apply: (ReaderTypography) -> Void
    @State private var dragging = false
    @State private var license = false
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        VStack(spacing: 0) {
            if verticalSize != .compact { sample }
            ScrollView {
                VStack(spacing: 0) {
                    if verticalSize == .compact { sample }
                    LabeledContent("Latin") {
                        Picker("Latin", selection: $style.serif) {
                            Text("Serif").tag(true)
                            Text("Sans Serif").tag(false)
                        }
                        .labelsHidden()
                    }
                    .frame(minHeight: 44)
                    LabeledContent("Chinese") {
                        Picker("Chinese", selection: $style.wenKai) {
                            Text("LXGW WenKai").tag(true)
                            Text("System").tag(false)
                        }
                        .labelsHidden()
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
                    Hairline().padding(.vertical, 10)
                    adjustment("Text size", $style.size, 13...28, step: 1, unit: "pt")
                    adjustment("Letter spacing", $style.tracking, -0.5...3, step: 0.1, unit: "pt")
                    adjustment("Line height", $style.lineHeight, 1.1...1.9, step: 0.02, unit: "×")
                    adjustment("Paragraph spacing", $style.paragraphSpacing, 0...1.8, step: 0.1, unit: "em")
                    Toggle("Space between Chinese and Latin", isOn: $style.mixedSpacing)
                        .padding(.vertical, 8)
                    Hairline().padding(.vertical, 12)
                    HStack {
                        Button("Reset to Defaults") { style = ReaderTypography() }
                            .disabled(style == ReaderTypography())
                        Spacer()
                        Button("Font License") { license = true }
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
                .pickerStyle(.menu)
                .padding(.top, 8)
                .padding(.bottom, 22)
            }
        }
        .padding(.horizontal, 22)
        // Preview each step, but reflow long documents only when the thumb lifts.
        .onChange(of: style) { if !dragging { apply(style) } }
        .onChange(of: dragging) { if !dragging { apply(style) } }
        .onDisappear { if dragging { apply(style) } }
        .sheet(isPresented: $license) { WenKaiLicense() }
    }

    private var sample: some View {
        VStack(spacing: 0) {
            TypographySample(style: style)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            Hairline()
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
    func makeUIView(context: Context) -> UILabel {
        let view = UILabel()
        view.textColor = Theme.uiText1
        view.numberOfLines = 0
        return view
    }

    func updateUIView(_ view: UILabel, context: Context) {
        let paragraph = style.paragraph()
        paragraph.alignment = .center
        let sample = NSMutableAttributedString(string: "Moonrise at sea\n海上生明月，天涯共此时。", attributes: [
            .font: style.font(size: style.size), .kern: style.tracking, .paragraphStyle: paragraph
        ])
        style.typeset(sample)
        view.attributedText = sample
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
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
