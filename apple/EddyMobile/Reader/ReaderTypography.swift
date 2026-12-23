import CoreText
import EddyKit
import UIKit

enum ReaderWeight: String, CaseIterable {
    case light = "Light"
    case regular = "Regular"
    case medium = "Medium"
    case bold = "Bold"

    var system: UIFont.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .bold: .bold
        }
    }

    var axisValue: Int {
        switch self {
        case .light: 300
        case .regular: 400
        case .medium: 500
        case .bold: 700
        }
    }
}

enum ReaderChineseFont: String, CaseIterable {
    case wenKai, sourceHanSerif, system

    var title: String {
        switch self {
        case .wenKai: "LXGW WenKai"
        case .sourceHanSerif: "Source Han Serif"
        case .system: "System"
        }
    }

    // Load only the family in use and register it for this process.
    private static let registerWenKai: Void = {
        for weight in [ReaderWeight.light, .regular, .medium] {
            if let url = Bundle.main.url(forResource: "LXGWWenKaiLite-\(weight.rawValue)", withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    private static let sourceHanDescriptor: UIFontDescriptor? = {
        guard let url = Bundle.main.url(forResource: "SourceHanSerifCN-VF", withExtension: "otf") else { return nil }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return UIFont(name: "SourceHanSerifCNVF-ExtraLight", size: 17)?.fontDescriptor
    }()

    func font(size: CGFloat, weight: ReaderWeight) -> UIFont? {
        switch self {
        case .system:
            return nil
        case .wenKai:
            _ = Self.registerWenKai
            let face = weight == .bold ? ReaderWeight.medium : weight
            return UIFont(name: "LXGWWenKaiLite-\(face.rawValue)", size: size)
        case .sourceHanSerif:
            guard let base = Self.sourceHanDescriptor else { return nil }
            let axis: NSNumber = 0x77676874 // OpenType wght
            let descriptor = base.addingAttributes([
                UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [axis: weight.axisValue]
            ])
            return UIFont(descriptor: descriptor, size: size)
        }
    }
}

struct ReaderTypography: Equatable {
    var size: CGFloat = 17
    var lineHeight: CGFloat = 1.38
    var serif = true
    var chinese = ReaderChineseFont.wenKai
    var weight = ReaderWeight.regular
    var tracking: CGFloat = 0
    var paragraphSpacing: CGFloat = 0.8
    var mixedSpacing = true
    var margin: ReaderPageMargin = .defaultPreset

    func font(size: CGFloat, bold: Bool = false) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .bold : weight.system)
        guard serif, let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    func paragraph() -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = lineHeight
        paragraph.paragraphSpacing = size * paragraphSpacing
        return paragraph
    }

    /// Use the same UTF-16 spans as the Mac reader. Never insert characters
    /// into the document, or reading positions and links would shift.
    func typeset(_ text: NSMutableAttributedString) {
        let string = text.string
        guard string.utf16.contains(where: { $0 >= 0x2E80 && $0 != 0xFFFC }) else { return }
        var faces: [UIFont: UIFont] = [:]
        for span in typographySpans(text: string) {
            let range = NSRange(location: Int(span.start), length: Int(span.end - span.start))
            guard range.length > 0, NSMaxRange(range) <= text.length else { continue }
            switch span.kind {
            case .cjk:
                guard chinese != .system else { continue }
                text.enumerateAttribute(.font, in: range, options: .longestEffectiveRangeNotRequired) { value, sub, _ in
                    guard let font = value as? UIFont else { return }
                    let traits = font.fontDescriptor.symbolicTraits
                    guard !traits.contains(.traitMonoSpace) else { return }
                    let face = traits.contains(.traitBold) ? ReaderWeight.bold : weight
                    guard let replacement = faces[font] ?? chinese.font(size: font.pointSize, weight: face) else { return }
                    faces[font] = replacement
                    text.addAttribute(.font, value: replacement, range: sub)
                    if chinese == .wenKai && face == .bold {
                        // WenKai Lite ends at Medium. A negative stroke percentage
                        // keeps the fill and adds weight without changing advances.
                        text.addAttribute(.strokeWidth, value: -1.8, range: sub)
                    }
                    if traits.contains(.traitItalic) { text.addAttribute(.obliqueness, value: 0.14, range: sub) }
                }
            case .squeeze, .gap:
                guard span.kind != .gap || mixedSpacing,
                      let font = text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont,
                      !font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) else { continue }
                let adjustment = font.pointSize * (span.kind == .gap ? 0.25 : -0.5)
                text.addAttribute(.kern, value: tracking + adjustment, range: range)
            }
        }
    }
}
