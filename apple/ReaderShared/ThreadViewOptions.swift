import EddyKit

/// Session-only projection. Keep the original IDs even when a parent is filtered out.
struct ThreadViewOptions: Equatable {
    var opOnly = false
    var collapsed: Set<String> = []

    struct Entry {
        let block: BlockView
        var hiddenReplies: Int?
    }

    struct Projection {
        var entries: [Entry] = []
        var fallback: [String: String] = [:]
        var replies = 0
        var opReplies = 0
    }

    func project(_ blocks: [BlockView]) -> Projection {
        var result = Projection()
        var folded: (depth: UInt8, index: Int)?
        var include = true
        var previous: String?
        for block in blocks {
            let depth = block.commentDepth
            var hidden: Int?
            if depth == 0 {
                folded = nil
                include = true
            } else if case let .commentHeader(_, isOp, _, _, _) = block.kind {
                result.replies += 1
                if isOp { result.opReplies += 1 }
                // Even a filtered-out sibling ends the previous subtree.
                if let root = folded, depth <= root.depth { folded = nil }
                include = !opOnly || isOp
                if let root = folded {
                    if include { result.entries[root.index].hiddenReplies? += 1 }
                    include = false
                } else if include, collapsed.contains(block.id) {
                    folded = (depth, result.entries.count)
                    hidden = 0
                }
            }
            if include {
                result.entries.append(Entry(block: block, hiddenReplies: hidden))
                previous = block.id
                if hidden != nil { include = false }
            } else if let previous {
                result.fallback[block.id] = previous
            }
        }
        return result
    }

    mutating func toggle(_ id: String) {
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
    }

    mutating func collapse(_ blocks: [BlockView], nestedOnly: Bool) {
        collapsed.removeAll()
        var foldedDepth: UInt8?
        for block in blocks {
            if block.commentDepth == 0 { foldedDepth = nil }
            guard case let .commentHeader(_, isOp, _, _, _) = block.kind else { continue }
            if let depth = foldedDepth, block.commentDepth > depth { continue }
            foldedDepth = nil
            guard (!opOnly || isOp), block.commentDepth >= (nestedOnly ? 2 : 1) else { continue }
            collapsed.insert(block.id)
            foldedDepth = block.commentDepth
        }
    }
}
