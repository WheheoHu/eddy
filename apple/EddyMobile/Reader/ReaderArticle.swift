import EddyKit
import UIKit

struct MobileTextStyle: Equatable {
    let typography: ReaderTypography
    let language: ReadingLanguage
    let translationRevision: Int
    var palette: ReaderPalette = .standard
}

/// Locations refer to the original block in UTF-16. Rendered list markers,
/// the header and the second half of a bilingual paragraph have no source offset.
struct ReaderArticle {
    struct Block {
        let id: String
        let range: NSRange
    }

    let text: NSAttributedString
    let blocks: [Block]

    func anchor(at location: Int) -> ReadingTarget? {
        var lo = 0
        var hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].range.location <= location { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let block = blocks[lo - 1]
        return ReadingTarget(block: block.id, offset: min(location - block.range.location, block.range.length))
    }

    func location(of target: ReadingTarget) -> Int? {
        guard let range = blocks.first(where: { $0.id == target.block })?.range else { return nil }
        return range.location + min(max(0, target.offset), max(0, range.length - 1))
    }
}

@MainActor
struct MobileArticleBuilder {
    let engine: EddyEngine
    let item: ItemView
    let style: MobileTextStyle
    let translations: [String: String]
    private let illustrations: MobileImageCache
    private let output = NSMutableAttributedString()
    private var size: CGFloat { style.typography.size }
    private var palette: ReaderPalette { style.palette }

    init(engine: EddyEngine, item: ItemView, style: MobileTextStyle, translation: TranslationView?,
         illustrations: MobileImageCache) {
        self.engine = engine
        self.item = item
        self.style = style
        self.illustrations = illustrations
        translations = style.language == .original ? [:] : translation?.segments ?? [:]
    }

