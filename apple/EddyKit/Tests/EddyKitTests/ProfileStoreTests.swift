import EddyKit
import XCTest

final class ProfileStoreTests: XCTestCase {
    private let files = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let base = "test.eddy.\(UUID().uuidString)"
    private var manifestURL: URL { root.appendingPathComponent("profiles.json") }
    private var cleared: [String] = []

    override func setUpWithError() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: root)
    }

    private func makeStore() -> EddyProfileStore {
        EddyProfileStore(rootDirectory: root, baseKeychainService: base) { service in
            self.cleared.append(service)
            return true
        }
    }

    private func readManifest() throws -> EddyProfileManifest {
        try JSONDecoder().decode(EddyProfileManifest.self, from: Data(contentsOf: manifestURL))
    }

    private func checkDefault(_ store: EddyProfileStore, line: UInt = #line) {
        let profile = store.activeProfile
        XCTAssertEqual(store.profiles, [profile], line: line)
        XCTAssertEqual(profile.id, "default", line: line)
        XCTAssertTrue(profile.isDefault, line: line)
        XCTAssertEqual(profile.name, "Default", line: line)
        XCTAssertFalse(profile.hasCustomName, line: line)
        XCTAssertNil(profile.serverHost, line: line)
        XCTAssertEqual(store.dataDirectory(for: profile), root, line: line)
        XCTAssertEqual(store.keychainService(for: profile), base, line: line)
    }

    func testFirstLaunchReusesLegacyFilesAndService() throws {
        let database = root.appendingPathComponent("eddy.sqlite3")
        try Data("legacy".utf8).write(to: database)
        let store = makeStore()
        XCTAssertFalse(store.isSingleDirectoryOverride)
        checkDefault(store)
        XCTAssertEqual(try Data(contentsOf: database), Data("legacy".utf8))
        XCTAssertEqual(try readManifest(), EddyProfileManifest(activeProfileID: "default", profiles: store.profiles))
        XCTAssertEqual(try readManifest().version, 1)
        XCTAssertEqual(makeStore().activeProfile, store.activeProfile)
        XCTAssertEqual(KeychainPlatform.keychainService(forProfileID: "default"), "dev.eddy.Eddy")
        XCTAssertEqual(KeychainPlatform.keychainService(forProfileID: "id"), "dev.eddy.Eddy.profile.id")
        XCTAssertTrue(cleared.isEmpty)
    }

    func testDisplayNameFallbacks() {
        var profile = EddyProfile(id: "default", name: "  My Books\n", serverHost: " example.org ")
        XCTAssertEqual(profile.displayName, "My Books")
        profile.name = "\t "
        XCTAssertEqual(profile.displayName, "example.org")
        profile.serverHost = "  "
        XCTAssertEqual(profile.displayName, "Local Library")
    }

    func testCorruptEmptyAndUnsafeManifestsRecoverWithoutErasingData() throws {
        let database = root.appendingPathComponent("eddy.sqlite3")
        try Data("legacy".utf8).write(to: database)
        let legacy = EddyProfile(id: "default", name: "Old")
        let unsafe = EddyProfile(id: "../blobs", name: "Unsafe")
        for profiles in [[], [legacy, legacy], [unsafe]] {
            let bad = EddyProfileManifest(activeProfileID: "missing", profiles: profiles)
            try JSONEncoder().encode(bad).write(to: manifestURL)
            checkDefault(makeStore())
            XCTAssertEqual(try readManifest().activeProfileID, "default")
        }
        try Data("{broken".utf8).write(to: manifestURL)
        let store = makeStore()
        checkDefault(store)
        XCTAssertEqual(try readManifest().profiles, store.profiles)
        XCTAssertEqual(try Data(contentsOf: database), Data("legacy".utf8))
        XCTAssertTrue(cleared.isEmpty)
    }

    func testMissingActiveIDRepairsToFirstRemainingLibrary() throws {
        let store = makeStore()
        let first = try store.addProfile()
        try store.addProfile()
        try store.removeProfile(id: "default")
        var manifest = try readManifest()
        manifest.activeProfileID = "missing"
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.activeProfile, first)
        XCTAssertEqual(reloaded.profiles, manifest.profiles)
        XCTAssertEqual(try readManifest().activeProfileID, first.id)
    }

    func testAddRenameSelectAndReload() throws {
        let store = makeStore()
        let original = store.activeProfile
        let work = try store.addProfile(name: "  Work  ", serverHost: "work.test:8788")
        XCTAssertEqual(work.name, "Work")
        XCTAssertEqual(work.serverHost, "work.test:8788")
        XCTAssertTrue(work.hasCustomName)
        XCTAssertEqual(work.id, UUID(uuidString: work.id)?.uuidString.lowercased())
        XCTAssertEqual(store.activeProfile, original)
        let directory = root.appendingPathComponent("profiles/\(work.id)", isDirectory: true)
        XCTAssertTrue(files.fileExists(atPath: directory.path))
        XCTAssertEqual(store.dataDirectory(for: work), directory)
        XCTAssertEqual(store.keychainService(for: work), "\(base).profile.\(work.id)")

        let books = try store.addProfile(name: "  ", activate: true)
        XCTAssertEqual(books.name, "New Library")
        XCTAssertFalse(books.hasCustomName)
        XCTAssertEqual(makeStore().activeProfile, books)
        let renamed = try store.renameProfile(id: books.id, name: "\nBooks\t")
        XCTAssertTrue(renamed.hasCustomName)
        XCTAssertEqual(renamed.name, "Books")
        XCTAssertEqual(try store.selectProfile(id: work.id), work)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.profiles, [original, work, renamed])
        XCTAssertEqual(reloaded.profile(id: books.id), renamed)
        XCTAssertEqual(reloaded.activeProfile, work)
    }

    func testInvalidEditsLeaveSelectionAndStorageUnchanged() throws {
        let store = makeStore()
        let original = try readManifest()
        XCTAssertThrowsError(try store.renameProfile(id: "default", name: " \n\t")) {
            XCTAssertEqual($0 as? EddyProfileError, .invalidName)
        }
        XCTAssertThrowsError(try store.selectProfile(id: "missing")) {
            XCTAssertEqual($0 as? EddyProfileError, .profileNotFound("missing"))
        }
        XCTAssertThrowsError(try store.removeProfile(id: "missing")) {
            XCTAssertEqual($0 as? EddyProfileError, .profileNotFound("missing"))
        }
        XCTAssertNil(store.syncServerMetadata(id: "missing", serverURL: "example.org"))
        XCTAssertNil(store.profile(id: "missing"))
        XCTAssertEqual(try readManifest(), original)
        XCTAssertTrue(cleared.isEmpty)
    }

    func testServerMetadataAutoNamesResetsAndSkipsUnchangedWrites() throws {
        let store = makeStore()
        let profile = try store.addProfile(serverHost: "one.test")
        XCTAssertEqual(profile.name, "one.test")
        XCTAssertFalse(profile.hasCustomName)
        let paired = try XCTUnwrap(store.syncServerMetadata(id: profile.id, serverURL: "http://TWO.test:8788/path"))
        XCTAssertEqual(paired.name, "two.test:8788")
        XCTAssertEqual(paired.serverHost, paired.name)
        XCTAssertEqual(makeStore().profile(id: profile.id), paired)
        let timestamp = Date(timeIntervalSince1970: 1000)
        try files.setAttributes([.modificationDate: timestamp], ofItemAtPath: manifestURL.path)
        XCTAssertEqual(store.syncServerMetadata(id: profile.id, serverURL: "http://two.test:8788"), paired)
        XCTAssertEqual(try files.attributesOfItem(atPath: manifestURL.path)[.modificationDate] as? Date, timestamp)
        let local = try XCTUnwrap(store.syncServerMetadata(id: profile.id, serverURL: nil))
        XCTAssertNil(local.serverHost)
        XCTAssertEqual(local.name, "Local Library")
        XCTAssertEqual(store.syncServerMetadata(id: "default", serverURL: "example.org")?.name, "example.org")
        XCTAssertEqual(store.syncServerMetadata(id: "default", serverURL: nil)?.name, "Default")
        XCTAssertEqual(makeStore().profiles, store.profiles)
    }

    func testCustomNamesSurvivePairingAndDisconnection() throws {
        let store = makeStore()
        let custom = try store.addProfile(name: "Mine")
        let renamed = try store.renameProfile(id: "default", name: "server.test")
        for profile in [custom, renamed] {
            let paired = try XCTUnwrap(store.syncServerMetadata(id: profile.id, serverURL: "https://server.test"))
            XCTAssertEqual(paired.name, profile.name)
            XCTAssertTrue(paired.hasCustomName)
            XCTAssertEqual(paired.serverHost, "server.test")
            XCTAssertEqual(store.syncServerMetadata(id: profile.id, serverURL: nil), profile)
        }
        XCTAssertEqual(makeStore().profiles, store.profiles)
    }

    func testRemoveIsolatedLibraryPreservesSiblingsAndActiveSelection() throws {
        let store = makeStore()
        let deleted = try store.addProfile()
        let kept = try store.addProfile(activate: true)
        let directory = store.dataDirectory(for: deleted)
        let sibling = store.dataDirectory(for: kept)
        try Data().write(to: directory.appendingPathComponent("eddy.sqlite3"))
        XCTAssertEqual(try store.removeProfile(id: deleted.id), kept)
        XCTAssertFalse(files.fileExists(atPath: directory.path))
        XCTAssertTrue(files.fileExists(atPath: sibling.path))
        XCTAssertEqual(cleared, ["\(base).profile.\(deleted.id)"])
        XCTAssertNil(makeStore().profile(id: deleted.id))
        XCTAssertEqual(try store.removeProfile(id: kept.id).id, "default")
        checkDefault(makeStore())
    }

    func testRemoveDefaultCleansOnlyEngineFilesAndSelectsFirstSibling() throws {
        let store = makeStore()
        let first = try store.addProfile()
        let second = try store.addProfile(activate: true)
        let siblingFile = store.dataDirectory(for: first).appendingPathComponent("eddy.sqlite3")
        let unrelated = root.appendingPathComponent("keep.txt")
        try Data().write(to: siblingFile)
        try Data().write(to: unrelated)
        let directories = ["blobs", "index", "rulepacks", "spool", "video-jobs"]
        let filenames = ["eddy.sqlite3", "eddy.sqlite3-wal", "eddy.sqlite3-shm", "eddy.sqlite3-journal",
                         "control.sock", "control.path", "erase-on-open"]
        for name in directories {
            let url = root.appendingPathComponent(name)
            try files.createDirectory(at: url, withIntermediateDirectories: true)
            try Data().write(to: url.appendingPathComponent("contents"))
        }
        for name in filenames { try Data().write(to: root.appendingPathComponent(name)) }
        XCTAssertEqual(try store.removeProfile(id: "default"), first)
        for name in directories + filenames {
            XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(files.fileExists(atPath: siblingFile.path))
        XCTAssertTrue(files.fileExists(atPath: unrelated.path))
        XCTAssertEqual(cleared, [base])
        XCTAssertEqual(try readManifest().profiles, [first, second])
        XCTAssertEqual(makeStore().activeProfile, first)
    }

    func testRemovingOnlyDefaultResetsMetadataAndErasesFiles() throws {
        let store = makeStore()
        try store.renameProfile(id: "default", name: "Old")
        store.syncServerMetadata(id: "default", serverURL: "old.example.org")
        let database = root.appendingPathComponent("eddy.sqlite3")
        try Data().write(to: database)
        XCTAssertEqual(try store.removeProfile(id: "default"), store.activeProfile)
        XCTAssertFalse(files.fileExists(atPath: database.path))
        XCTAssertEqual(cleared, [base])
        checkDefault(store)
        checkDefault(makeStore())
    }

    func testRemovingLastNonDefaultRecreatesDefault() throws {
        let store = makeStore()
        let last = try store.addProfile(name: "Last")
        try store.removeProfile(id: "default")
        let directory = store.dataDirectory(for: last)
        try files.removeItem(at: directory)
        XCTAssertEqual(try store.removeProfile(id: last.id).id, "default")
        XCTAssertEqual(cleared, [base, "\(base).profile.\(last.id)"])
        checkDefault(store)
        checkDefault(makeStore())
    }

    func testKeychainFailureRetainsFilesAndManifest() throws {
        let store = EddyProfileStore(rootDirectory: root, baseKeychainService: base, clearKeychain: { _ in false })
        let profile = try store.addProfile(activate: true)
        let directory = store.dataDirectory(for: profile)
        XCTAssertThrowsError(try store.removeProfile(id: profile.id)) {
            guard case EddyProfileError.storageFailure = $0 else { return XCTFail("Unexpected error \($0)") }
        }
        XCTAssertTrue(files.fileExists(atPath: directory.path))
        XCTAssertEqual(store.activeProfile, profile)
        XCTAssertEqual(makeStore().activeProfile, profile)
    }

    func testConcurrentAddsPreserveEveryLibrary() throws {
        let store = makeStore()
        DispatchQueue.concurrentPerform(iterations: 16) { index in
            do {
                let profile = try store.addProfile(name: "Library \(index)", activate: true)
                XCTAssertEqual(store.profile(id: profile.id), profile)
            } catch {
                XCTFail("Concurrent add failed \(error)")
            }
        }
        XCTAssertEqual(Set(store.profiles.map(\.id)).count, 17)
        XCTAssertEqual(Set(store.profiles.map(\.name)).count, 17)
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.profiles, store.profiles)
        XCTAssertEqual(reloaded.activeProfile, store.activeProfile)
    }

    func testWriteFailureDoesNotPublishChangesOrLeaveEmptyLibrary() throws {
        let store = makeStore()
        let original = store.activeProfile
        // Only the profiles subdirectory is writable, so creating a new library
        // succeeds but replacing the manifest in the root fails.
        let libraries = root.appendingPathComponent("profiles")
        try files.createDirectory(at: libraries, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        XCTAssertThrowsError(try store.addProfile(activate: true)) {
            guard case EddyProfileError.storageFailure = $0 else { return XCTFail("Unexpected error \($0)") }
        }
        XCTAssertEqual(store.profiles, [original])
        XCTAssertEqual(store.activeProfile, original)
        XCTAssertEqual(try readManifest().profiles, [original])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: libraries.path), [])
    }

    func testRemovalDoesNotFollowSymbolicLinks() throws {
        let store = makeStore()
        let profile = try store.addProfile()
        let parent = root.appendingPathComponent("profiles")
        let moved = root.appendingPathComponent("moved")
        try files.moveItem(at: parent, to: moved)
        try files.createSymbolicLink(at: parent, withDestinationURL: moved)
        XCTAssertThrowsError(try store.removeProfile(id: profile.id))
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertTrue(files.fileExists(atPath: moved.appendingPathComponent(profile.id).path))

        let blobs = root.appendingPathComponent("blobs")
        try files.createSymbolicLink(at: blobs, withDestinationURL: moved)
        try store.removeProfile(id: "default")
        XCTAssertFalse(files.fileExists(atPath: blobs.path))
        XCTAssertTrue(files.fileExists(atPath: moved.appendingPathComponent(profile.id).path))
    }

    func testSingleDirectoryOverrideIgnoresExistingManifestAndRejectsAddAndRemove() throws {
        try makeStore().addProfile(activate: true)
        let original = try Data(contentsOf: manifestURL)
        let store = EddyProfileStore(singleDirectoryOverride: (root, base)) { _ in
            XCTFail("Override must never clear the Keychain")
            return false
        }
        XCTAssertTrue(store.isSingleDirectoryOverride)
        checkDefault(store)
        XCTAssertThrowsError(try store.addProfile()) {
            XCTAssertEqual($0 as? EddyProfileError, .unsupportedInSingleDirectoryMode)
        }
        XCTAssertThrowsError(try store.removeProfile(id: "default")) {
            XCTAssertEqual($0 as? EddyProfileError, .unsupportedInSingleDirectoryMode)
        }
        try store.renameProfile(id: "default", name: "In memory")
        store.syncServerMetadata(id: "default", serverURL: "localhost:8788")
        try store.selectProfile(id: "default")
        XCTAssertEqual(try Data(contentsOf: manifestURL), original)
    }

    func testHostLabels() {
        let examples = [
            "https://eddy.example.com/": "eddy.example.com",
            "http://192.168.1.10:8788": "192.168.1.10:8788",
            "https://eddy.example.com:443/path": "eddy.example.com",
            "http://example.com:80": "example.com",
            "http://Example.com:443": "example.com:443",
            " https://USER@Eddy.Example.org/path?q=x#frag\n": "eddy.example.org",
            "Eddy.Example.com:8788/path": "eddy.example.com:8788",
            "localhost:8788": "localhost:8788",
            "http://[::1]:8788": "[::1]:8788",
        ]
        for (url, host) in examples { XCTAssertEqual(EddyProfileStore.hostLabel(from: url), host, url) }
        for invalid: String? in [nil, "", "   ", "https://", "not a url", "://oops", "file:///tmp",
                                "https://a.test:fake", "https://localhost:99999", "https://bad%20host"] {
            XCTAssertNil(EddyProfileStore.hostLabel(from: invalid))
        }
    }
}
