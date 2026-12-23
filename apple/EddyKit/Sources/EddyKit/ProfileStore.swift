import Foundation

public struct EddyProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let defaultID = "default"

    public let id: String
    public var name: String
    public var hasCustomName: Bool
    public var serverHost: String?
    public let createdAt: Date

    public init(id: String, name: String, hasCustomName: Bool = false, serverHost: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.hasCustomName = hasCustomName
        self.serverHost = serverHost
        self.createdAt = createdAt
    }

    public var isDefault: Bool { id == Self.defaultID }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let host = serverHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return host.isEmpty ? "Local Library" : host
    }

    fileprivate static func legacy() -> Self {
        EddyProfile(id: defaultID, name: "Default")
    }
}

public struct EddyProfileManifest: Codable, Equatable, Sendable {
    public var version: Int
    public var activeProfileID: String
    public var profiles: [EddyProfile]

    public init(version: Int = 1, activeProfileID: String, profiles: [EddyProfile]) {
        self.version = version
        self.activeProfileID = activeProfileID
        self.profiles = profiles
    }

    // The store keeps at least one profile and repairs missing selections on load.
    fileprivate var active: EddyProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles[0]
    }

    fileprivate func index(of id: String) throws -> Int {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw EddyProfileError.profileNotFound(id)
        }
        return index
    }
}

public enum EddyProfileError: Error, LocalizedError, Equatable {
    case profileNotFound(String)
    case invalidName
    case unsupportedInSingleDirectoryMode
    case storageFailure(String)

    public var errorDescription: String? {
        switch self {
        case .profileNotFound: "The library could not be found."
        case .invalidName: "Enter a library name."
        case .unsupportedInSingleDirectoryMode: "Libraries cannot be added or removed when using a custom data directory."
        case let .storageFailure(message): message
        }
    }
}

/// One store per app. Only the manifest is shared by libraries. The legacy
/// library keeps its original engine directory and Keychain service.
public final class EddyProfileStore: @unchecked Sendable {
    public static let shared = EddyProfileStore()

    public let isSingleDirectoryOverride: Bool
    private let root: URL
    private let baseService: String
    private let clearKeychain: (String) -> Bool
    private let lock = NSLock()
    private var manifest = EddyProfileManifest(activeProfileID: EddyProfile.defaultID, profiles: [.legacy()])
    private var loadFailure: EddyProfileError?

    private var manifestURL: URL { root.appendingPathComponent("profiles.json") }
    private var profilesDirectory: URL { root.appendingPathComponent("profiles", isDirectory: true) }

    public init(
        rootDirectory: URL? = nil,
        baseKeychainService: String? = nil,
        singleDirectoryOverride: (directory: URL, keychainService: String)? = nil,
        clearKeychain: ((String) -> Bool)? = nil
    ) {
        let useEnvironment = rootDirectory == nil && EddyPaths.isOverridden
        isSingleDirectoryOverride = singleDirectoryOverride != nil || useEnvironment
        root = singleDirectoryOverride?.directory ?? rootDirectory ?? EddyPaths.dataDirectory
        baseService = singleDirectoryOverride?.keychainService
            ?? (useEnvironment ? EddyPaths.keychainService : baseKeychainService ?? "dev.eddy.Eddy")
        self.clearKeychain = clearKeychain ?? { KeychainPlatform(service: $0).secretClear() }
        if !isSingleDirectoryOverride { load() }
    }

    public var profiles: [EddyProfile] { lock.withLock { manifest.profiles } }
    public var activeProfile: EddyProfile { lock.withLock { manifest.active } }

    public func profile(id: String) -> EddyProfile? {
        lock.withLock { manifest.profiles.first { $0.id == id } }
    }

    public func dataDirectory(for profile: EddyProfile) -> URL {
        lock.withLock {
            if manifest.profiles.contains(where: { $0.id == profile.id }) {
                try? prepareDirectory(for: profile)
            }
            return directoryURL(for: profile)
        }
    }

