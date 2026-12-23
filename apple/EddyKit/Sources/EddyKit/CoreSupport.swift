import Foundation

/// Swift-side helpers layered on top of the generated UniFFI bindings in `Generated/`.
public enum EddyCore {
    /// Version of the Rust core, which is released separately from the app.
    public static var version: String { coreVersion() }

    /// The core's version with the commit it was built from.
    public static var build: String { "\(coreVersion()) (\(coreCommit()))" }

    /// Opens the engine on the default data directory with keychain-backed secrets.
    public static func openDefault(cacheLimit: UInt64 = 2 * 1024 * 1024 * 1024) throws -> EddyEngine {
        try EddyEngine(
            dataDir: EddyPaths.dataDirectory.path,
            platform: KeychainPlatform(service: EddyPaths.keychainService),
            defaultCacheLimit: cacheLimit
        )
    }

    /// Returns the profile and engine together so callers can associate updates with the right library.
    public static func openActive(
        store: EddyProfileStore = .shared, cacheLimit: UInt64 = 2 * 1024 * 1024 * 1024
    ) throws -> (EddyProfile, EddyEngine) {
        try store.openActiveEngine(cacheLimit: cacheLimit)
    }

    /// Opens a library without changing the stored selection.
    public static func open(
        profile: EddyProfile, store: EddyProfileStore = .shared, cacheLimit: UInt64 = 2 * 1024 * 1024 * 1024
    ) throws -> EddyEngine {
        try store.openEngine(for: profile, cacheLimit: cacheLimit)
    }
}

public extension BlockKindView {
    /// Plain text of a block, for debugging and simple renderers.
    var plainText: String {
        func join(_ runs: [RunView]) -> String {
            runs.map {
                if $0.math { return "$\($0.text)$" }
                if $0.image != nil { return $0.text.isEmpty ? "" : "[\($0.text)]" }
                return $0.text
            }.joined()
        }
        switch self {
        case let .heading(_, runs), let .paragraph(runs): return join(runs)
        case let .listItem(_, _, _, _, runs): return join(runs)
        case let .code(_, text, _): return text
        case let .math(tex): return "$$\(tex)$$"
        case let .image(src, alt, _, _, caption): return "[image \(alt.isEmpty ? src : alt)] \(join(caption))"
        case let .table(rows): return rows.map { $0.cells.map { join($0.runs) }.joined(separator: " | ") }.joined(separator: "\n")
        case let .media(_, src, _, _): return "[media \(src)]"
        case let .commentHeader(author, isOp, floor, time, score):
            var parts: [String] = []
            if let floor, !floor.isEmpty { parts.append(floor) }
            if !author.isEmpty { parts.append(isOp ? "\(author) (OP)" : author) } else if isOp { parts.append("OP") }
            if let time, !time.isEmpty { parts.append(time) }
            if let score, !score.isEmpty { parts.append(score) }
            return parts.joined(separator: " · ")
        case .rule: return "———"
        }
    }
}
