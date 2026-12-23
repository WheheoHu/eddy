import AppKit
import EddyKit
import SwiftMath
import SwiftUI

/// Formulas rendered by SwiftMath at 2x for crisp Retina output.
enum MathRenderer {
    private static var cache: [String: (NSImage, CGFloat)] = [:]

    /// Drawn in the current drawing appearance, which the key includes:
    /// the formula's color is baked into the image.
    static func attachment(_ tex: String, size: CGFloat, display: Bool, color: NSColor = .labelColor, fallback: NSColor = .secondaryLabelColor) -> MathAttachment {
        if let (image, descent) = image(tex, size: size, display: display, color: color) {
            return MathAttachment(tex: tex, image: image, descent: descent, display: display)
        }
        // Unparseable TeX: show the source.
        let text = NSAttributedString(string: tex, attributes: [.font: NSFont.monospacedSystemFont(ofSize: size * 0.85, weight: .regular), .foregroundColor: fallback])
        let image = NSImage(size: text.size(), flipped: false) { rect in text.draw(in: rect); return true }
        return MathAttachment(tex: tex, image: image, descent: 0, display: display)
    }

    static func image(_ tex: String, size: CGFloat, display: Bool, appearance: NSAppearance? = nil, color: NSColor = .labelColor) -> (NSImage, CGFloat)? {
        let drawing = appearance ?? NSAppearance.currentDrawing()
        var rendered: (NSImage, CGFloat)?
        drawing.performAsCurrentDrawingAppearance {
            let ink = color.usingColorSpace(.sRGB) ?? .black
            let rgba = "\(ink.redComponent),\(ink.greenComponent),\(ink.blueComponent),\(ink.alphaComponent)"
            let key = "\(drawing.name.rawValue)|\(rgba)|\(display)|\(size)|\(tex)"
            if let cached = cache[key] {
                rendered = cached
            } else {
                rendered = render(tex, fontSize: size * 2, display: display, color: ink)
                if let rendered { cache[key] = rendered }
            }
        }
        return rendered
    }

    private static func render(_ tex: String, fontSize: CGFloat, display: Bool, color: NSColor) -> (NSImage, CGFloat)? {
        let label = MTMathUILabel()
        label.font = MathFont.latinModernFont.mtfont(size: fontSize)
        label.labelMode = display ? .display : .text
        label.textAlignment = .center
        label.textColor = color
        label.latex = MathSource.normalized(tex)
        guard label.error == nil, let mathList = label.mathList else { return nil }
        MathSource.sanitize(mathList)

        let rawSize = label.fittingSize
        let canvasSize = CGSize(width: ceil(rawSize.width), height: ceil(rawSize.height))
        guard canvasSize.width > 0, canvasSize.height > 0 else { return nil }
        label.frame = CGRect(origin: .zero, size: canvasSize)
        label.layout()
        guard let displayList = label.displayList else { return nil }

        let img = NSImage(size: canvasSize, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            displayList.draw(context)
            context.restoreGState()
            return true
        }
        // Rendered at 2x; sized once here so cached images are reused as is.
        img.size = NSSize(width: canvasSize.width / 2, height: canvasSize.height / 2)
        return (img, displayList.descent / 2)
    }
}

/// A rendered formula. It never takes more than its line: TextKit 2 makes
/// room for wider content by moving the whole viewport sideways, which
/// shifts the article out of the column with no way to scroll it back. A
/// display formula that is too wide scrolls sideways in its own line; an
/// inline one shrinks to fit.
final class MathAttachment: NSTextAttachment {
    let naturalSize: CGSize
    let descent: CGFloat
    let display: Bool

    let markdown: String

    init(tex: String, image: NSImage, descent: CGFloat, display: Bool) {
        markdown = display ? "$$\n\(tex)\n$$" : "$\(tex)$"
        naturalSize = image.size
        self.descent = descent
        self.display = display
        super.init(data: nil, ofType: nil)
        self.image = image
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Room under a scrolling formula for its scroller.
    static var scrollerHeight: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 10
    }

    func scrolls(in width: CGFloat) -> Bool {
        display && naturalSize.width > width + 0.5
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let width = proposedLineFragment.width
        if naturalSize.width <= width + 0.5 {
            return CGRect(x: 0, y: -descent, width: naturalSize.width, height: naturalSize.height)
        }
        if display {
            let scroller = Self.scrollerHeight
            return CGRect(x: 0, y: -descent - scroller, width: width, height: naturalSize.height + scroller)
        }
        let scale = width / naturalSize.width
        return CGRect(x: 0, y: -descent * scale, width: width, height: naturalSize.height * scale)
    }

