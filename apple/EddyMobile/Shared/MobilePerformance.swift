import os

/// Instruments > Points of Interest. Never attach library content or identifiers.
enum MobilePerformance {
    static let signposter = OSSignposter(subsystem: "dev.eddy.mobile", category: .pointsOfInterest)

    static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
        try signposter.withIntervalSignpost(name, id: signposter.makeSignpostID(), around: work)
    }
}
