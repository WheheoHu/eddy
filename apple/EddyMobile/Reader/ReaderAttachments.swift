import EddyKit
import SwiftMath
import UIKit

/// Keep every formula, including an unparseable one, one UTF-16 unit wide.
final class ReaderFormula: NSTextAttachment {
    private let descent: CGFloat
    let markdown: String

    @MainActor
    init(_ tex: String, size: CGFloat, color: UIColor, display: Bool) {
        markdown = display ? "$$\n\(tex)\n$$" : "$\(tex)$"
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
        let canvas = CGSize(width: min(4096, max(1, ceil(fit.width))), height: min(1024, max(1, ceil(fit.height))))
        content.frame = CGRect(origin: .zero, size: canvas)
        content.backgroundColor = .clear
        content.setNeedsLayout()
        content.layoutIfNeeded()
        descent = display ? 0 : label.displayList?.descent ?? 0
        super.init(data: nil, ofType: nil)
        image = UIGraphicsImageRenderer(size: canvas).image { renderer in
            let context = renderer.cgContext
            if let displayList = label.displayList, content === label {
                // SwiftMath draws in Core Text coordinates, with a bottom-left origin.
                context.translateBy(x: 0, y: canvas.height)
                context.scaleBy(x: 1, y: -1)
                displayList.draw(context)
            } else {
                content.layer.render(in: context)
            }
        }
        bounds = CGRect(x: 0, y: -descent, width: canvas.width, height: canvas.height)
        accessibilityLabel = tex
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation,
                                   textContainer: NSTextContainer?, proposedLineFragment line: CGRect, position: CGPoint) -> CGRect {
        let scale = min(1, max(1, line.width) / bounds.width)
        return CGRect(x: 0, y: -descent * scale, width: bounds.width * scale, height: bounds.height * scale)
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
    let load: @MainActor (String) async -> UIImage?
    static let imageHeight: CGFloat = 112

    @MainActor
    init(rows: [TableRowView], style: MobileTextStyle, load: @escaping @MainActor (String) async -> UIImage?) {
        self.rows = rows
        self.load = load
        background = style.palette.codeBackground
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
                        title.append(NSAttributedString(attachment: ReaderFormula(run.text, size: size, color: style.palette.ink, display: false)))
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

private final class TableScrollView: UIScrollView {
    private var tasks: [Task<Void, Never>] = []
    deinit { tasks.forEach { $0.cancel() } }
    required init?(coder: NSCoder) { nil }

    init(table: ReaderTable) {
        super.init(frame: .zero)
        let scroll = self
        scroll.contentSize = table.gridSize
        scroll.showsVerticalScrollIndicator = false
        scroll.isDirectionalLockEnabled = true
        for cell in table.cells {
            let box = UIView(frame: cell.frame)
            if cell.header { box.backgroundColor = table.background }
            box.layer.borderWidth = 0.5
            box.layer.borderColor = Theme.uiText3.withAlphaComponent(0.32).cgColor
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
                box.addSubview(photo)
                y += ReaderTable.imageHeight
                tasks.append(Task { @MainActor [weak photo] in
                    let image = await table.load(picture.src)
                    if !Task.isCancelled { photo?.image = image ?? UIImage(systemName: "photo") }
                })
            }
        }
    }
}