    override func viewProvider(for parentView: NSView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        guard let textContainer, scrolls(in: textContainer.size.width - 2 * textContainer.lineFragmentPadding) else { return nil }
        return ScrollingMathProvider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer.textLayoutManager, location: location)
    }
}

/// A wide display formula in a horizontal scroll view the size of its line.
final class ScrollingMathProvider: NSTextAttachmentViewProvider {
    override func loadView() {
        guard let attachment = textAttachment as? MathAttachment, let image = attachment.image else { return }
        // Flipped, so the formula sits at the top and the scroller below it.
        let content = FlippedView(frame: CGRect(origin: .zero, size: attachment.naturalSize))
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleNone
        imageView.frame = content.bounds
        content.addSubview(imageView)
        let scroll = SidewaysScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = content
        view = scroll
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// Scrolls sideways only, for a formula or a table wider than its line.
/// Vertical scrolling goes on to the article, so reading past one does not
/// stall under the pointer; so does everything when the content fits, which
/// leaves a sideways swipe over a narrow table to the article's gestures. A
/// trackpad gesture keeps the direction it started with.
class SidewaysScrollView: NSScrollView {
    private var passesOn = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            let overflows = (documentView?.frame.width ?? 0) > contentSize.width + 0.5
            passesOn = !overflows || abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)
        }
        if passesOn {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// An image that loads asynchronously and scales to the column width, or sits
/// inline at text height when `inlineHeight` is set (forum smilies / emojis).
final class ImageAttachment: NSTextAttachment {
    let url: String
    let alt: String
    let inlineHeight: CGFloat?
    let page: Int?
    private(set) var naturalSize: CGSize

    init(url: String, alt: String, width: CGFloat?, height: CGFloat?, inlineHeight: CGFloat? = nil, page: Int? = nil) {
        self.url = url
        self.alt = alt
        self.inlineHeight = inlineHeight
        self.page = page
        if let inlineHeight {
            naturalSize = CGSize(width: inlineHeight, height: inlineHeight)
        } else if let width, let height, width > 0, height > 0 {
            naturalSize = CGSize(width: width, height: height)
        } else {
            naturalSize = CGSize(width: 640, height: 360)
        }
        super.init(data: nil, ofType: nil)
        image = inlineHeight != nil ? Self.inlinePlaceholder : Self.placeholder
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let placeholder: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 9), flipped: false) { rect in
            NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
            rect.fill()
            return true
        }
        return image
    }()

    private static let inlinePlaceholder: NSImage = {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.quaternaryLabelColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 3, yRadius: 3).fill()
            return true
        }
        return image
    }()

    private(set) var isLoaded = false

    func loaded(_ image: NSImage) {
        self.image = image
        if image.size.width > 0 { naturalSize = image.size }
        isLoaded = true
    }

    /// The size the image takes in a line `lineWidth` wide: scaled down to
    /// the column, and no taller than a screen; inline smilies stay at text height.
    func displaySize(forLineWidth lineWidth: CGFloat) -> CGSize {
        if let h = inlineHeight {
            let aspect = naturalSize.height > 0 ? naturalSize.width / naturalSize.height : 1
            let w = min(max(h * aspect, h * 0.6), min(h * 2.6, max(40, lineWidth - 4)))
            return CGSize(width: ceil(w), height: h)
        }
        let maxWidth = max(40, lineWidth - 4)
        let width = min(naturalSize.width, maxWidth)
        let height = min(naturalSize.height * width / max(naturalSize.width, 1), 900)
        let finalWidth = naturalSize.height * width / max(naturalSize.width, 1) > 900 ? naturalSize.width * 900 / max(naturalSize.height, 1) : width
        return CGSize(width: finalWidth, height: height)
    }

    func displayHeight(forLineWidth lineWidth: CGFloat) -> CGFloat {
        displaySize(forLineWidth: lineWidth).height
    }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let size = displaySize(forLineWidth: proposedLineFragment.width)
        if let h = inlineHeight {
            return CGRect(x: 0, y: -h * 0.2, width: size.width, height: size.height)
        }
        return CGRect(origin: .zero, size: size)
    }
}

/// Tables as a hosted SwiftUI grid inside the text, styled in Eddy's flat
/// two-tone language. Narrow tables distribute extra padding evenly to fill
/// the column edge to edge; wide tables (including multi-panel figure grids)
/// scroll sideways inside the frame.
final class TableAttachment: NSTextAttachment {
    let rows: [TableRowView]
    let style: ReaderStyle
    let palette: ReaderPalette
    private let firstPages: [[Int]]
    var openPicture: ((Int) -> Void)?
    var loadImage: ((String) async -> NSImage?)?

