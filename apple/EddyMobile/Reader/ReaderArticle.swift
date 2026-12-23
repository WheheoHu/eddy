import EddyKit
import UIKit

struct MobileTextStyle: Equatable {
    var typography: ReaderTypography
    let language: ReadingLanguage
    let translationRevision: Int
    var palette: ReaderPalette = .standard
    var thread = ThreadViewOptions()
    var appearance: UIUserInterfaceStyle = .unspecified

    @MainActor
    func formula(_ tex: String, size: CGFloat, color: UIColor, display: Bool) -> ReaderFormula {
        let traits = UITraitCollection(userInterfaceStyle: appearance)
        return ReaderFormula(tex, size: size, color: color.resolvedColor(with: traits), display: display)
    }
}

/// Locations refer to the original block in UTF-16. Rendered list markers,
/// the header and the second half of a bilingual paragraph have no source offset.
struct ReaderArticle {
    struct Block {
        let id: String
        let range: NSRange
        var translated: NSRange?
    }

    let text: NSAttributedString
    let blocks: [Block]
    let images: [ArticleImageItem]
    let hasTables: Bool
    var fallback: [String: String] = [:]

    func anchor(at location: Int) -> ReadingTarget? {
        var lo = 0
        var hi = blocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if blocks[mid].range.location <= location { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let block = blocks[lo - 1]
        if let t = block.translated, NSLocationInRange(location, t) {
            return ReadingTarget(block: block.id, translationOffset: location - t.location)
        }
        return ReadingTarget(block: block.id, offset: min(location - block.range.location, block.range.length))
    }

    func location(of target: ReadingTarget) -> Int? {
        let id = fallback[target.block] ?? target.block
        guard let block = blocks.first(where: { $0.id == id }) else { return nil }
        let range = block.range
        if id != target.block { return range.location }
        if let translationOffset = target.translationOffset, let t = block.translated {
            return t.location + min(translationOffset, max(0, t.length - 1))
        }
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
    private let displayScale: CGFloat
    private let updates = IllustrationUpdates()
    private let output = NSMutableAttributedString()
    private var size: CGFloat { style.typography.size }
    private var palette: ReaderPalette { style.palette }

    init(engine: EddyEngine, item: ItemView, style: MobileTextStyle, translation: TranslationView?,
         illustrations: MobileImageCache, displayScale: CGFloat = 2) {
        self.engine = engine
        self.item = item
        self.style = style
        self.illustrations = illustrations
        self.displayScale = displayScale
        translations = style.language == .original ? [:] : translation?.segments ?? [:]
    }

    func build(_ doc: DocumentView, openImage: ((Int) -> Void)? = nil) -> ReaderArticle {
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
        var images: [ArticleImageItem] = []
        var hasTables = false
        let projection = style.thread.project(doc.blocks)
        var started = false
        for entry in projection.entries {
            let block = entry.block
            let first = !started && block.commentDepth > 0
            if first {
                started = true
                let op = style.thread.opOnly
                let count = op ? projection.opReplies : projection.replies
                let noun = count == 1 ? "REPLY" : "REPLIES"
                line("\(count) " + (op ? "OP " : "") + noun, .systemFont(ofSize: 12, weight: .bold), palette.muted)
            }
            let start = output.length
            let paragraph = style.typography.paragraph()
            let level = min(5, max(0, Int(block.commentDepth) - 1))
            let quotes = min(3, Int(block.quoteDepth))
            let inset = CGFloat(level + quotes) * 12
            paragraph.firstLineHeadIndent = inset
            paragraph.headIndent = inset
            var range: NSRange?
            var translated: NSRange?
            switch block.kind {
            case let .heading(level, runs):
                let scale = level <= 1 ? 1.38 : (level == 2 ? 1.23 : 1.1)
                paragraph.paragraphSpacingBefore = size * 0.75
                paragraph.lineHeightMultiple = 1.14
                (range, translated) = prose(block.id, runs, style.typography.font(size: size * scale, bold: true), paragraph)
            case let .paragraph(runs):
                (range, translated) = prose(block.id, runs, bodyFont, paragraph, muted: block.quoteDepth > 0)
            case let .listItem(ordered, depth, index, marker, runs):
                paragraph.paragraphSpacing *= 0.5
                paragraph.headIndent += CGFloat(min(depth, 5)) * 14 + 22
                paragraph.firstLineHeadIndent = paragraph.headIndent - (marker ? 22 : 0)
                if marker { append(ordered ? "\(index). " : "•  ", bodyFont, paragraph, palette.secondary) }
                (range, translated) = prose(block.id, runs, bodyFont, paragraph)
            case let .code(language, text, highlights):
                let label = language?.uppercased() ?? "CODE"
                append(label + "  ▾\n", .systemFont(ofSize: 12, weight: .semibold), paragraph, palette.accent)
                output.addAttribute(.readerCode, value: block.id, range: NSRange(location: start, length: output.length - start))
                let start = output.length
                range = NSRange(location: start, length: text.utf16.count)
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
                let formula = style.formula(tex, size: size * 1.1, color: palette.ink, display: true)
                output.append(NSAttributedString(attachment: formula, attributes: [.paragraphStyle: paragraph]))
                range = NSRange(location: start, length: 1)
                append("\n", bodyFont, paragraph, palette.ink)
            case let .image(src, alt, width, height, caption):
                picture(src, label: alt, width: width, height: height, paragraph: paragraph, imageIndex: images.count)
                let original = caption.map(\.text).joined()
                let translatedCaption = translations[block.id + "#caption"] ?? ""
                let label = style.language == .translation && !translatedCaption.isEmpty ? translatedCaption : original
                images.append(ArticleImageItem(id: block.id, src: src, alt: alt, caption: label.isEmpty ? nil : label))
                range = NSRange(location: start, length: 1)
                if !caption.isEmpty {
                    paragraph.alignment = .center
                    _ = prose(block.id + "#caption", caption, style.typography.font(size: size * 0.82), paragraph, muted: true)
                }
            case let .table(rows):
                hasTables = true
                let displayed = readerRows(rows, id: block.id, translations: translations,
                                           translationOnly: style.language == .translation,
                                           parse: { engine.translatedRuns(text: $0) })
                let firstImage = images.count
                for row in displayed {
                    for cell in row.cells {
                        for image in cell.images {
                            images.append(ArticleImageItem(id: "\(block.id)#image\(images.count - firstImage)",
                                                           src: image.src, alt: image.alt, caption: nil))
                        }
                    }
                }
                let table = ReaderTable(rows: displayed, style: style, firstImage: firstImage, openImage: openImage) {
                    [engine, illustrations, page = item.url, displayScale] url, width in
                    await illustrations.image(engine: engine, url: url, page: page,
                                              pixels: Int(ceil(min(width, 680) * displayScale)))
                }
                paragraph.lineHeightMultiple = 1
                output.append(NSAttributedString(attachment: table, attributes: [.paragraphStyle: paragraph]))
                range = NSRange(location: start, length: 1)
                append("\n", bodyFont, paragraph, palette.ink)
            case let .media(kind, source, poster, title):
                let label = title ?? (kind == .audio ? "Open audio" : "Open video")
                if let poster {
                    picture(poster, label: label, paragraph: paragraph, mediaSource: source, mediaKind: kind)
                }
                append(label + " ↗\n", bodyFont, paragraph, palette.accent, link: source)
            case let .commentHeader(author, op, floor, time, score):
                paragraph.paragraphSpacingBefore = first ? 0 : (level == 0 ? 18 : 6)
                paragraph.paragraphSpacing = 5
                let header = UIFont.systemFont(ofSize: size * 0.84, weight: .semibold)
                let minor = UIFont.systemFont(ofSize: size * 0.76)
                let prefix = entry.hiddenReplies == nil ? "▾ " : "▸ "
                append(prefix + (floor.map { $0 + "  " } ?? ""), minor, paragraph, palette.muted)
                append(author.isEmpty ? "Anonymous" : author, header, paragraph, op ? palette.accent : palette.ink)
                if op { append("  OP", .systemFont(ofSize: size * 0.72, weight: .bold), paragraph, palette.accent) }
                for value in [time, score].compactMap({ $0 }) where !value.isEmpty {
                    append("  ·  " + value, minor, paragraph, palette.secondary)
                }
                if let n = entry.hiddenReplies, n > 0 {
                    append(n == 1 ? "  ·  1 reply hidden" : "  ·  \(n) replies hidden", minor, paragraph, palette.secondary)
                }
                append("\n", minor, paragraph, palette.secondary)
                let headerRange = NSRange(location: start, length: output.length - start)
                output.addAttribute(.readerReply, value: block.id, range: headerRange)
                if !first && level == 0 { output.addAttribute(.readerDivider, value: true, range: headerRange) }
                range = NSRange(location: start, length: 0)
            case .rule:
                paragraph.alignment = .center
                append("·   ·   ·\n", bodyFont, paragraph, palette.muted)
            }
            if output.length > start {
                let whole = NSRange(location: start, length: output.length - start)
                if level > 0 { output.addAttribute(.readerLevel, value: level, range: whole) }
                if quotes > 0 { output.addAttribute(.readerQuote, value: quotes, range: whole) }
                ranges.append(.init(id: block.id, range: range ?? whole, translated: translated))
            }
        }
        style.typography.typeset(output)
        return ReaderArticle(text: output, blocks: ranges, images: images, hasTables: hasTables, fallback: projection.fallback)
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
        if let link, let url = URL(string: link), url.scheme == "epub" || BrowserLink(url) != nil {
            attrs[.link] = url
        }
        attrs[.font] = face
        if style.typography.tracking != 0, !face.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) {
            attrs[.kern] = style.typography.tracking
        }
        output.append(NSAttributedString(string: text, attributes: attrs))
    }

    private func prose(_ key: String, _ runs: [RunView], _ font: UIFont, _ p: NSParagraphStyle, muted: Bool = false) -> (NSRange, NSRange?) {
        let start = output.length
        let translation = translations[key].flatMap { $0.isEmpty || $0 == runs.map(\.text).joined() ? nil : $0 }
        let showOriginal = translation == nil || style.language != .translation
        func render(_ parts: [RunView], color: UIColor) {
            for run in parts {
                if run.math {
                    let formula = style.formula(run.text, size: font.pointSize, color: color, display: false)
                    output.append(NSAttributedString(attachment: formula, attributes: [.paragraphStyle: p]))
                } else if let src = run.image {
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
        let source = NSRange(location: start, length: max(0, end - start - 1))
        let translated = translation.map { _ in NSRange(location: end, length: max(0, output.length - end - 1)) }
        return (source, translated)
    }

    private func picture(_ src: String, label: String, width: UInt32? = nil, height: UInt32? = nil,
                         paragraph: NSParagraphStyle, inline: Bool = false, imageIndex: Int? = nil,
                         mediaSource: String? = nil, mediaKind: MediaKindView? = nil) {
        let attachment = ReaderIllustration(engine: engine, cache: illustrations, source: src, page: item.url,
                                            label: label, placeholderTint: palette.muted,
                                            width: width, height: height, displayScale: displayScale,
                                            imageIndex: imageIndex, mediaSource: mediaSource, mediaKind: mediaKind, updates: updates)
        let layout = NSMutableParagraphStyle()
        layout.setParagraphStyle(paragraph)
        if inline {
            attachment.inlineSize = size * 1.2
            attachment.ratio = 1
        } else {
            layout.alignment = .center
            layout.lineHeightMultiple = 1
        }
        output.append(NSAttributedString(attachment: attachment, attributes: [.paragraphStyle: layout]))
        if !inline { append("\n", bodyFont, layout, palette.secondary) }
    }
}

/// One short batch per article keeps simultaneous aspect corrections in a
/// single TextKit editing transaction. Rebuilds replace the attachments.
final class IllustrationUpdates {
    private var pending: [Int: ObjectIdentifier] = [:]

    // Composites have the same lifetime as the article and never replace
    // unadorned originals in the reader's shared thumbnail cache.
    fileprivate lazy var videoPosters = posterCache()
    fileprivate lazy var audioPosters = posterCache()

    private func posterCache() -> NSCache<UIImage, UIImage> {
        let cache = NSCache<UIImage, UIImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }

    @MainActor
    func resize(_ attachment: ReaderIllustration, at index: Int, in storage: NSTextStorage) {
        let scheduled = !pending.isEmpty
        pending[index] = ObjectIdentifier(attachment)
        guard !scheduled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12)) { [weak self, weak storage] in
            guard let self, let storage else { return }
            let batch = self.pending
            self.pending.removeAll()
            storage.beginEditing()
            defer { storage.endEditing() }
            for (index, id) in batch where index < storage.length {
                guard let current = storage.attribute(.attachment, at: index, effectiveRange: nil) as? ReaderIllustration,
                      ObjectIdentifier(current) == id else { continue }
                storage.edited(.editedAttributes, range: NSRange(location: index, length: 1), changeInLength: 0)
            }
        }
    }
}

/// UIKit can lay out an attachment without ever mounting its view provider.
/// Load from the TextKit 2 drawing callback so only visible images need decoding.
final class ReaderIllustration: NSTextAttachment {
    private weak var engine: EddyEngine?
    private let cache: MobileImageCache
    private let source: String
    private let page: String?
    private let placeholderTint: UIColor
    private let updates: IllustrationUpdates
    private let displayScale: CGFloat
    private var task: Task<Void, Never>?
    // Only the bounded cache retains bitmaps as the reader passes them.
    private weak var bitmap: UIImage?
    private var requestedPixels = 0
    private var naturalWidth: CGFloat?
    private var naturalHeight: CGFloat?
    private(set) var lastMeasuredSize = CGSize.zero
    private var lineWidth: CGFloat = 0
    // Inline smilies and media posters have no gallery index.
    let imageIndex: Int?
    let mediaSource: String?
    let mediaKind: MediaKindView?
    var inlineSize: CGFloat?
    var ratio: CGFloat = 0.625

    init(engine: EddyEngine, cache: MobileImageCache, source: String, page: String?, label: String,
         placeholderTint: UIColor = Theme.uiText3, width: UInt32? = nil, height: UInt32? = nil,
         displayScale: CGFloat = 2, imageIndex: Int? = nil, mediaSource: String? = nil,
         mediaKind: MediaKindView? = nil, updates: IllustrationUpdates = IllustrationUpdates()) {
        self.engine = engine
        self.cache = cache
        self.source = source
        self.page = page
        self.placeholderTint = placeholderTint
        self.displayScale = displayScale
        self.imageIndex = imageIndex
        self.mediaSource = mediaSource
        self.mediaKind = mediaKind
        self.updates = updates
        if let width, width > 0 { naturalWidth = CGFloat(width) }
        if let height, height > 0 { naturalHeight = CGFloat(height) }
        if let naturalWidth, let naturalHeight { ratio = naturalHeight / naturalWidth }
        super.init(data: nil, ofType: nil)
        accessibilityLabel = label.isEmpty ? "Image" : label
    }

    required init?(coder: NSCoder) { nil }
    deinit { task?.cancel() }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                        textContainer: NSTextContainer?) -> UIImage? {
        if let image { return image }
        let width = lastMeasuredSize.width > 0 ? lastMeasuredSize.width : bounds.width
        let pixels = max(1, Int(ceil(min(width, 680) * displayScale)))
        if let bitmap, requestedPixels >= pixels { return bitmap }
        guard task == nil, let engine, let manager = textContainer?.textLayoutManager,
              let storage = (manager.textContentManager as? NSTextContentStorage)?.textStorage else { return bitmap }
        let index = manager.offset(from: manager.documentRange.location, to: location)
        task = Task { @MainActor [weak self, weak storage, weak manager, cache, engine, source, page] in
            let result = await cache.picture(engine: engine, url: source, page: page, pixels: pixels)
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            guard let storage, let manager, index >= 0, index < storage.length,
                  (storage.attribute(.attachment, at: index, effectiveRange: nil) as? ReaderIllustration) === self else { return }
            let before = self.lastMeasuredSize
            if let result {
                self.bitmap = self.mediaSource == nil ? result.image : self.badgedPoster(result.image)
                self.requestedPixels = pixels
                let natural = result.naturalSize
                self.ratio = natural.height / natural.width
                // HTML dimensions are CSS points. An absent or exaggerated
                // width must never enlarge a 1x icon to the column width.
                self.naturalWidth = min(self.naturalWidth ?? natural.width, natural.width)
                self.naturalHeight = min(self.naturalHeight ?? natural.height, natural.height)
            } else {
                self.image = UIImage(systemName: "photo")?.withTintColor(self.placeholderTint, renderingMode: .alwaysOriginal)
            }
            let after = self.displaySize
            if abs(after.height - before.height) >= 0.5 {
                self.updates.resize(self, at: index, in: storage)
            } else if let start = manager.location(manager.documentRange.location, offsetBy: index),
                      let fragment = manager.textLayoutFragment(for: start) {
                if abs(after.width - before.width) >= 0.5 {
                    // A new inline aspect can shift the following glyphs.
                    manager.invalidateLayout(for: fragment.rangeInElement)
                } else {
                    manager.invalidateRenderingAttributes(for: fragment.rangeInElement)
                }
                // Changing rendering attributes alone doesn't redraw an
                // already composited UITextView fragment on iOS 26.
                if let canvas = manager.textViewportLayoutController.delegate as? UIView {
                    let view = canvas as? UITextView ?? canvas.superview as? UITextView
                    let inset = view?.textContainerInset ?? .zero
                    let frame = fragment.layoutFragmentFrame.offsetBy(dx: inset.left, dy: inset.top)
                    canvas.setNeedsDisplay(view.map { canvas.convert(frame, from: $0) } ?? frame)
                }
            }
        }
        return bitmap
    }

    @MainActor private func badgedPoster(_ image: UIImage) -> UIImage {
        let audio = mediaKind == .audio
        let cache = audio ? updates.audioPosters : updates.videoPosters
        if let poster = cache.object(forKey: image) { return poster }
        let bounds = CGRect(origin: .zero, size: image.size)
        let diameter = min(58 * displayScale, min(bounds.width, bounds.height) * 0.4)
        let circle = CGRect(x: bounds.midX - diameter / 2, y: bounds.midY - diameter / 2,
                            width: diameter, height: diameter)
        let config = UIImage.SymbolConfiguration(pointSize: diameter * 0.4, weight: .semibold)
        let symbol = UIImage(systemName: audio ? "speaker.wave.2.fill" : "play.fill", withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let poster = UIGraphicsImageRenderer(bounds: bounds, format: format).image { context in
            image.draw(in: bounds)
            context.cgContext.setFillColor(UIColor.black.withAlphaComponent(0.62).cgColor)
            context.cgContext.fillEllipse(in: circle)
            if let symbol {
                symbol.draw(at: CGPoint(x: bounds.midX - symbol.size.width / 2 + (audio ? 0 : diameter * 0.035),
                                        y: bounds.midY - symbol.size.height / 2))
            }
        }
        cache.setObject(poster, forKey: image, cost: Int(bounds.width * bounds.height) * 4)
        return poster
    }

    private var displaySize: CGSize {
        let aspect = image.map { $0.size.height / $0.size.width } ?? ratio
        let widthLimit = inlineSize.map { $0 * 2.6 } ?? (image == nil ? min(680, naturalWidth ?? 680) : 32)
        let heightLimit = inlineSize ?? min(1024, naturalHeight ?? 1024)
        let width = min(max(1, lineWidth), widthLimit, heightLimit / aspect)
        return CGSize(width: width, height: width * aspect)
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        lineWidth = line.width
        lastMeasuredSize = displaySize
        return CGRect(origin: CGPoint(x: 0, y: inlineSize == nil ? 0 : -3), size: lastMeasuredSize)
    }
}
