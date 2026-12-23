import EddyKit
import SwiftUI

struct MobileArticles: View {
    @Environment(MobileModel.self) private var model
    let scope: PaneScope
    let starred: Bool
    let readingState: ReadingState?
    let keep: Set<String>
    let selectedID: String?
    let open: (MobileReading) -> Void
    let translationRules: (SourceView) -> Void
    let settings: () -> Void
    let importFile: () -> Void
    @State private var rows: [ItemView] = []
    @State private var limit: UInt32 = 100
    @State private var loaded = false
    @State private var more = false
    @State private var failed = false

    private struct Request: Equatable {
        let revision: Int
        let query: ItemQueryView
    }

    private var request: Request {
        let filter: ItemFilterView
        switch scope {
        case let .folder(name): filter = .category(name: name)
        case let .feed(id): filter = .source(id: id)
        default: filter = starred ? .starred : .all
        }
        return Request(revision: model.articleRevision,
                       query: ItemQueryView(filter: filter, unreadOnly: false, readingState: readingState,
                                            keep: readingState == nil ? [] : keep.sorted(),
                                            limit: limit + 1, offset: 0))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(rows, id: \.id) { item in
                    Button {
                        open(MobileReading(item: item, contents: rows, hasMore: more))
                    } label: {
                        ArticleRow(item: item, selected: item.id == selectedID, showCompletion: readingState == .reading)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(item.starred ? "Remove Star" : "Star", systemImage: item.starred ? "star.slash" : "star") {
                            edit { try await model.engine?.setStarred(itemId: item.id, starred: !item.starred) }
                        }
                        if item.readingState != .read {
                            Button("Mark as Read", systemImage: "checkmark.circle") {
                                edit { try model.engine?.markRead(itemIds: [item.id]) }
                            }
                        }
                        if item.readingState != .unread {
                            Button("Mark as Unread", systemImage: "circle.inset.filled") {
                                edit { try model.engine?.markUnread(itemIds: [item.id]) }
                            }
                        }
                        if item.kind == .feed, let sourceID = item.sourceId, let feed = model.sourcesByID[sourceID] {
                            Divider()
                            MobileSubscriptionMenu(feed: feed, translationRules: translationRules)
                        }
                    }
                    Hairline().padding(.leading, 36)
                }
                if more {
                    Button("Load More") { limit += 100 }.paneAction().padding()
                } else if !rows.isEmpty && !failed {
                    Text("End of list")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.text2)
                        .padding(.vertical, 16)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .overlay {
            if rows.isEmpty, !more {
                if !loaded || (model.status == nil && !model.libraryFailed) {
                    ProgressView()
                } else if failed || model.status == nil {
                    Button("Try Again") { model.changed() }.paneAction()
                } else if !starred, readingState == nil, scope == .all, model.feeds.isEmpty, model.volumes.isEmpty {
                    ContentUnavailableView {
                        Label("Start Reading", systemImage: "books.vertical")
                    } description: {
                        Text("Bring in your library or use + to save a web page.")
                    } actions: {
                        VStack(spacing: 12) {
                            Button("Import EPUB or PDF", action: importFile).paneAction(prominent: true)
                            Button("Connect an Account", action: settings).paneAction()
                        }
                    }
                } else {
                    ContentUnavailableView(readingState == .unread ? "All Caught Up" : "No Articles", systemImage: "tray")
                }
            }
        }
        .task(id: request) {
            guard let engine = model.engine else { return }
            let query = request.query
            do {
                let values = try await Task.detached(priority: .userInitiated) {
                    try MobilePerformance.measure("Fetch articles") { try engine.items(query: query) }
                }.value
                guard !Task.isCancelled else { return }
                more = values.count > limit
                rows = values.prefix(Int(limit)).filter { !starred || $0.starred }
                failed = false
                MobilePerformance.signposter.emitEvent("Articles loaded")
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            loaded = true
        }
    }

    private func edit(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action(); model.changed() }
            catch { model.message = "Couldn’t change this article." }
        }
    }
}