    private var availableWidth: CGFloat = 0

    init(rows: [TableRowView], style: ReaderStyle, palette: ReaderPalette, pictures: inout [ArticlePicture]) {
        self.rows = rows
        self.style = style
        self.palette = palette
        firstPages = rows.map { row in
            row.cells.map { cell in
                let start = pictures.count
                let caption = cell.runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                for image in cell.images {
                    pictures.append(ArticlePicture(url: image.src, caption: caption.isEmpty ? image.alt : caption))
                }
                return start
            }
        }
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private lazy var columnCount: Int = {
        max(1, rows.map { $0.cells.reduce(0) { $0 + max(1, Int($1.colspan)) } }.max() ?? 1)
    }()

    /// Natural size of the exact `TableGrid` with zero extra padding.
    private lazy var naturalSize: CGSize = {
        let host = NSHostingView(rootView: TableGrid(
            rows: rows, style: style, palette: palette, firstPages: firstPages,
            extraColPadding: 0, loadImage: nil, openPicture: nil
        ))
        let fit = host.fittingSize
        // Vertical scrolling belongs to the article, so reserve every row.
        return CGSize(width: ceil(fit.width), height: ceil(fit.height))
    }()

    private func extraColPadding(for boxWidth: CGFloat) -> CGFloat {
        let inner = max(100, boxWidth - 2)
        guard naturalSize.width < inner else { return 0 }
        return (inner - naturalSize.width) / CGFloat(columnCount * 2)
    }

    func makeView() -> NSView {
        let boxWidth = availableWidth > 0 ? availableWidth : max(naturalSize.width + 2, 100)
        let extra = extraColPadding(for: boxWidth)
        let host = NSHostingView(rootView: TableGrid(
            rows: rows, style: style, palette: palette, firstPages: firstPages,
            extraColPadding: extra, loadImage: loadImage, openPicture: openPicture
        ))
        let fit = host.fittingSize
        let docSize = CGSize(
            width: max(ceil(fit.width), boxWidth - 2),
            height: max(ceil(fit.height), naturalSize.height)
        )
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: docSize)

        // An AppKit scroll view, not SwiftUI's: that one keeps every scroll
        // under the pointer, and the article stops when it reaches a table.
        let scroll = SidewaysScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        scroll.documentView = host
        scroll.contentView.scroll(to: .zero)

        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = Theme.Radius.panel
        box.borderWidth = 1
        box.borderColor = palette.outline
        box.fillColor = palette.page
        box.contentViewMargins = .zero
        box.wantsLayer = true
        box.layer?.cornerRadius = Theme.Radius.panel
        box.layer?.masksToBounds = true
        box.contentView = scroll
        return box
    }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any],
                        location: any NSTextLocation, textContainer: NSTextContainer?) -> NSImage? { nil }

    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any],
        location: any NSTextLocation,
        textContainer: NSTextContainer?,
        proposedLineFragment: CGRect,
        position: CGPoint
    ) -> CGRect {
        let width = max(100, proposedLineFragment.width - 4)
        availableWidth = width
        return CGRect(x: 0, y: 0, width: width, height: naturalSize.height + 2)
    }
}

