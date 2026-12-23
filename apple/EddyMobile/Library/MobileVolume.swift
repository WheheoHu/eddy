import EddyKit
import Foundation

/// A subscription occupies one shelf position, just like a book or a saved page.
/// Keep the original IDs so a change of presentation can keep the selection.
struct MobileVolume: Identifiable {
    let id: String
    let source: SourceView?
    let entry: CollectionEntryView?
    private let stats: SourceStatsView?
    let readingState: ReadingState
    var inProgress: Bool { readingState == .reading }

    static func all(
        sources: [SourceView], entries: [CollectionEntryView], stats: [String: SourceStatsView],
        readingSources: Set<String> = []
    ) -> [MobileVolume] {
        let subscriptions = sources.filter { !$0.saved }.map { source in
            let counts = stats[source.id]
            // Source and collection summaries do not carry an ItemView.
            // Continue Reading supplies exact source membership. Collection
            // progress aggregates all chapters, including finished ones.
            let state: ReadingState = readingSources.contains(source.id) ? .reading : (source.unread > 0 ? .unread : .read)
            return MobileVolume(id: source.id, source: source, entry: nil, stats: counts, readingState: state)
        }
        return subscriptions + entries.map { entry in
            let state: ReadingState = entry.progress >= 1 ? .read : (entry.progress > 0 ? .reading : .unread)
            return MobileVolume(id: entry.id, source: nil, entry: entry, stats: nil, readingState: state)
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
        if readingState == .read { return "Finished" }
        return inProgress ? "\(max(1, Int(progress * 100)))% read" : "New"
    }
}
