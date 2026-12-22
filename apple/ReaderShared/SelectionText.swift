import EddyKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// TextKit uses U+FFFC for an attachment. A note needs the selected content
/// after the original article is closed, including formulas and image labels.
extension NSAttributedString {
    @MainActor
    func noteText(in range: NSRange) -> String {
        var result = ""
        enumerateAttribute(.attachment, in: range) { attachment, part, _ in
            if let table = attachment as? TableAttachment {
                result += table.rows.map { row in
                    row.cells.map { cell in
                        let text = cell.runs.map { $0.math ? "$\($0.text)$" : $0.text }.joined()
                        return ([text] + cell.images.map(\.alt)).filter { !$0.isEmpty }.joined(separator: " ")
                    }.joined(separator: "\t")
                }.joined(separator: "\n")
                return
            }
            #if os(iOS)
            if let math = attachment as? ReaderFormula { result += math.markdown; return }
            if let photo = attachment as? ReaderIllustration { result += photo.accessibilityLabel ?? "Image"; return }
            #else
            if let math = attachment as? MathAttachment { result += math.markdown; return }
            if let photo = attachment as? ImageAttachment { result += photo.alt.isEmpty ? "Image" : photo.alt; return }
            #endif
            result += (string as NSString).substring(with: part)
        }
        return result.replacingOccurrences(of: "\u{2028}", with: "\n")
    }
}
