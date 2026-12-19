import CoreText
import EddyKit
import UIKit

enum ReaderWeight: String, CaseIterable {
    case light = "Light"
    case regular = "Regular"
    case medium = "Medium"

    var system: UIFont.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        }
    }

    var postScriptName: String { "LXGWWenKaiLite-\(rawValue)" }

    /// Register the original faces for this process only, on first use.
    private static let registerWenKai: Void = {
        for weight in allCases {
            if let url = Bundle.main.url(forResource: weight.postScriptName, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    func chineseFont(size: CGFloat) -> UIFont? {
        _ = Self.registerWenKai
        return UIFont(name: postScriptName, size: size)
    }
}

struct ReaderTypography: Equatable {
    var size: CGFloat = 17
    var lineHeight: CGFloat = 1.38
    var serif = true
    var wenKai = true
    var weight = ReaderWeight.regular
    var tracking: CGFloat = 0
    var paragraphSpacing: CGFloat = 0.8
    var mixedSpacing = true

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
                guard wenKai else { continue }
                text.enumerateAttribute(.font, in: range, options: .longestEffectiveRangeNotRequired) { value, sub, _ in
                    guard let font = value as? UIFont else { return }
                    let traits = font.fontDescriptor.symbolicTraits
                    guard !traits.contains(.traitMonoSpace) else { return }
                    let face = traits.contains(.traitBold) ? ReaderWeight.medium : weight
                    guard let chinese = faces[font] ?? face.chineseFont(size: font.pointSize) else { return }
                    faces[font] = chinese
                    text.addAttribute(.font, value: chinese, range: sub)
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
