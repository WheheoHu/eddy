import EddyKit
import SwiftUI

struct ReaderTags: View {
    let engine: EddyEngine
    let itemID: String
    let changed: () -> Void
    @State private var tags: [TagView] = []
    @State private var assigned = Set<String>()
    @State private var name = ""
    @State private var rename: TagView?
    @State private var removing: TagView?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField(rename == nil ? "New tag" : "Rename tag", text: $name)
                    .textFieldStyle(.plain)
                    .onSubmit { submit() }
                if rename != nil {
                    Button("Cancel") { rename = nil; name = "" }
                }
                Button(rename == nil ? "Add" : "Rename", action: submit)
                    .foregroundStyle(Theme.accent)
                    .disabled(trimmed.isEmpty)
            }
            if let failure { Text(failure).foregroundStyle(Theme.text2) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(tags, id: \.id) { tag in
                        let selected = assigned.contains(tag.id)
                        HStack {
                            Button {
                                edit { try engine.setItemTag(itemId: itemID, tagId: tag.id, on: !selected) }
                            } label: {
                                HStack {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(selected ? Theme.accent : Theme.text2)
                                    Text(tag.name)
                                    Spacer()
                                }.contentShape(Rectangle()).padding(.vertical, 8)
                            }
                            Menu {
                                Button("Rename Tag…") { rename = tag; name = tag.name }
                                Button("Delete Tag…", role: .destructive) { removing = tag }
                            } label: { Image(systemName: "ellipsis").padding(8) }
                            #if os(macOS)
                            .menuStyle(.borderlessButton)
                            #endif
                            .fixedSize()
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.text1)
        .padding(16)
        .task(id: itemID) { refresh() }
        .alert("Delete Tag?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { tag in
            Button("Delete", role: .destructive) {
                edit { try engine.deleteTag(tagId: tag.id) }
                if tag.id == rename?.id { rename = nil; name = "" }
            }
            Button("Cancel", role: .cancel) {}
        } message: { tag in Text("Remove “\(tag.name)” from every item in your library?") }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        edit {
            if let rename {
                try engine.renameTag(tagId: rename.id, name: trimmed)
            } else {
                let id = try engine.createTag(name: trimmed)
                try engine.setItemTag(itemId: itemID, tagId: id, on: true)
            }
            name = ""
            rename = nil
        }
    }

    private func edit(_ operation: () throws -> Void) {
        do { try operation(); refresh() }
        catch { refresh(); failure = "Could not update this tag." }
        changed()
    }

    private func refresh() {
        do {
            tags = try engine.tags()
            assigned = Set(try engine.itemTags(itemId: itemID).tags.map(\.id))
            failure = nil
        } catch { failure = "Could not load tags." }
    }
}
