import EddyKit
import Foundation

/// A successful job may disappear while the server is offline. Keep the
/// acknowledgement even then, and distinguish notifying from viewing.
struct VideoJobHistory: Codable, Equatable {
    private static func key(_ keychainService: String) -> String { "video.completedJobs." + keychainService }

    private struct Completion: Codable, Equatable {
        let id: String
        let timestamp: Int64
        var seen: Bool
    }

    private var completed: [Completion] = []
    private var acknowledgedThrough: Int64 = 0

    static func load(service keychainService: String = EddyPaths.keychainService) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(keychainService)),
              let history = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return history
    }

    func save(service keychainService: String = EddyPaths.keychainService) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key(keychainService))
        }
    }

    static func clear(service keychainService: String) {
        UserDefaults.standard.removeObject(forKey: key(keychainService))
    }

    func hasUnseen(in jobs: [VideoJobView]) -> Bool {
        let unseen = Set(completed.lazy.filter { !$0.seen }.map(\.id))
        return jobs.contains { $0.status == "succeeded" && unseen.contains($0.id) }
    }

    mutating func markSeen(_ jobs: [VideoJobView]) {
        let ids = Set(jobs.lazy.filter { $0.status == "succeeded" }.map(\.id))
        for index in completed.indices where ids.contains(completed[index].id) {
            completed[index].seen = true
        }
    }

    mutating func forget(_ id: String) {
        completed.removeAll { $0.id == id }
    }

    /// The first request establishes a time floor even if it only returned
    /// local jobs. Reconnecting can then report new conversions, never a
    /// backlog of pre-launch jobs. Compare the whole batch to the same floor.
    mutating func acknowledge(_ jobs: [VideoJobView], active: Set<String>, baseline: Int64?) -> [VideoJobView] {
        if let baseline { acknowledgedThrough = max(acknowledgedThrough, baseline) }
        var known = Set(completed.map(\.id))
        var fresh: [VideoJobView] = []
        for job in jobs where job.status == "succeeded" && known.insert(job.id).inserted {
            let timestamp = max(job.createdAt, job.updatedAt)
            let notify = baseline == nil && (active.contains(job.id) || timestamp > acknowledgedThrough)
            if notify { fresh.append(job) }
            completed.append(Completion(id: job.id, timestamp: timestamp, seen: !notify))
        }
        completed.sort { $0.timestamp > $1.timestamp }
        if let newest = completed.first { acknowledgedThrough = max(acknowledgedThrough, newest.timestamp) }
        if completed.count > 512 { completed.removeLast(completed.count - 512) }
        return fresh
    }
}
