import EddyKit
import SwiftUI

/// The pane can be rebuilt in another layout tier while a result is open.
@Observable
final class MobileSearchState {
    var query = ""
    var tag: String?
    var limit: UInt32 = 80
    var found: [SearchResultView] = []
}

struct MobileSearch: View {
    @Environment(MobileModel.self) private var model
    let selectedID: String?
    let open: (MobileReading) -> Void
    @Bindable var state: MobileSearchState
    @State private var tags: [TagView] = []
    @State private var failure = false
    @State private var loading = false
    @FocusState private var typing: Bool

    private struct Request: Equatable {
        let text: String
        let tag: String?
        let limit: UInt32
        let revision: Int
    }

    var body: some View {
        let request = Request(text: state.query.trimmingCharacters(in: .whitespacesAndNewlines), tag: state.tag,
                              limit: state.limit, revision: model.articleRevision)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search all articles and books", text: $state.query)
                        .focused($typing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onChange(of: state.query) { _, value in
                            if !value.isEmpty { state.tag = nil }
                            state.limit = 80
                        }
                    if !state.query.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { state.query = "" }.labelStyle(.iconOnly)
                    }
                }
                .padding(12)
                .background(Theme.track, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
                if state.tag != nil || request.text.isEmpty {
                    if let chosen = tags.first(where: { $0.id == state.tag }) {
                        Button("#" + chosen.name, systemImage: "xmark.circle") { state.tag = nil; state.limit = 80 }
                            .padding(10)
                    } else if !tags.isEmpty {
                        Text("Tags").font(.headline).padding(8)
                        ForEach(tags, id: \.id) { t in
                            Button {
                                typing = false
                                state.tag = t.id
                                state.limit = 80
                            } label: {
                                HStack {
                                    Label(t.name, systemImage: "tag")
                                    Spacer()
                                    Text(String(t.count)).foregroundStyle(Theme.text2)
                                }.padding(10).contentShape(Rectangle())
                            }
                        }
                    }
                }
                if loading { ProgressView().padding() }
                if failure { Text("Could not search your library.").padding() }
                if !loading && !failure && state.found.isEmpty && (state.tag != nil || !request.text.isEmpty) {
                    Text("No matches").foregroundStyle(Theme.text2).padding()
                }
                ForEach(state.found, id: \.item.id) { hit in
                    Button {
                        typing = false
                        open(MobileReading(item: hit.item, contents: state.found.map(\.item)))
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(hit.item.mobileSource).font(.caption).foregroundStyle(Theme.text2)
                            Text(hit.item.title).font(.headline).lineLimit(2)
                            if !hit.snippet.isEmpty {
                                Text(snippet(hit)).font(.subheadline).lineLimit(4)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(selectedID == hit.item.id ? Theme.track : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
                        .contentShape(Rectangle())
                    }
                }
                if state.found.count == Int(state.limit) {
                    Button("Load More") { state.limit += 80 }.paneAction()
                }
            }
            .padding(.horizontal, 12)
            .buttonStyle(.plain)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: request) { await search(request) }
    }

    private func snippet(_ hit: SearchResultView) -> AttributedString {
        var value = AttributedString(hit.snippet)
        for h in hit.highlights where h.end > h.start {
            let range = NSRange(location: Int(h.start), length: Int(h.end - h.start))
            if let r = Range(range, in: hit.snippet), let indices = Range(r, in: value) {
                value[indices].backgroundColor = Theme.highlightFill
            }
        }
        return value
    }

    private func search(_ request: Request) async {
        guard let engine = model.engine else { return }
        failure = false
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if request.text.isEmpty {
                tags = try engine.tags()
                guard let id = request.tag else { state.found = []; return }
                let results = try await Task.detached(priority: .userInitiated) {
                    try engine.items(query: ItemQueryView(filter: .tag(id: id), unreadOnly: false,
                        keep: [], limit: request.limit, offset: 0))
                }.value
                if !Task.isCancelled {
                    state.found = results.map { SearchResultView(item: $0, snippet: $0.excerpt ?? "", highlights: []) }
                }
            } else {
                try await Task.sleep(for: .milliseconds(220))
                let hits = try await engine.searchAll(query: request.text, limit: request.limit)
                if !Task.isCancelled { state.found = hits }
            }
        } catch {
            if !Task.isCancelled { failure = true; state.found = [] }
        }
    }
}