/// Both actions apply to the subscription, even when opened on a single
/// article in a mixed list.
struct MobileSubscriptionMenu: View {
    @Environment(MobileModel.self) private var model
    let feed: SourceView
    let translationRules: (SourceView) -> Void

    var body: some View {
        Menu("Full Text", systemImage: "doc.text.magnifyingglass") {
            // A section header is hidden inside a nested iOS context menu.
            // Name the subscription even when this was opened on a story.
            Text("\(feed.title) · \(Text(title(feed.fullText)))")
            Picker("Full Text", selection: Binding<FullTextModeView?>(
                get: { feed.sourceRule },
                set: { mode in Task { await model.setFullText(source: feed, mode) } }
            )) {
                ForEach([FullTextModeView.auto, .always, .never], id: \.self) { mode in
                    Text(title(mode)).tag(Optional(mode))
                }
                Text("Use Rules").tag(nil as FullTextModeView?)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Button("Translate", systemImage: "translate") { translationRules(feed) }
            .accessibilityIdentifier("Subscription.translate")
    }

    private func title(_ mode: FullTextModeView) -> LocalizedStringKey {
        switch mode {
        case .auto: "Automatic"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

private struct ArticleRow: View {
    let item: ItemView
    let selected: Bool
    let showCompletion: Bool
    private var started: Bool { item.readingState == .reading }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                if started {
                    Circle().stroke(Theme.track, lineWidth: 2)
                    Circle().trim(from: 0, to: item.progress)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else if item.readingState == .unread {
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                } else if showCompletion {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                }
            }
            .frame(width: 11, height: 11).frame(width: 14, height: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if item.kind == .feed, let sourceID = item.sourceId {
                        MobileFeedIcon(sourceID: sourceID, size: 15)
                    }
                    Text(item.mobileSource).lineLimit(1)
                    Spacer()
                    if item.starred { Image(systemName: "star.fill").foregroundStyle(Theme.star) }
                    if item.publishedAt > 0 {
                        Text(Date(timeIntervalSince1970: Double(item.publishedAt) / 1000), style: .date)
                    }
                }
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.text2)
                ArticlePreview(title: item.title, excerpt: item.excerpt, read: item.readingState == .read)
                if started {
                    Text("\(max(1, Int(item.progress * 100)))% read").font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .background(selected ? Theme.track : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
        .contentShape(Rectangle())
    }
}

struct ArticlePreview: View {
    let title: String
    let excerpt: String?
    let read: Bool
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 18

    var body: some View {
        let headline = Text(title)
            .font(.system(size: titleSize, weight: read ? .medium : .semibold))
            .foregroundStyle(read ? Theme.text2 : Theme.text1)
        if let excerpt, !excerpt.isEmpty {
            ArticlePreviewLayout {
                headline.lineLimit(2)
                Text(excerpt)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1...2)
            }
        } else {
            headline.lineLimit(3)
        }
    }
}

/// Let the title and excerpt share three lines. Use the actual baselines so
/// wrapping follows the column width, script and Dynamic Type in one layout pass.
private struct ArticlePreviewLayout: Layout {
    private let spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let column = ProposedViewSize(width: proposal.width, height: nil)
        let title = subviews[0].dimensions(in: column)
        let excerpt = subviews[1].dimensions(in: column)
        let wraps = title[.lastTextBaseline] > title[.firstTextBaseline]
        let extraLine = wraps ? excerpt[.lastTextBaseline] - excerpt[.firstTextBaseline] : 0
        return CGSize(width: max(title.width, excerpt.width),
                      height: title.height + spacing + excerpt.height - extraLine)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = ProposedViewSize(width: bounds.width, height: nil)
        let offset = subviews[0].sizeThatFits(column).height + spacing
        subviews[0].place(at: bounds.origin, proposal: column)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + offset),
                          proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - offset)))
    }
}
