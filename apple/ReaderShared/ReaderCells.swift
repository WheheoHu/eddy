import EddyKit

/// Translations use source row and cell indices, not visual columns after spans.
func readerRows(_ rows: [TableRowView], id: String, translations: [String: String],
                translationOnly: Bool, parse: (String) -> [RunView]) -> [TableRowView] {
    guard !translations.isEmpty else { return rows }
    return rows.enumerated().map { r, row in
        TableRowView(cells: row.cells.enumerated().map { c, cell in
            guard let text = translations["\(id)#r\(r)c\(c)"], !text.isEmpty,
                  text != cell.runs.map(\.text).joined() else { return cell }
            let separator = RunView(text: "\n", style: 0, link: nil, math: false, image: nil)
            let original = translationOnly || cell.runs.isEmpty ? [] : cell.runs + [separator]
            return TableCellView(header: cell.header, colspan: cell.colspan, rowspan: cell.rowspan,
                                 runs: original + parse(text), images: cell.images)
        })
    }
}