private struct TableHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct TableGrid: View {
    let rows: [TableRowView]
    let style: ReaderStyle
    let palette: ReaderPalette
    let firstPages: [[Int]]
    let extraColPadding: CGFloat
    let loadImage: ((String) async -> NSImage?)?
    let openPicture: ((Int) -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @State private var headerHeight: CGFloat = 0

    private var fontSize: CGFloat { style.fontSize * 0.84 }
    private var headerFontSize: CGFloat { style.fontSize * 0.80 }

    private var hasImages: Bool {
        rows.contains { $0.cells.contains { !$0.images.isEmpty } }
    }

    private var imageColumns: Int {
        rows.map { $0.cells.filter { !$0.images.isEmpty }.count }.max() ?? 0
    }

    /// Number of contiguous leading header rows (rows whose non-empty cells are all `<th>`).
    private var headerRowCount: Int {
        var count = 0
        for row in rows {
            let nonEmpty = row.cells.filter { !$0.runs.isEmpty || !$0.images.isEmpty }
            if !nonEmpty.isEmpty && nonEmpty.allSatisfy({ $0.header && $0.images.isEmpty }) {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    /// Columns whose body cells are images or short numeric/symbolic values center cleanly.
    private var centeredColumns: Set<Int> {
        var cols: [Int: (total: Int, centerable: Int, hasImg: Bool)] = [:]
        for (rIdx, row) in rows.enumerated() where rIdx >= headerRowCount {
            var col = 0
            for cell in row.cells {
                let span = max(1, Int(cell.colspan))
                if span == 1 && col > 0 {
                    var entry = cols[col] ?? (0, 0, false)
                    if !cell.images.isEmpty {
                        entry.hasImg = true
                        entry.total += 1
                        entry.centerable += 1
                    } else if !cell.runs.isEmpty {
                        let text = cell.runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            entry.total += 1
                            if Self.looksCompactValue(text, hasMath: cell.runs.contains(where: \.math)) {
                                entry.centerable += 1
                            }
                        }
                    }
                    cols[col] = entry
                }
                col += span
            }
        }
        var out = Set<Int>()
        for (col, stats) in cols where stats.hasImg || (stats.total > 0 && stats.centerable == stats.total) {
            out.insert(col)
        }
        return out
    }

    /// Maximum rendered width of images in each column, used to keep headers and
    /// captions aligned to the image column width without blowing out the grid.
    private var imageColumnWidths: [Int: CGFloat] {
        var widths: [Int: CGFloat] = [:]
        for row in rows {
            var col = 0
            for cell in row.cells {
                let span = max(1, Int(cell.colspan))
                if span == 1, !cell.images.isEmpty {
                    let maxW = cell.images.map { cellImageSize($0).width }.max() ?? 102
                    widths[col] = max(widths[col] ?? 0, maxW)
                }
                col += span
            }
        }
        return widths
    }

    var body: some View {
        let headerCount = headerRowCount
        let centered = centeredColumns
        let imgColWidths = imageColumnWidths
        let baseHPad: CGFloat = hasImages ? 5 : 12
        let hPad = baseHPad + extraColPadding

        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                let isHeaderRow = rIdx < headerCount
                let rowHasImages = row.cells.contains { !$0.images.isEmpty }
                let starts = columnStarts(in: row)
                GridRow {
                    ForEach(Array(row.cells.enumerated()), id: \.offset) { cIdx, cell in
                        let col = starts[cIdx]
                        let span = max(1, Int(cell.colspan))
                        let isCentered = span > 1 || !cell.images.isEmpty || (span == 1 && centered.contains(col))
                        let hAlign: HorizontalAlignment = isCentered ? .center : .leading
                        let vAlign: VerticalAlignment = rowHasImages && !isHeaderRow ? (cell.images.isEmpty ? .center : .top) : .center
                        let colCap: CGFloat? = {
                            if span == 1, let imgW = imgColWidths[col] {
                                return max(imgW, 88)
                            }
                            if span > 1, hasImages {
                                let sum = (col ..< (col + span)).compactMap { imgColWidths[$0] }.reduce(0, +)
                                return sum > 0 ? sum + CGFloat(span - 1) * (baseHPad * 2) : nil
                            }
                            if hasImages && col == 0 {
                                return 90
                            }
                            return nil
                        }()
                        cellContent(cell, firstPage: firstPages[rIdx][cIdx], isHeaderRow: isHeaderRow, alignment: hAlign, maxTextWidth: colCap)
                            .padding(.horizontal, hPad)
                            .padding(.vertical, isHeaderRow ? 8 : (rowHasImages ? 8 : 7))
                            .gridCellAnchor(UnitPoint(
                                x: hAlign == .center ? 0.5 : 0,
                                y: vAlign == .top ? 0 : 0.5
                            ))
                            .gridCellColumns(span)
                    }
                }
                if rIdx < rows.count - 1 {
                    let afterHeader = headerCount > 0 && rIdx == headerCount - 1
                    Rectangle()
                        .fill(Color(nsColor: afterHeader ? palette.outline : palette.line))
                        .frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                        .background {
                            if afterHeader {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: TableHeaderHeightKey.self,
                                        value: geo.frame(in: .named("tableGrid")).minY
                                    )
                                }
                            }
                        }
                }
            }
        }
        .coordinateSpace(name: "tableGrid")
        .background(alignment: .top) {
            if headerHeight > 0 {
                Color(nsColor: palette.codeBackground).frame(height: headerHeight)
            }
        }
        .onPreferenceChange(TableHeaderHeightKey.self) { headerHeight = $0 }
    }

    @ViewBuilder
    private func cellContent(_ cell: TableCellView, firstPage: Int, isHeaderRow: Bool, alignment: HorizontalAlignment, maxTextWidth: CGFloat?) -> some View {
        let textAlign: TextAlignment = alignment == .center ? .center : .leading
        if !cell.images.isEmpty {
            VStack(alignment: alignment, spacing: 5) {
                ForEach(Array(cell.images.enumerated()), id: \.offset) { index, img in
                    Button { openPicture?(firstPage + index) } label: {
                        CellImageView(image: img, size: cellImageSize(img), palette: palette, loadImage: loadImage)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(img.alt.isEmpty ? "View image" : img.alt)
                    .onHover { hovering in
                        (hovering ? NSCursor.pointingHand : NSCursor.arrow).set()
                    }
                }
                if !cell.runs.isEmpty {
                    let capSize = style.fontSize * 0.70
                    cellText(cell.runs, size: capSize, bold: false)
                        .font(.system(size: capSize))
                        .foregroundStyle(Color(nsColor: palette.secondary))
                        .multilineTextAlignment(textAlign)
                        .frame(width: maxTextWidth ?? 120, alignment: Alignment(horizontal: alignment, vertical: .top))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        } else {
            let size = isHeaderRow ? headerFontSize : fontSize
            let bold = isHeaderRow || cell.header
            let text = cellText(cell.runs, size: size, bold: bold)
                .font(.system(size: size, weight: bold ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(Color(nsColor: palette.ink))
                .multilineTextAlignment(textAlign)
                .textSelection(.enabled)
            if let maxTextWidth {
                text
                    .frame(width: maxTextWidth, alignment: Alignment(horizontal: alignment, vertical: .center))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                text.fixedSize(horizontal: true, vertical: true)
            }
        }
    }

    private func cellImageSize(_ img: TableImageView) -> CGSize {
        guard let rawW = img.width, let rawH = img.height, rawW > 0, rawH > 0 else {
            return CGSize(width: 140, height: 94)
        }
        let w = CGFloat(rawW)
        let h = CGFloat(rawH)
        let cols = max(1, imageColumns)
        let maxW: CGFloat = if cols >= 6 {
            // 6-column comparison matrices (like Figure 4) fit comfortably inside a
            // standard 700 pt reader column without clipping or forcing a scroll.
            88
        } else if cols >= 4 {
            132
        } else if cols == 3 {
            205
        } else {
            300
        }
        let targetW = min(w, maxW)
        let targetH = max(24, (h * targetW / w).rounded())
        return CGSize(width: targetW.rounded(), height: targetH)
    }

    private func columnStarts(in row: TableRowView) -> [Int] {
        var starts: [Int] = []
        var col = 0
        for cell in row.cells {
            starts.append(col)
            col += max(1, Int(cell.colspan))
        }
        return starts
    }

    private static func looksCompactValue(_ text: String, hasMath: Bool) -> Bool {
        if hasMath { return text.count <= 20 }
        if text.count > 12 { return false }
        let allowed = CharacterSet.decimalDigits.union(CharacterSet(charactersIn: "✓✔✗✘✕×+-−–—()[].,%±≤≥<>≈~°/ "))
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func cellText(_ runs: [RunView], size: CGFloat, bold: Bool) -> Text {
        let appearance = colorScheme.drawingAppearance
        return runs.reduce(Text("")) { acc, run in
            if run.math, let (image, descent) = MathRenderer.image(run.text, size: size, display: false, appearance: appearance, color: palette.ink) {
                return acc + Text(Image(nsImage: image)).baselineOffset(-descent)
            }
            var piece = Text(run.text)
            if run.style & 4 != 0 {
                piece = piece.font(.system(size: size * 0.92, weight: bold || (run.style & 1 != 0) ? .semibold : .regular, design: .monospaced))
            } else if run.style & 1 != 0 {
                piece = piece.bold()
            }
            if run.style & 2 != 0 { piece = piece.italic() }
            if run.style & 8 != 0 { piece = piece.strikethrough() }
            if run.style & 16 != 0 { piece = piece.underline() }
            if run.style & 32 != 0 { piece = piece.font(.system(size: size * 0.72)).baselineOffset(size * 0.3) }
            if run.style & 64 != 0 { piece = piece.font(.system(size: size * 0.72)).baselineOffset(-size * 0.14) }
            return acc + piece
        }
    }
}

private struct CellImageView: View {
    let image: TableImageView
    let size: CGSize
    let palette: ReaderPalette
    let loadImage: ((String) async -> NSImage?)?
    @State private var loaded: NSImage?

    var body: some View {
        Group {
            if let loaded {
                Image(nsImage: loaded)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(nsColor: palette.codeBackground))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Color(nsColor: palette.line), lineWidth: 0.5)
        )
        .task(id: image.src) {
            guard loaded == nil, let loadImage else { return }
            loaded = await loadImage(image.src)
        }
    }
}

/// What a code block is, for the label in its corner and the menu behind
/// it. The value of the `.eddyCode` attribute on the block's paragraph.
final class CodeBlockMark: NSObject {
    let blockID: String
    /// As declared, guessed or picked; nil for plain text.
    let language: String?
    /// Where the block starts, inside a quote.
    let indent: CGFloat
    /// How far the code is scrolled sideways; lines never wrap.
    var scrollX: CGFloat = 0

    let source: String

    init(blockID: String, language: String?, source: String, indent: CGFloat = 0) {
        self.source = source
        self.blockID = blockID
        self.language = language
        self.indent = indent
    }

    /// Height of the strip above the code holding the label.
    static let stripHeight: CGFloat = 22
    /// Space between the block's edge and its code.
    static let inset: CGFloat = 14
    /// Space between the last line of code and the block's bottom edge.
    static let bottomInset: CGFloat = 10

    /// How the label shows a language token: "cpp" as "C++".
    static func displayName(_ language: String?) -> String {
        guard let language = language?.lowercased(), !language.isEmpty else { return "Text" }
        let names: [String: String] = [
            "plaintext": "Text", "plain": "Text", "text": "Text", "txt": "Text", "none": "Text", "nohighlight": "Text",
            "c": "C", "cpp": "C++", "c++": "C++", "cc": "C++", "cxx": "C++", "h": "C", "hpp": "C++",
            "csharp": "C#", "cs": "C#", "c#": "C#", "objc": "Objective-C", "m": "Objective-C",
            "js": "JavaScript", "javascript": "JavaScript", "jsx": "JSX", "mjs": "JavaScript",
            "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX",
            "py": "Python", "python": "Python", "python3": "Python", "rb": "Ruby", "ruby": "Ruby",
            "rs": "Rust", "rust": "Rust", "go": "Go", "golang": "Go", "java": "Java", "kt": "Kotlin", "kotlin": "Kotlin",
            "swift": "Swift", "php": "PHP", "lua": "Lua", "scala": "Scala", "dart": "Dart", "zig": "Zig",
            "sh": "Shell", "shell": "Shell", "bash": "Bash", "zsh": "Zsh", "console": "Console", "fish": "Fish", "powershell": "PowerShell",
            "sql": "SQL", "html": "HTML", "xml": "XML", "svg": "SVG", "css": "CSS", "scss": "SCSS", "json": "JSON",
            "yaml": "YAML", "yml": "YAML", "toml": "TOML", "ini": "INI", "md": "Markdown", "markdown": "Markdown",
            "tex": "TeX", "latex": "LaTeX", "diff": "Diff", "patch": "Diff", "makefile": "Makefile", "make": "Makefile",
            "dockerfile": "Dockerfile", "glsl": "GLSL", "hlsl": "HLSL", "wgsl": "WGSL", "metal": "Metal", "cuda": "CUDA",
            "hs": "Haskell", "haskell": "Haskell", "ml": "OCaml", "ocaml": "OCaml", "ex": "Elixir", "elixir": "Elixir",
            "clj": "Clojure", "clojure": "Clojure", "erl": "Erlang", "erlang": "Erlang", "r": "R", "matlab": "MATLAB",
            "perl": "Perl", "pl": "Perl",
        ]
        if let name = names[language] { return name }
        return language.prefix(1).uppercased() + language.dropFirst()
    }

    /// Whether the token means no highlighting.
    static func isPlain(_ language: String?) -> Bool {
        guard let language = language?.lowercased() else { return true }
        return ["plaintext", "plain", "text", "txt", "none", "nohighlight"].contains(language)
    }
}

/// Marks a comment/reply header paragraph so `DecoratedFragment` draws its top
/// hairline divider and `ReaderTextView` toggles branch folding on click.
final class CommentHeaderMark: NSObject {
    let blockID: String
    let depth: Int
    let isCollapsed: Bool
    let isFirstReply: Bool

    init(blockID: String, depth: Int, isCollapsed: Bool, isFirstReply: Bool) {
        self.blockID = blockID
        self.depth = depth
        self.isCollapsed = isCollapsed
        self.isFirstReply = isFirstReply
    }
}

/// Draws code block backgrounds, comment thread guide rails, comment dividers,
/// and quote bars behind TextKit 2 paragraphs.
/// A code block gets its language in the corner of a strip above the code;
/// `labelRect` (in the fragment's own coordinates) is where that is, for
/// clicks on it.
final class DecoratedFragment: NSTextLayoutFragment {
    enum Kind { case code(CodeBlockMark?), plain }
    var kind: Kind = .plain
    var palette = ReaderPalette.standard
    /// Block quotes the paragraph is inside; each gets a bar.
    var quoteDepth = 0
    /// The same for the paragraph after this one.
    var nextQuoteDepth = 0
    /// Comment nesting depth (0 = main post, 1 = top-level reply, 2+ = nested).
    var commentDepth = 0
    var nextCommentDepth = 0
    /// Set on comment header paragraphs.
    var commentMark: CommentHeaderMark?
    private(set) var labelRect: CGRect = .zero
    /// How much wider the code is than the room it has; it scrolls by that.
    private(set) var codeOverflow: CGFloat = 0

    static let threadStep: CGFloat = 16
    static let maxThreadNest = 6

    private static func threadNest(for depth: Int) -> Int {
        min(max(0, depth - 1), maxThreadNest)
    }

    private var threadNest: Int { Self.threadNest(for: commentDepth) }
    private var nextThreadNest: Int { Self.threadNest(for: nextCommentDepth) }

    /// The code block's box, in the fragment's own coordinates: the whole
    /// column, whatever the length of the code.
    private var codeBox: CGRect {
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        let indent = codeMark?.indent ?? 0
        return CGRect(
            x: indent - layoutFragmentFrame.minX, y: -2,
            width: width - indent, height: layoutFragmentFrame.height - paragraphSpacingBelow() + 4 + CodeBlockMark.bottomInset
        )
    }

    /// Top hairline separating top-level replies/floors.
    private var commentDivider: CGRect? {
        guard let mark = commentMark, mark.depth == 1, !mark.isFirstReply else { return nil }
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        return CGRect(x: -layoutFragmentFrame.minX, y: 6, width: width, height: 1)
    }

    override var renderingSurfaceBounds: CGRect {
        let own = layoutFragmentFrame.offsetBy(dx: -layoutFragmentFrame.minX, dy: -layoutFragmentFrame.minY).insetBy(dx: -8, dy: -6)
        var bounds = super.renderingSurfaceBounds.union(own)
        if case .code = kind { bounds = bounds.union(codeBox.insetBy(dx: -2, dy: -6)) }
        if let divider = commentDivider { bounds = bounds.union(divider.insetBy(dx: 0, dy: -2)) }
        for level in 0..<threadNest { bounds = bounds.union(threadBar(level)) }
        for level in 0..<quoteDepth { bounds = bounds.union(quoteBar(level)) }
        return bounds
    }

    /// Vertical guide rail for one nested comment level, distinct from quote bars.
    private func threadBar(_ level: Int) -> CGRect {
        let top: CGFloat = commentMark != nil && level == threadNest - 1 ? 8 : 0
        let height = layoutFragmentFrame.height - top - (level < nextThreadNest ? 0 : paragraphSpacingBelow())
        return CGRect(
            x: CGFloat(level) * Self.threadStep + 4 - layoutFragmentFrame.minX,
            y: top,
            width: 1.5,
            height: max(0, height)
        )
    }

    /// The bar of one quote level, in the fragment's own coordinates. The
    /// fragment starts at the paragraph's indent; the bars stand in the
    /// column's margin, left of it. A bar stops with the text when its
    /// quote ends here, and runs through the space below the paragraph
    /// when the next one is still inside the quote.
    private func quoteBar(_ level: Int) -> CGRect {
        let baseX = CGFloat(threadNest) * Self.threadStep
        let continues = level < nextQuoteDepth && commentDepth == nextCommentDepth
        let height = layoutFragmentFrame.height - (continues ? 0 : paragraphSpacingBelow())
        return CGRect(x: baseX + CGFloat(level) * 20 + 2 - layoutFragmentFrame.minX, y: 0, width: 3, height: height)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let divider = commentDivider {
            context.saveGState()
            context.setFillColor(palette.line.cgColor)
            context.fill(divider.offsetBy(dx: point.x, dy: point.y))
            context.restoreGState()
        }
        if threadNest > 0 {
            context.saveGState()
            context.setFillColor(palette.outline.cgColor)
            for level in 0..<threadNest {
                let bar = threadBar(level).offsetBy(dx: point.x, dy: point.y)
                if bar.height > 0 { context.fill(bar) }
            }
            context.restoreGState()
        }
        if quoteDepth > 0 {
            context.saveGState()
            context.setFillColor(palette.accent.withAlphaComponent(0.55).cgColor)
            for level in 0..<quoteDepth { context.fill(quoteBar(level).offsetBy(dx: point.x, dy: point.y)) }
            context.restoreGState()
        }
        switch kind {
        case let .code(mark):
            let rect = codeBox.offsetBy(dx: point.x, dy: point.y)
            context.saveGState()
            context.setFillColor(palette.codeBackground.cgColor)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil))
            context.fillPath()
            context.restoreGState()
            drawLabel(mark, in: rect, at: point, context: context)
            // The code at its full length, clipped to the box and shifted
            // by its scroll. TextKit laid the lines out clipped (so they
            // never wrap and the block has the right height); the glyphs
            // past the edge come from drawing each line again whole.
            let inset = CodeBlockMark.inset
            let room = rect.width - 2 * inset
            let lines = codeLines
            codeOverflow = max(0, (lines.map(\.width).max() ?? 0) - room)
            let scroll = min(mark?.scrollX ?? 0, codeOverflow)
            mark?.scrollX = scroll
            context.saveGState()
            context.clip(to: CGRect(x: rect.minX + inset - 4, y: rect.minY, width: room + 8, height: rect.height))
            context.textMatrix = .identity
            for (fragment, line) in zip(textLineFragments, lines) {
                let bounds = fragment.typographicBounds
                let baseline = CGPoint(
                    x: point.x + bounds.minX + fragment.glyphOrigin.x - scroll,
                    y: point.y + bounds.minY + fragment.glyphOrigin.y
                )
                context.saveGState()
                context.translateBy(x: baseline.x, y: baseline.y)
                context.scaleBy(x: 1, y: -1)
                // The text position isn't part of the graphics state: the
                // previous line left it at its own end.
                context.textPosition = .zero
                CTLineDraw(line.line, context)
                context.restoreGState()
            }
            context.restoreGState()
            return
        case .plain:
            break
        }
        super.draw(at: point, in: context)
    }

    /// The language, top right, with a mark that it opens a menu.
    private func drawLabel(_ mark: CodeBlockMark?, in rect: CGRect, at point: CGPoint, context: CGContext) {
        let text = CodeBlockMark.displayName(mark?.language) + " ▾"
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: palette.secondary,
        ])
        let size = label.size()
        let origin = CGPoint(x: rect.maxX - 12 - size.width, y: rect.minY + (CodeBlockMark.stripHeight - size.height) / 2 + 2)
        // Generous, for clicking: the whole corner of the strip.
        labelRect = CGRect(x: origin.x - 10, y: rect.minY, width: size.width + 22, height: CodeBlockMark.stripHeight + 2)
            .offsetBy(dx: -point.x, dy: -point.y)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        label.draw(at: origin)
        NSGraphicsContext.restoreGraphicsState()
    }

    private var builtCodeLines: [(line: CTLine, width: CGFloat)]?

    /// Each line of the code set whole, with its width, from the text
    /// TextKit gave each line fragment.
    private var codeLines: [(line: CTLine, width: CGFloat)] {
        if let builtCodeLines { return builtCodeLines }
        guard let paragraph = textElement as? NSTextParagraph else { return [] }
        let text = paragraph.attributedString
        let lines = textLineFragments.map { fragment in
            let range = NSIntersectionRange(fragment.characterRange, NSRange(location: 0, length: text.length))
            let piece = text.attributedSubstring(from: range).mutableCopy() as! NSMutableAttributedString
            // Line separators and the final newline take no room.
            while piece.length > 0, let last = piece.string.unicodeScalars.last, last == "\u{2028}" || last == "\n" {
                piece.deleteCharacters(in: NSRange(location: piece.length - 1, length: 1))
            }
            let line = CTLineCreateWithAttributedString(piece)
            return (line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        builtCodeLines = lines
        return lines
    }

    /// The code block's mark, when this is one.
    var codeMark: CodeBlockMark? {
        if case let .code(mark) = kind { return mark }
        return nil
    }

    /// Scrolls the code sideways by `delta` points; whether anything moved.
    func scrollCode(by delta: CGFloat) -> Bool {
        guard let mark = codeMark, codeOverflow > 0 else { return false }
        let target = min(max(0, mark.scrollX + delta), codeOverflow)
        guard target != mark.scrollX else { return false }
        mark.scrollX = target
        return true
    }

    private func paragraphSpacingBelow() -> CGFloat {
        guard let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
              let style = paragraph.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        else { return 0 }
        return style.paragraphSpacing
    }
}