    func build(_ doc: DocumentView) -> ReaderArticle {
        let source = item.mobileSource
        let meta = [source, item.author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ·   ")
        line(meta, .systemFont(ofSize: 13, weight: .semibold), palette.secondary, spacing: 8)
        let translatedTitle = translations["title"]
        let title = style.language == .translation ? translatedTitle ?? item.title : item.title
        line(title, style.typography.font(size: size * 1.57, bold: true), palette.ink, spacing: 16)
        if style.language == .bilingual, let translatedTitle, translatedTitle != title {
            line(translatedTitle, style.typography.font(size: size * 1.2, bold: true), palette.secondary)
        }

        var ranges: [ReaderArticle.Block] = []
        for block in doc.blocks {
            let start = output.length
            let paragraph = style.typography.paragraph()
            let inset = CGFloat(min(5, Int(block.quoteDepth) + Int(block.commentDepth))) * 12
            paragraph.firstLineHeadIndent = inset
            paragraph.headIndent = inset
            var range: NSRange?
            switch block.kind {
            case let .heading(level, runs):
                let scale = level <= 1 ? 1.38 : (level == 2 ? 1.23 : 1.1)
                paragraph.paragraphSpacingBefore = size * 0.75
                paragraph.lineHeightMultiple = 1.14
                range = prose(block.id, runs, style.typography.font(size: size * scale, bold: true), paragraph)
            case let .paragraph(runs):
                range = prose(block.id, runs, bodyFont, paragraph, muted: block.quoteDepth > 0)
            case let .listItem(ordered, depth, index, marker, runs):
                paragraph.paragraphSpacing *= 0.5
                paragraph.headIndent += CGFloat(min(depth, 5)) * 14 + 22
                paragraph.firstLineHeadIndent = paragraph.headIndent - (marker ? 22 : 0)
                if marker { append(ordered ? "\(index). " : "•  ", bodyFont, paragraph, palette.secondary) }
                range = prose(block.id, runs, bodyFont, paragraph)
            case let .code(_, text, highlights):
                let mono = UIFont.monospacedSystemFont(ofSize: size * 0.84, weight: .regular)
                append(text, mono, paragraph, palette.ink)
                output.addAttribute(.backgroundColor, value: palette.codeBackground, range: NSRange(location: start, length: output.length - start))
                for token in highlights where token.end > token.start && Int(token.end) <= output.length - start {
                    let color: UIColor
                    switch token.class {
                    case .keyword, .type, .tag: color = palette.keyword
                    case .string, .number, .constant: color = palette.literal
                    case .comment: color = palette.muted
                    default: continue
                    }
                    output.addAttribute(.foregroundColor, value: color, range: NSRange(location: start + Int(token.start), length: Int(token.end - token.start)))
                }
                append("\n", mono, paragraph, palette.ink)
            case let .math(tex):
                paragraph.alignment = .center
                append(tex + "\n", .monospacedSystemFont(ofSize: size * 0.95, weight: .regular), paragraph, palette.ink)
            case let .image(src, alt, width, height, caption):
                picture(src, label: alt, width: width, height: height, paragraph: paragraph)
                if !caption.isEmpty {
                    paragraph.alignment = .center
                    _ = prose(block.id + "#caption", caption, style.typography.font(size: size * 0.82), paragraph, muted: true)
                }
            case let .table(rows):
                for row in rows {
                    let fields = row.cells.map { $0.runs.map(\.text).joined() }
                    let header = row.cells.contains { $0.header }
                    line(fields.joined(separator: "   │   "), style.typography.font(size: size * 0.87, bold: header),
                         header ? palette.ink : palette.secondary, spacing: 6)
                    for cell in row.cells {
                        for image in cell.images {
                            picture(image.src, label: image.alt, width: image.width, height: image.height, paragraph: paragraph)
                        }
                    }
                }
            case let .media(kind, source, poster, title):
                if let poster { picture(poster, label: title ?? "", paragraph: paragraph) }
                let label = title ?? (kind == .audio ? "Open audio" : "Open video")
                append(label + " ↗\n", bodyFont, paragraph, palette.accent, link: source)
            case .commentHeader:
                line(block.kind.plainText, .systemFont(ofSize: size * 0.83, weight: .semibold), palette.secondary, spacing: 4)
            case .rule:
                paragraph.alignment = .center
                append("·   ·   ·\n", bodyFont, paragraph, palette.muted)
            }
            if output.length > start {
                ranges.append(.init(id: block.id, range: range ?? NSRange(location: start, length: output.length - start)))
            }
        }
        style.typography.typeset(output)
        return ReaderArticle(text: output, blocks: ranges)
    }

    private var bodyFont: UIFont { style.typography.font(size: size) }

    private func line(_ text: String, _ font: UIFont, _ color: UIColor, spacing: CGFloat = 12) {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = spacing
        p.lineHeightMultiple = 1.12
        append(text + "\n", font, p, color)
    }

    private func append(_ text: String, _ font: UIFont, _ p: NSParagraphStyle, _ color: UIColor,
                        link: String? = nil, flags: UInt16 = 0) {
        var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: p.copy(), .foregroundColor: color]
        var face = font
        if flags & 4 != 0 {
            face = .monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular)
            attrs[.backgroundColor] = palette.codeBackground
        }
        var traits = face.fontDescriptor.symbolicTraits
        if flags & 1 != 0 { traits.insert(.traitBold) }
        if flags & 2 != 0 { traits.insert(.traitItalic) }
        if flags & 3 != 0, let descriptor = face.fontDescriptor.withSymbolicTraits(traits) {
            face = UIFont(descriptor: descriptor, size: face.pointSize)
        }
        if flags & 8 != 0 { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if flags & 16 != 0 { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if flags & 96 != 0 {
            attrs[.baselineOffset] = face.pointSize * (flags & 32 != 0 ? 0.35 : -0.15)
            face = face.withSize(face.pointSize * 0.7)
        }
        if flags & 128 != 0 { face = face.withSize(face.pointSize * 0.85) }
        if flags & 256 != 0 { attrs[.backgroundColor] = palette.highlight }
        if let link, let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https", "epub", "mailto"].contains(scheme) {
            attrs[.link] = url
        }
        attrs[.font] = face
        if style.typography.tracking != 0, !face.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
            attrs[.kern] = style.typography.tracking
        }
        output.append(NSAttributedString(string: text, attributes: attrs))
    }

    private func prose(_ key: String, _ runs: [RunView], _ font: UIFont, _ p: NSParagraphStyle, muted: Bool = false) -> NSRange {
        let start = output.length
        let translation = translations[key].flatMap { $0.isEmpty || $0 == runs.map(\.text).joined() ? nil : $0 }
        let showOriginal = translation == nil || style.language != .translation
        func render(_ parts: [RunView], color: UIColor) {
            for run in parts {
                if let src = run.image {
                    picture(src, label: run.text, paragraph: p, inline: true)
                } else {
                    let text = run.text.replacingOccurrences(of: "\n", with: "\u{2028}")
                    append(text, font, p, color, link: run.link, flags: run.style)
                }
            }
            append("\n", font, p, color)
        }
        if showOriginal { render(runs, color: muted ? palette.secondary : palette.ink) }
        let end = output.length
        if let translation {
            render(engine.translatedRuns(text: translation), color: showOriginal ? palette.secondary : palette.ink)
        }
        return NSRange(location: start, length: max(0, (showOriginal ? end : output.length) - start - 1))
    }

    private func picture(_ src: String, label: String, width: UInt32? = nil, height: UInt32? = nil,
                         paragraph: NSParagraphStyle, inline: Bool = false) {
        let attachment = ReaderIllustration(engine: engine, cache: illustrations, source: src, page: item.url,
                                            label: label, placeholderTint: palette.muted)
        let layout = NSMutableParagraphStyle()
        layout.setParagraphStyle(paragraph)
        if inline {
            attachment.inlineSize = size * 1.2
            attachment.ratio = 1
        } else {
            layout.alignment = .center
            layout.lineHeightMultiple = 1
            if let width, let height, width > 0, height > 0 {
                attachment.ratio = min(3, max(0.25, CGFloat(height) / CGFloat(width)))
            }
        }
        output.append(NSAttributedString(attachment: attachment, attributes: [.paragraphStyle: layout]))
        if !inline { append("\n", bodyFont, layout, palette.secondary) }
    }
}

