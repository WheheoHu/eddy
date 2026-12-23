import EddyKit
import SwiftMath
import UIKit

/// Keep every formula, including an unparseable one, one UTF-16 unit wide.
final class ReaderFormula: NSTextAttachment {
    private final class Rendered {
        let image: UIImage
        let bounds: CGRect

        init(image: UIImage, descent: CGFloat) {
            self.image = image
            bounds = CGRect(origin: CGPoint(x: 0, y: -descent), size: image.size)
        }
    }

    private static let cache: NSCache<NSArray, Rendered> = {
        let cache = NSCache<NSArray, Rendered>()
        cache.countLimit = 256
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private let key: NSArray
    private let render: @MainActor () -> Rendered
    // Layout can revisit distant paragraphs after a bitmap has been evicted.
    // Keep the metrics so that only a draw needs to rasterize it again.
    private var measuredBounds: CGRect?
    let markdown: String

    @MainActor
    init(_ tex: String, size: CGFloat, color: UIColor, display: Bool) {
        markdown = display ? "$$\n\(tex)\n$$" : "$\(tex)$"
        let ink = color.resolvedColor(with: .current)
        key = [tex, display, size, ink]
        render = { ReaderFormula.draw(tex, size: size, color: ink, display: display) }
        super.init(data: nil, ofType: nil)
        accessibilityLabel = tex
    }

    required init?(coder: NSCoder) { nil }

    // Building an attributed string doesn't need bitmaps. Defer SwiftMath
    // until layout asks, and let the cache alone retain the rendered pixels.
    private var rendered: Rendered? {
        if let hit = Self.cache.object(forKey: key) { return hit }
        guard Thread.isMainThread else { return nil }
        let result = MainActor.assumeIsolated { render() }
        if let cg = result.image.cgImage {
            Self.cache.setObject(result, forKey: key, cost: cg.bytesPerRow * cg.height)
        }
        return result
    }

    override var image: UIImage? {
        get { rendered?.image }
        set { super.image = newValue }
    }

    override var bounds: CGRect {
        get {
            if let measuredBounds { return measuredBounds }
            guard let box = rendered?.bounds else { return .zero }
            measuredBounds = box
            return box
        }
        set { super.bounds = newValue }
    }

    @MainActor
    private static func draw(_ tex: String, size: CGFloat, color: UIColor, display: Bool) -> Rendered {
        let label = MTMathUILabel()
        label.font = MathFont.latinModernFont.mtfont(size: size)
        label.labelMode = display ? .display : .text
        label.textColor = color
        label.latex = MathSource.normalized(tex)
        let content: UIView
        if label.error == nil, let list = label.mathList {
            MathSource.sanitize(list)
            content = label
        } else {
            let fallback = UILabel()
            fallback.text = tex
            fallback.font = .monospacedSystemFont(ofSize: size * 0.85, weight: .regular)
            fallback.textColor = color
            content = fallback
        }
        let fit = content.intrinsicContentSize
        let natural = CGSize(width: max(1, ceil(fit.width)), height: max(1, ceil(fit.height)))
        let scale = min(1, 960 / natural.width, 384 / natural.height)
        let canvas = CGSize(width: min(960, ceil(natural.width * scale)), height: min(384, ceil(natural.height * scale)))
        content.frame = CGRect(origin: .zero, size: natural)
        content.backgroundColor = .clear
        content.setNeedsLayout()
        content.layoutIfNeeded()
        let descent = display ? 0 : (label.displayList?.descent ?? 0) * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: canvas, format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: scale, y: scale)
            if let displayList = label.displayList, content === label {
                // SwiftMath draws in Core Text coordinates, with a bottom-left origin.
                context.translateBy(x: 0, y: natural.height)
                context.scaleBy(x: 1, y: -1)
                displayList.draw(context)
            } else {
                content.layer.render(in: context)
            }
        }
        return Rendered(image: image, descent: descent)
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        let box = bounds
        let scale = min(1, max(1, line.width) / max(1, box.width))
        return box.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

/// A single TextKit object. Its view scrolls horizontally while vertical pans
/// belong to the article. Reserve image space before requesting any bitmaps.
final class ReaderTable: NSTextAttachment {
    struct Cell {
        let frame: CGRect
        let title: NSAttributedString
        let images: [TableImageView]
        let header: Bool
    }
    let rows: [TableRowView]
    let cells: [Cell]
    let gridSize: CGSize
    let background: UIColor
    let border: UIColor
    let firstImage: Int
    let openImage: ((Int) -> Void)?
    let load: @MainActor (String, CGFloat) async -> UIImage?
    static let imageHeight: CGFloat = 112