    public func keychainService(for profile: EddyProfile) -> String {
        KeychainPlatform.keychainService(forProfileID: profile.id, base: baseService)
    }

    @discardableResult
    public func addProfile(
        name: String? = nil, serverHost: String? = nil, activate: Bool = false
    ) throws -> EddyProfile {
        guard !isSingleDirectoryOverride else { throw EddyProfileError.unsupportedInSingleDirectoryMode }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let host = Self.hostLabel(from: serverHost)
        let profile = EddyProfile(
            id: UUID().uuidString.lowercased(),
            name: trimmed.isEmpty ? host ?? "New Library" : trimmed,
            hasCustomName: !trimmed.isEmpty,
            serverHost: host
        )
        var prepared = false
        do {
            return try update { next in
                try prepareDirectory(for: profile)
                prepared = true
                next.profiles.append(profile)
                if activate { next.activeProfileID = profile.id }
                return profile
            }
        } catch {
            // If the atomic write failed, discard only the new, still-empty directory.
            if prepared { _ = rmdir(directoryURL(for: profile).path) }
            throw error
        }
    }

    @discardableResult
    public func renameProfile(id: String, name: String) throws -> EddyProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EddyProfileError.invalidName }
        return try update { next in
            let index = try next.index(of: id)
            next.profiles[index].name = trimmed
            next.profiles[index].hasCustomName = true
            return next.profiles[index]
        }
    }

    @discardableResult
    public func selectProfile(id: String) throws -> EddyProfile {
        try update { next in
            let index = try next.index(of: id)
            next.activeProfileID = id
            return next.profiles[index]
        }
    }

    @discardableResult
    public func syncServerMetadata(id: String, serverURL: String?) -> EddyProfile? {
        let host = Self.hostLabel(from: serverURL)
        return try? update { next in
            let index = try next.index(of: id)
            var profile = next.profiles[index]
            if !profile.hasCustomName {
                if let host {
                    profile.name = host
                } else if profile.name == profile.serverHost {
                    profile.name = profile.isDefault ? "Default" : "Local Library"
                }
            }
            profile.serverHost = host
            next.profiles[index] = profile
            return profile
        }
    }

    /// Stop using and release this library's engine before removing its files.
    @discardableResult
    public func removeProfile(id: String) throws -> EddyProfile {
        guard !isSingleDirectoryOverride else { throw EddyProfileError.unsupportedInSingleDirectoryMode }
        return try update { next in
            let index = try next.index(of: id)
            let profile = next.profiles.remove(at: index)
            if !profile.isDefault { try rejectSymlink(profilesDirectory) }
            guard clearKeychain(keychainService(for: profile)) else {
                throw EddyProfileError.storageFailure("Could not clear the library’s saved credentials.")
            }
            if profile.isDefault {
                // Mirror OWNED and MARKER in eddy-core/src/erase.rs. Never remove
                // the root itself, the manifest, sibling libraries or unrelated files.
                for name in [
                    "eddy.sqlite3", "eddy.sqlite3-wal", "eddy.sqlite3-shm", "eddy.sqlite3-journal",
                    "blobs", "index", "rulepacks", "spool", "video-jobs", "control.sock",
                    "control.path", "erase-on-open",
                ] {
                    try removeIfPresent(root.appendingPathComponent(name))
                }
            } else {
                try removeIfPresent(directoryURL(for: profile))
            }
            if next.profiles.isEmpty { next.profiles = [.legacy()] }
            if profile.isDefault || id == next.activeProfileID { next.activeProfileID = next.profiles[0].id }
            return next.active
        }
    }

    public func openEngine(
        for profile: EddyProfile, cacheLimit: UInt64 = 2 * 1024 * 1024 * 1024
    ) throws -> EddyEngine {
        try lock.withLock {
            _ = try manifest.index(of: profile.id)
            return try open(profile, cacheLimit: cacheLimit)
        }
    }

    public func openActiveEngine(
        cacheLimit: UInt64 = 2 * 1024 * 1024 * 1024
    ) throws -> (EddyProfile, EddyEngine) {
        try lock.withLock {
            let profile = manifest.active
            return (profile, try open(profile, cacheLimit: cacheLimit))
        }
    }

    private func open(_ profile: EddyProfile, cacheLimit: UInt64) throws -> EddyEngine {
        if let loadFailure { throw loadFailure }
        try prepareDirectory(for: profile)
        return try EddyEngine(
            dataDir: directoryURL(for: profile).path,
            platform: KeychainPlatform(service: keychainService(for: profile)),
            defaultCacheLimit: cacheLimit
        )
    }

    /// Store only a display host, never a URL's credentials, query or path.
    public static func hostLabel(from rawURL: String?) -> String? {
        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let hasScheme = raw.contains("://")
        let url = hasScheme ? raw : "https://" + raw
        guard let parts = URLComponents(string: url), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host?.lowercased(),
              !host.isEmpty, !host.hasPrefix("."), !host.contains(".."),
              !host.contains(where: { $0.isWhitespace || "/@?#\\".contains($0) }) else { return nil }
        guard let port = parts.port else { return host }
        guard (1...65535).contains(port) else { return nil }
        // A label passed back to addProfile can include an explicit, non-default port.
        if hasScheme, port == (scheme == "https" ? 443 : 80) { return host }
        return "\(host):\(port)"
    }

    private func directoryURL(for profile: EddyProfile) -> URL {
        profile.isDefault ? root : profilesDirectory.appendingPathComponent(profile.id, isDirectory: true)
    }

    // A replaced parent directory must never redirect recursive deletion to another library.
    private func rejectSymlink(_ directory: URL) throws {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw EddyProfileError.storageFailure("A library directory cannot be a symbolic link.")
            }
        } catch CocoaError.fileReadNoSuchFile {
            // An absent directory can safely be created.
        }
    }

    private func prepareDirectory(for profile: EddyProfile) throws {
        let url = directoryURL(for: profile)
        if !profile.isDefault {
            try rejectSymlink(profilesDirectory)
            try rejectSymlink(url)
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // The engine may already have completed an erase on open.
        }
    }

    private func load() {
        do {
            let data = try Data(contentsOf: manifestURL)
            let stored = try JSONDecoder().decode(EddyProfileManifest.self, from: data)
            guard stored.version == 1 else {
                loadFailure = .storageFailure("Unsupported library manifest version.")
                return
            }
            // IDs become paths and Keychain service names. Only accept IDs issued by the store.
            var seen = Set<String>()
            if !stored.profiles.isEmpty, stored.profiles.allSatisfy({
                ($0.isDefault || UUID(uuidString: $0.id)?.uuidString.lowercased() == $0.id) && seen.insert($0.id).inserted
            }) {
                manifest = stored
                if seen.contains(stored.activeProfileID) { return }
                manifest.activeProfileID = stored.profiles[0].id
            }
        } catch CocoaError.fileReadNoSuchFile, is DecodingError {
            // First run or malformed manifest. Leave all existing library data in place.
        } catch {
            // A temporarily unreadable file must not be overwritten with a fresh manifest.
            loadFailure = .storageFailure(error.localizedDescription)
            return
        }
        try? save(manifest)
    }

    private func save(_ next: EddyProfileManifest) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: manifestURL, options: .atomic)
    }

    /// Serialize edits and publish a new snapshot only after its atomic write succeeds.
    private func update<T>(_ edit: (inout EddyProfileManifest) throws -> T) throws -> T {
        try lock.withLock {
            if let loadFailure { throw loadFailure }
            do {
                var next = manifest
                let result = try edit(&next)
                if !isSingleDirectoryOverride, next != manifest { try save(next) }
                manifest = next
                return result
            } catch let error as EddyProfileError {
                throw error
            } catch {
                throw EddyProfileError.storageFailure(error.localizedDescription)
            }
        }
    }
}
