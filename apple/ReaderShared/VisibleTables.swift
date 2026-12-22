#if os(iOS)
import UIKit
typealias TableHost = UIView
typealias TableAttachment = ReaderTable
#else
import AppKit
typealias TableHost = NSView
#endif

/// These are in-memory tables, not file attachments. TextKit reserves the
/// space, but doesn't always mount an attachment provider for them. Attach
/// just the grids in its viewport and keep horizontal offsets during reflow.
@MainActor
final class VisibleTables {
    private var mounted: [ObjectIdentifier: TableHost] = [:]
    private var updating = false

    func update(in host: TableHost, manager: NSTextLayoutManager?, origin: CGPoint) {
        guard !updating, let manager, let viewport = manager.textViewportLayoutController.viewportRange else { return }
        updating = true
        defer { updating = false }
        var visible: [ObjectIdentifier: TableHost] = [:]
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let start = fragment.rangeInElement.location
            if start.compare(viewport.endLocation) != .orderedAscending { return false }
            guard let paragraph = fragment.textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
                  let table = paragraph.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? TableAttachment
            else { return true }
            let line = fragment.layoutFragmentFrame
            var frame = fragment.frameForTextAttachment(at: start).offsetBy(dx: line.minX + origin.x, dy: line.minY + origin.y)
            #if os(iOS)
            if frame.width <= 0 || frame.height <= 0 {
                // TextKit may return zero bounds for a view-only attachment.
                frame = CGRect(x: line.minX + origin.x, y: line.minY + origin.y,
                               width: min(table.gridSize.width, line.width), height: table.gridSize.height)
            }
            #endif
            guard frame.width > 0, frame.height > 0 else { return true }
            let key = ObjectIdentifier(table)
            let view: TableHost
            #if os(macOS)
            if let existing = self.mounted[key], existing.frame.width != frame.width {
                existing.removeFromSuperview()
                self.mounted[key] = nil
            }
            #endif
            if let existing = self.mounted[key] {
                view = existing
            } else {
                view = table.makeView()
                host.addSubview(view)
            }
            if view.frame != frame { view.frame = frame }
            visible[key] = view
            return true
        }
        for (id, view) in mounted where visible[id] == nil { view.removeFromSuperview() }
        mounted = visible
    }
}