    @MainActor
    init(rows: [TableRowView], style: MobileTextStyle, firstImage: Int, openImage: ((Int) -> Void)?,
         load: @escaping @MainActor (String, CGFloat) async -> UIImage?) {
        self.rows = rows
        self.load = load
        self.firstImage = firstImage
        self.openImage = openImage
        background = style.palette.codeBackground
        border = style.palette.muted.withAlphaComponent(0.32)
        let size = style.typography.size * 0.87
        let column = max(116, size * 9)
        var heights = Array(repeating: ceil(size + 18), count: rows.count)
        var taken: [Int: Int] = [:]
        var slots: [(Int, Int, Int, Int, NSAttributedString, TableCellView)] = []
        var columns = 0
        for (r, row) in rows.enumerated() {
            var c = 0
            for cell in row.cells {
                let width = min(64, max(1, Int(cell.colspan)))
                let end = min(rows.count, r + max(1, Int(cell.rowspan)))
                while let occupied = (c..<(c + width)).first(where: { (taken[$0] ?? 0) > r }) { c = occupied + 1 }
                for j in c..<(c + width) { taken[j] = end }
                let title = NSMutableAttributedString()
                for run in cell.runs {
                    if run.math {
                        let formula = style.formula(run.text, size: size, color: style.palette.ink, display: false)
                        title.append(NSAttributedString(attachment: formula))
                    } else {
                        let font = style.typography.font(size: size, bold: cell.header || run.style & 1 != 0)
                        title.append(NSAttributedString(string: run.text, attributes: [.font: font, .foregroundColor: style.palette.ink]))
                    }
                }
                style.typography.typeset(title)
                let fit = title.boundingRect(with: CGSize(width: column * CGFloat(width) - 20, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                let required = ceil(fit.height) + 18 + CGFloat(cell.images.count) * Self.imageHeight
                heights[end - 1] += max(0, required - heights[r..<end].reduce(0, +))
                slots.append((r, end, c, width, title, cell))
                c += width
                columns = max(columns, c)
            }
        }
        var y: [CGFloat] = [0]
        for height in heights { y.append(y.last! + height) }
        cells = slots.map { r, end, c, span, text, cell in
            Cell(frame: CGRect(x: CGFloat(c) * column, y: y[r], width: CGFloat(span) * column, height: y[end] - y[r]),
                 title: text, images: cell.images, header: cell.header)
        }
        gridSize = CGSize(width: column * CGFloat(columns), height: y.last ?? 0)
        super.init(data: nil, ofType: nil)
        accessibilityLabel = "Table"
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        CGRect(x: 0, y: 0, width: min(max(1, line.width - 2), gridSize.width), height: gridSize.height)
    }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any],
                        location: any NSTextLocation, textContainer: NSTextContainer?) -> UIImage? { nil }

    @MainActor func makeView() -> UIView { TableScrollView(table: self) }
}

final class TableScrollView: UIScrollView {
    private var tasks: [Task<Void, Never>] = []
    private let openImage: ((Int) -> Void)?
    deinit { tasks.forEach { $0.cancel() } }
    required init?(coder: NSCoder) { nil }

    init(table: ReaderTable) {
        openImage = table.openImage
        super.init(frame: .zero)
        let scroll = self
        scroll.contentSize = table.gridSize
        scroll.showsVerticalScrollIndicator = false
        scroll.isDirectionalLockEnabled = true
        var index = table.firstImage
        for cell in table.cells {
            let box = UIView(frame: cell.frame)
            if cell.header { box.backgroundColor = table.background }
            box.layer.borderWidth = 0.5
            box.layer.borderColor = table.border.cgColor
            scroll.addSubview(box)
            let title = UILabel(frame: box.bounds.insetBy(dx: 10, dy: 7))
            title.frame.size.height -= CGFloat(cell.images.count) * ReaderTable.imageHeight
            title.numberOfLines = 0
            title.attributedText = cell.title
            box.addSubview(title)
            var y = title.frame.maxY
            for picture in cell.images {
                let photo = UIImageView(frame: CGRect(x: 6, y: y, width: box.bounds.width - 12, height: ReaderTable.imageHeight - 4))
                photo.contentMode = .scaleAspectFit
                photo.isAccessibilityElement = true
                photo.accessibilityLabel = picture.alt
                photo.isUserInteractionEnabled = true
                photo.accessibilityTraits.insert(.button)
                photo.tag = index
                index += 1
                photo.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(open(_:))))
                box.addSubview(photo)
                y += ReaderTable.imageHeight
                let width = max(photo.bounds.width, photo.bounds.height)
                tasks.append(Task { @MainActor [weak photo] in
                    let image = await table.load(picture.src, width)
                    if !Task.isCancelled { photo?.image = image ?? UIImage(systemName: "photo") }
                })
            }
        }
    }

    @objc private func open(_ tap: UITapGestureRecognizer) {
        if let index = tap.view?.tag { openImage?(index) }
    }
}