/// UIKit can lay out an attachment without ever mounting its view provider.
/// Load from the TextKit 2 drawing callback so only visible images need decoding.
final class ReaderIllustration: NSTextAttachment {
    private let engine: EddyEngine
    private let cache: MobileImageCache
    private let source: String
    private let page: String?
    private let placeholderTint: UIColor
    private var task: Task<Void, Never>?
    // Only the bounded cache retains bitmaps as the reader passes them.
    private weak var bitmap: UIImage?
    var inlineSize: CGFloat?
    var ratio: CGFloat = 0.625

    init(engine: EddyEngine, cache: MobileImageCache, source: String, page: String?, label: String,
         placeholderTint: UIColor = Theme.uiText3) {
        self.engine = engine
        self.cache = cache
        self.source = source
        self.page = page
        self.placeholderTint = placeholderTint
        super.init(data: nil, ofType: nil)
        accessibilityLabel = label.isEmpty ? "Image" : label
    }

    required init?(coder: NSCoder) { nil }
    deinit { task?.cancel() }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                        textContainer: NSTextContainer?) -> UIImage? {
        if let ready = bitmap ?? image { return ready }
        guard task == nil, let manager = textContainer?.textLayoutManager,
              let storage = (manager.textContentManager as? NSTextContentStorage)?.textStorage else { return nil }
        let index = manager.offset(from: manager.documentRange.location, to: location)
        let pixels = inlineSize == nil ? 1600 : 128
        task = Task { @MainActor [weak self, weak storage, cache, engine, source, page] in
            let result = await cache.image(engine: engine, url: source, page: page, pixels: pixels)
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            // A style, language or article change can replace the whole string.
            guard let storage, index >= 0, index < storage.length,
                  (storage.attribute(.attachment, at: index, effectiveRange: nil) as? ReaderIllustration) === self else { return }
            if let result, result.size.width > 0, result.size.height > 0 {
                self.bitmap = result
                self.ratio = result.size.height / result.size.width
            } else {
                self.image = UIImage(systemName: "photo")?.withTintColor(self.placeholderTint, renderingMode: .alwaysOriginal)
            }
            storage.edited(.editedAttributes, range: NSRange(location: index, length: 1), changeInLength: 0)
        }
        return nil
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        let available = max(1, line.width)
        let aspect = image.map { $0.size.height / $0.size.width } ?? ratio
        let maxWidth = inlineSize.map { $0 * 2.6 } ?? (image == nil ? 680 : 32)
        let width = min(available, maxWidth, (inlineSize ?? 1024) / aspect)
        return CGRect(x: 0, y: inlineSize == nil ? 0 : -3, width: width, height: width * aspect)
    }
}
