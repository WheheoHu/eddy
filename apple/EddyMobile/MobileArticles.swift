import EddyKit
import SwiftUI

struct MobileArticles: View {
    @Environment(MobileModel.self) private var model
    let scope: PaneScope
    let starred: Bool
    let unread: Bool
    let keep: Set<String>
    let selectedID: String?
    let open: (MobileReading) -> Void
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
        return Request(revision: model.revision,
                       query: ItemQueryView(filter: filter, unreadOnly: unread, keep: unread ? keep.sorted() : [],
                                            limit: limit + 1, offset: 0))
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(rows, id: \.id) { item in
                    Button {
                        open(MobileReading(item: item, contents: rows, hasMore: more))
                    } label: {
                        ArticleRow(item: item, selected: item.id == selectedID)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(item.starred ? "Remove Star" : "Star", systemImage: item.starred ? "star.slash" : "star") {
                            edit { try await model.engine.setStarred(itemId: item.id, starred: !item.starred) }
                        }
                        Button(item.read ? "Mark Unread" : "Mark Read", systemImage: "circle.inset.filled") {
                            edit { try await model.engine.setRead(itemId: item.id, read: !item.read) }
                        }
                        if item.kind == .feed, let sourceID = item.sourceId, let feed = model.sourcesByID[sourceID] {
                            Divider()
                            MobileFullTextMenu(feed: feed)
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
                if !loaded {
                    ProgressView()
                } else if failed {
                    Button("Try Again") { model.changed() }.paneAction()
                } else if !starred, !unread, scope == .all, model.feeds.isEmpty, model.volumes.isEmpty {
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
                    ContentUnavailableView(unread ? "All Caught Up" : "No Articles", systemImage: "tray")
                }
            }
        }
        .task(id: request) {
            let query = request.query
            do {
                let values = try await Task.detached(priority: .userInitiated) { [engine = model.engine] in
                    try engine.items(query: query)
                }.value
                guard !Task.isCancelled else { return }
                more = values.count > limit
                rows = values.prefix(Int(limit)).filter { !starred || $0.starred }
                failed = false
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

/// The override belongs to the whole subscription, including when the menu
/// was opened on an individual article in a mixed list.
struct MobileFullTextMenu: View {
    @Environment(MobileModel.self) private var model
    let feed: SourceView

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
    private var started: Bool { item.progress > 0.02 && !item.finished }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                if started {
                    Circle().stroke(Theme.track, lineWidth: 2)
                    Circle().trim(from: 0, to: item.progress)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else if !item.read {
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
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
                Text(item.title)
                    .font(.callout.weight(item.read ? .semibold : .bold))
                    .foregroundStyle(item.read ? Theme.text2 : Theme.text1)
                    .lineLimit(2)
                if let excerpt = item.excerpt, !excerpt.isEmpty {
                    Text(excerpt).font(.footnote.weight(.medium)).foregroundStyle(Theme.text2).lineLimit(2)
                }
                if started {
                    Text("\(Int(item.progress * 100))% read").font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .padding(12)
        .background(selected ? Theme.track : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
        .contentShape(Rectangle())
    }
}
