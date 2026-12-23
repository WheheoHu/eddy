import Foundation
import os
import Security

/// Kept injectable so failure paths can be checked without touching a user's keychain.
protocol KeychainItems {
    func read(_ account: String) -> (OSStatus, Data?)
    func add(_ account: String, _ data: Data) -> OSStatus
    func update(_ account: String, _ data: Data) -> OSStatus
    func delete(_ account: String?) -> OSStatus
    func accounts() -> [String]
}

private struct SystemKeychain: KeychainItems {
    let service: String

    private func query(_ account: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
        if let account { q[kSecAttrAccount as String] = account }
        return q
    }

    func read(_ account: String) -> (OSStatus, Data?) {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        return (status, result as? Data)
    }

    func add(_ account: String, _ data: Data) -> OSStatus {
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil)
    }

    func update(_ account: String, _ data: Data) -> OSStatus {
        SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
    }

    func delete(_ account: String?) -> OSStatus {
        SecItemDelete(query(account) as CFDictionary)
    }

    func accounts() -> [String] {
        var q = query(nil)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// One JSON bundle per service keeps ad-hoc development builds to one ACL
/// prompt on launch. A failed or corrupt read never permits an empty rewrite.
public final class KeychainPlatform: PlatformServices, @unchecked Sendable {
    public static func keychainService(forProfileID id: String, base: String = "dev.eddy.Eddy") -> String {
        id == EddyProfile.defaultID ? base : "\(base).profile.\(id)"
    }

    private static let primary = "secrets"
    private static let backup = "secrets.backup"
    private let items: KeychainItems
    private let dualSlot: Bool
    private let retryReads: Bool
    private let logger: Logger
    private let lock = NSLock()
    private var secrets: [String: String] = [:]
    private var loaded = false
    private var recovery: Data?

    private static var adHoc: Bool {
        #if os(macOS)
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess,
              let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32
        else { return true }
        return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
        #else
        return false
        #endif
    }

    public convenience init(service: String = "dev.eddy.Eddy") {
        #if os(iOS)
        let retry = true
        #else
        let retry = false
        #endif
        self.init(service: service, items: SystemKeychain(service: service), dualSlot: Self.adHoc, retryReads: retry)
    }

    init(service: String, items: KeychainItems, dualSlot: Bool, retryReads: Bool) {
        self.retryReads = retryReads
        self.items = items
        self.dualSlot = dualSlot
        self.logger = Logger(subsystem: service, category: "core")
        _ = ensureLoaded()
    }

    private func ensureLoaded() -> Bool {
        if loaded { return true }
        var (status, data) = items.read(Self.primary)
        let missing = status == errSecItemNotFound
        if missing { (status, data) = items.read(Self.backup) }
        switch status {
        case errSecSuccess:
            guard let data, let stored = try? JSONDecoder().decode([String: String].self, from: data) else {
                logger.error("Stored secrets are unreadable. Writes disabled.")
                return false
            }
            secrets = stored
            if missing {
                recovery = data
                _ = restorePrimary()
            }
        case errSecItemNotFound:
            secrets = [:]
        default:
            logger.warning("Keychain read failed (\(status, privacy: .public))")
            return false
        }
        loaded = true
        migrateLegacyItems()
        return true
    }

    private func addVerified(_ account: String, _ data: Data) -> Bool {
        guard items.add(account, data) == errSecSuccess else { return false }
        let (status, copy) = items.read(account)
        return status == errSecSuccess && copy == data
    }

    private func remove(_ account: String) -> Bool {
        let status = items.delete(account)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Never recycle the backup if it is the only valid copy.
    private func restorePrimary() -> Bool {
        guard let recovery else { return true }
        let (status, copy) = items.read(Self.primary)
        guard (status == errSecSuccess && copy == recovery) ||
            (status == errSecItemNotFound && addVerified(Self.primary, recovery)) else { return false }
        self.recovery = nil
        _ = remove(Self.backup)
        return true
    }

    private func persist(_ next: [String: String]) -> Bool {
        guard restorePrimary(), let data = try? JSONEncoder().encode(next) else { return false }
        if !dualSlot {
            let status = items.update(Self.primary, data)
            if status == errSecItemNotFound { return items.add(Self.primary, data) == errSecSuccess }
            return status == errSecSuccess
        }

        // SecItemUpdate on another ad-hoc build's item prompts on each write.
        // First secure and verify the replacement before touching the primary.
        guard remove(Self.backup), addVerified(Self.backup, data),
              remove(Self.primary) else { return false }
        guard addVerified(Self.primary, data) else {
            // The replacement survived in the backup. Try to restore the
            // previous state on a failed add. Preserve the backup if denied.
            recovery = data
            if items.read(Self.primary).0 == errSecItemNotFound,
               let previous = try? JSONEncoder().encode(secrets),
               addVerified(Self.primary, previous) {
                recovery = nil
                _ = remove(Self.backup)
            }
            return false
        }
        _ = remove(Self.backup)
        return true
    }

    private func migrateLegacyItems() {
        var next = secrets
        var moved: [String] = []
        for account in items.accounts() where account != Self.primary && account != Self.backup {
            let (status, data) = items.read(account)
            guard status == errSecSuccess, let data,
                  let value = String(data: data, encoding: .utf8) else { continue }
            if next[account] == nil { next[account] = value }
            moved.append(account)
        }
        guard next == secrets || persist(next) else { return }
        secrets = next
        for account in moved { _ = remove(account) }
    }

    public func secretsAvailable() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ensureLoaded()
    }

    public func secretGet(key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        // An iOS launch before first unlock can temporarily deny all reads.
        if retryReads && !ensureLoaded() { return nil }
        return secrets[key]
    }

    public func secretSet(key: String, value: String) -> Bool {
        secretUpdate(values: [key: value], removing: [])
    }

    @discardableResult
    public func secretDelete(key: String) -> Bool {
        secretUpdate(values: [:], removing: [key])
    }

    public func secretUpdate(values: [String: String], removing: [String]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard ensureLoaded() else { return false }
        var next = secrets
        for key in removing { next[key] = nil }
        next.merge(values) { _, value in value }
        guard next != secrets else { return true }
        guard persist(next) else { return false }
        secrets = next
        return true
    }

    /// Remove both bundle slots and any remaining per-secret legacy items.
    @discardableResult
    public func secretClear() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        for _ in 0...200 {
            let status = items.delete(nil)
            if status == errSecItemNotFound {
                loaded = true
                recovery = nil
                secrets = [:]
                return true
            }
            if status != errSecSuccess { break }
        }
        logger.error("Keychain clear failed")
        return false
    }

    public func log(level: String, message: String) {
        switch level {
        case "error": logger.error("\(message, privacy: .private)")
        case "warn": logger.warning("\(message, privacy: .private)")
        case "debug": logger.debug("\(message, privacy: .private)")
        default: logger.info("\(message, privacy: .private)")
        }
    }
}

public enum EddyPaths {
    /// Keychain service that holds this data directory's secrets. A
    /// directory chosen with `EDDY_DATA_DIR` (development, tests) gets its
    /// own, so trying things out there (pairing with a test server, say)
    /// never writes into the secrets of the real installation.
    public static var keychainService: String {
        let standard = "dev.eddy.Eddy"
        guard let override = ProcessInfo.processInfo.environment["EDDY_DATA_DIR"], !override.isEmpty else {
            return standard
        }
        let path = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL.path
        // FNV-1a: stable across launches, unlike `hashValue`.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return "\(standard).dev.\(String(hash, radix: 16))"
    }

    /// The data directory was chosen with `EDDY_DATA_DIR`. What the app
    /// keeps outside it (website sign-ins, the HTTP cache) is then shared
    /// with the real installation and is left alone.
    public static var isOverridden: Bool {
        ProcessInfo.processInfo.environment["EDDY_DATA_DIR"]?.isEmpty == false
    }

    /// `~/Library/Application Support/Eddy`, created on first use.
    /// Development builds can point elsewhere with `EDDY_DATA_DIR`.
    public static var dataDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["EDDY_DATA_DIR"], !override.isEmpty {
            let dir = URL(fileURLWithPath: override, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Eddy", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
