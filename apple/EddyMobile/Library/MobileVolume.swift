import EddyKit
import Foundation

/// A subscription occupies one shelf position, just like a book or a saved page.
/// Keep the original IDs so a change of presentation can keep the selection.
struct MobileVolume: Identifiable {
    let id: String
    let source: SourceView?
    let entry: CollectionEntryView?
    private let stats: SourceStatsView?
    let inProgress: Bool

    static func all(
        sources: [SourceView], entries: [CollectionEntryView], stats: [String: SourceStatsView],
        readingSources: Set<String>? = nil
    ) -> [MobileVolume] {
        let subscriptions = sources.filter { !$0.saved }.map { source in
            let counts = stats[source.id]
            // Marking a feed article read and finishing its text are independent.
            // Use the source IDs from Continue Reading whenever available.
            let reading = readingSources?.contains(source.id)
                ?? (counts?.lastReadAt != nil && source.unread > 0)
            return MobileVolume(id: source.id, source: source, entry: nil, stats: counts, inProgress: reading)
        }
        return subscriptions + entries.map { entry in
            MobileVolume(id: entry.id, source: nil, entry: entry, stats: nil,
                         inProgress: entry.progress > 0.01 && entry.progress < 0.995)
        }
    }

    var title: String { source?.title ?? entry?.title ?? "" }
    var lastRead: Int64 { stats?.lastReadAt ?? entry?.lastReadAt ?? 0 }
    var updated: Int64 { stats?.latestPublishedAt ?? entry?.updatedAt ?? 0 }
    var added: Int64 { entry?.addedAt ?? 0 }

    var byline: String {
        if let name = source?.category ?? entry?.author, !name.isEmpty { return name }
        return (source?.siteUrl ?? entry?.url).flatMap { URL(string: $0)?.host } ?? ""
    }

    var unread: Int {
        if let source { return Int(source.unread) }
        guard let entry else { return 0 }
        return max(0, Int(entry.chapters) - Int(entry.finished))
    }

    var progress: Double {
        if let entry { return entry.progress }
        guard let stats, stats.total > 0 else { return 0 }
        return max(0, 1 - Double(unread) / Double(stats.total))
    }

    var kindName: String {
        switch entry?.kind {
        case .book: "Book"
        case .pdf: "PDF"
        case .webPage: "Web Page"
        case .webSeries: "Web Series"
        case .media: "Media"
        case nil: "Subscription"
        }
    }

    var symbol: String {
        switch entry?.kind {
        case .book: "book.closed"
        case .pdf: "doc.richtext"
        case .webPage: "globe"
        case .webSeries: "list.bullet.rectangle"
        case .media: "play.rectangle"
        case nil: "dot.radiowaves.up.forward"
        }
    }

    var extent: String {
        if let stats { return stats.total == 1 ? "1 article" : "\(stats.total) articles" }
        if let entry, entry.seriesId != nil {
            return entry.chapters == 1 ? "1 chapter" : "\(entry.chapters) chapters"
        }
        return kindName
    }

    var status: String {
        if source != nil { return unread > 0 ? "\(unread) unread" : "All read" }
        if progress >= 0.995 { return "Finished" }
        return progress > 0.01 ? "\(Int(progress * 100))% read" : "New"
    }
}
