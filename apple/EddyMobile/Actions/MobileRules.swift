import EddyKit
import SwiftUI

/// A source sheet edits only its own translation rules. Re-read settings at
/// save time so other subscriptions, providers and AI actions stay current.
struct MobileTranslationRules {
    let sourceID: String?
    var rules: [AutoRuleView]
    let role: AiRoleView

    init(settings: AiSettingsView, sourceID: String? = nil, role: AiRoleView = .translation) {
        self.role = role
        self.sourceID = sourceID
        rules = settings.rules.filter { Self.includes($0, sourceID, role) }
    }

    private static func includes(_ rule: AutoRuleView, _ sourceID: String?, _ role: AiRoleView) -> Bool {
        if role == .summary { return rule.action == .summarize || rule.action == .tag }
        guard rule.action == .translate else { return false }
        guard let sourceID else { return true }
        return rule.scope == .source(id: sourceID)
    }

    func merged(into current: AiSettingsView) -> AiSettingsView {
        var replacements = rules.filter { Self.includes($0, sourceID, role) }[...]
        var updated = current.rules.compactMap { rule -> AutoRuleView? in
            Self.includes(rule, sourceID, role) ? replacements.popFirst() : rule
        }
        updated.append(contentsOf: replacements)
        return AiSettingsView(
            translationProvider: current.translationProvider,
            localTranslationEnabled: current.localTranslationEnabled,
            targetLanguage: current.targetLanguage,
            glossary: current.glossary,
            syncTranslations: current.syncTranslations,
            translationDailyLimit: current.translationDailyLimit,
            summaryProvider: current.summaryProvider,
            localSummaryEnabled: current.localSummaryEnabled,
            summaryLanguage: current.summaryLanguage,
            syncSummaries: current.syncSummaries,
            summaryDailyLimit: current.summaryDailyLimit,
            rules: updated
        )
    }
}

/// The two rule types share a scope picker. Their matching semantics stay in
/// the core. Only full-text rules have a priority order.
private struct MobileRule {
    var scope: RuleScopeView
    var mode: FullTextModeView = .always
    var minimum: UInt32 = 2000
    var onlyForeign = false
    var action: AutoActionView = .translate

    init(scope: RuleScopeView) { self.scope = scope }

    init(_ rule: FullTextRuleView) {
        switch rule.scope {
        case .all: scope = .all
        case .category(let name): scope = .category(name: name)
        case .source(let id): scope = .source(id: id)
        }
        mode = rule.mode
    }

    init(_ rule: AutoRuleView) {
        scope = rule.scope
        action = rule.action
        minimum = rule.minChars
        onlyForeign = rule.onlyForeign
    }

    var fullText: FullTextRuleView {
        let target: FullTextScopeView = switch scope {
        case .all: .all
        case .category(let name): .category(name: name)
        case .source(let id): .source(id: id)
        }
        return FullTextRuleView(scope: target, mode: mode)
    }

    var automatic: AutoRuleView {
        AutoRuleView(scope: scope, action: action, minChars: minimum, onlyForeign: onlyForeign)
    }

    @MainActor
    func title(in store: MobileModel, kind: MobileRuleKind) -> String {
        switch scope {
        case .all: kind == .fullText ? "All Subscriptions" : "All Articles"
        case .category(let name): "Folder · \(name)"
        case .source(let id): store.sourcesByID[id]?.title ?? "Removed Subscription"
        }
    }

    func detail(for kind: MobileRuleKind) -> String {
        if kind != .fullText {
            let length = minimum == 0 ? "Any length" : "\(minimum.formatted())+ characters"
            if kind == .summary { return (action == .tag ? "Tag" : "Summarize") + " · " + length }
            return onlyForeign ? "\(length) · Foreign only" : length
        }
        switch mode {
        case .auto: return "Automatic"
        case .always: return "Always"
        case .never: return "Never"
        }
    }
}

struct MobileRulesPage: View {
    let kind: MobileRuleKind
    var source: SourceView?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MobileRulesList(kind: kind, source: source, before: { EmptyView() }, after: { EmptyView() })
        .safeAreaInset(edge: .bottom) {
            if source != nil {
                Button("Close") { dismiss() }.paneAction()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
        }
    }
}

enum MobileRuleKind {
    case fullText, translation, summary

    var title: String {
        switch self {
        case .fullText: "Priority"
        case .translation: "Automatic Rules"
        case .summary: "Summary & Tagging Rules"
        }
    }
    var role: AiRoleView { self == .summary ? .summary : .translation }
}

/// Present one editor from the list, never from its recyclable rows. Rules
/// save independently of any surrounding provider draft.
struct MobileRulesList<Before: View, After: View>: View {
    let kind: MobileRuleKind
    var source: SourceView?
    @ViewBuilder var before: () -> Before
    @ViewBuilder var after: () -> After

    private struct Edit: Identifiable {
        let id: Int
        let rule: MobileRule
    }

    @Environment(MobileModel.self) private var store
    @State private var rules: [MobileRule] = []
    @State private var inherited: [MobileRule] = []
    @State private var loadFailed = false
    @State private var editor: Edit?
    @State private var problem: String?

    var body: some View {
        List {
            before()
            if loadFailed {
                Text("Couldn’t load rules.")
                Button("Try Again", action: load)
            } else {
                Section {
                    ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                        Button { editor = Edit(id: index, rule: rule) } label: {
                            HStack {
                                label(rule)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.text3)
                            }
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(Theme.text1)
                    }
                    .onMove(perform: kind == .fullText ? move : nil)
                    .onDelete(perform: delete)
                    Button("Add Rule", systemImage: "plus.circle") {
                        let scope = source.map { RuleScopeView.source(id: $0.id) } ?? .all
                        var rule = MobileRule(scope: scope)
                        if kind == .summary { rule.action = .summarize }
                        editor = Edit(id: rules.count, rule: rule)
                    }
                    .moveDisabled(true)
                } header: {
                    HStack {
                        Text(source?.title ?? kind.title)
                        Spacer()
                        if kind == .fullText && !rules.isEmpty { EditButton().textCase(nil) }
                    }
                } footer: {
                    if kind == .fullText {
                        Text("The first matching rule wins. Drag to reorder. Automatic fetches the full text when a feed appears cut short.")
                    } else if source != nil {
                        Text("Any matching rule can trigger translation when an article arrives or opens.")
                    }
                }
                if !inherited.isEmpty {
                    Section {
                        ForEach(Array(inherited.enumerated()), id: \.offset) { _, rule in label(rule) }
                    } header: {
                        Text("Also Applies to This Subscription")
                    } footer: {
                        Text("These rules still apply if you remove a subscription rule. Edit them in Settings → Translation.")
                    }
                }
            }
            after()
        }
        .listStyle(.insetGrouped)
        .onChange(of: store.revision, initial: true) { if editor == nil { load() } }
        .sheet(item: $editor, onDismiss: load) { edit in
            MobileRuleEditor(kind: kind, source: source, adding: edit.id == rules.count, rule: edit.rule) { rule in
                var updated = rules
                if edit.id == rules.count { updated.append(rule) } else { updated[edit.id] = rule }
                return save(updated)
            }
        }
        .alert("Couldn’t Save Rules", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) { Button("OK") { load() } } message: { Text(problem ?? "") }
    }

    private func label(_ rule: MobileRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(rule.title(in: store, kind: kind))
            Text(rule.detail(for: kind)).font(.subheadline).foregroundStyle(Theme.text2)
        }
        .padding(.vertical, 3)
    }

    private func load() {
        guard let engine = store.engine else { return }
        do {
            switch kind {
            case .fullText:
                rules = try engine.fullTextRules().map(MobileRule.init)
            case .translation, .summary:
                let settings = try engine.aiSettings()
                let current = MobileTranslationRules(settings: settings, sourceID: source?.id, role: kind.role)
                rules = current.rules.map(MobileRule.init)
                if let source {
                    let folder = (store.sourcesByID[source.id] ?? source).category
                    inherited = settings.rules.filter { rule in
                        guard rule.action == .translate else { return false }
                        switch rule.scope {
                        case .all: return true
                        case .category(let name): return name == folder
                        case .source: return false
                        }
                    }.map(MobileRule.init)
                }
            }
            loadFailed = false
        } catch { loadFailed = true }
    }

    private func delete(_ offsets: IndexSet) {
        var updated = rules
        updated.remove(atOffsets: offsets)
        problem = save(updated)
    }

    private func move(_ offsets: IndexSet, to destination: Int) {
        var updated = rules
        updated.move(fromOffsets: offsets, toOffset: destination)
        problem = save(updated)
    }

    private func save(_ updated: [MobileRule]) -> String? {
        guard let engine = store.engine else { return nil }
        let changed = "Rules changed on another device. Reopen the rule and try again."
        do {
            switch kind {
            case .fullText:
                let original = try engine.fullTextRules()
                guard original == rules.map(\.fullText) else { return changed }
                let replacement = updated.map(\.fullText)
                if replacement != original { try engine.setFullTextRules(rules: replacement) }
            case .translation, .summary:
                let current = try engine.aiSettingsSnapshot().settings
                var replacement = MobileTranslationRules(settings: current, sourceID: source?.id, role: kind.role)
                guard replacement.rules == rules.map(\.automatic) else { return changed }
                replacement.rules = updated.map(\.automatic)
                let settings = replacement.merged(into: current)
                if settings != current {
                    try engine.commitAiSettings(settings: settings, translation: .keep, summary: .keep)
                }
            }
            rules = updated
            store.changed()
            return nil
        } catch { return "Couldn’t save these changes. Try again." }
    }
}

private struct MobileRuleEditor: View {
    let kind: MobileRuleKind
    let source: SourceView?
    let adding: Bool
    @State var rule: MobileRule
    let save: (MobileRule) -> String?

    @Environment(MobileModel.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var minimum: String?
    @State private var problem: String?

    private var characters: UInt32? { UInt32(minimum ?? String(rule.minimum)) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if kind == .summary {
                        Picker("Action", selection: $rule.action) {
                            Text("Summarize").tag(AutoActionView.summarize)
                            Text("Tag").tag(AutoActionView.tag)
                        }
                    }
                    if let source {
                        LabeledContent("Subscription", value: source.title)
                    } else {
                        NavigationLink {
                            RuleScopePicker(kind: kind, scope: $rule.scope)
                        } label: {
                            LabeledContent("Scope", value: rule.title(in: store, kind: kind))
                        }
                    }
                }
                if kind == .fullText {
                    Section {
                        Picker("Full Text", selection: $rule.mode) {
                            Text("Automatic").tag(FullTextModeView.auto)
                            Text("Always").tag(FullTextModeView.always)
                            Text("Never").tag(FullTextModeView.never)
                        }
                        .pickerStyle(.inline)
                    } footer: {
                        Text("Automatic checks whether the feed contains only excerpts before fetching the full article.")
                    }
                } else {
                    Section {
                        LabeledContent("Minimum Characters") {
                            TextField("", text: Binding(
                                get: { minimum ?? String(rule.minimum) }, set: { minimum = $0 }
                            ), prompt: Text("0"))
                            .accessibilityIdentifier("Rule.minimum")
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(minWidth: 82)
                        }
                        if kind == .translation { Toggle("Foreign Only", isOn: $rule.onlyForeign) }
                    } footer: {
                        if characters == nil {
                            Text("Enter a whole number of characters, or 0 for any length.").foregroundStyle(Theme.danger)
                        } else if kind == .summary {
                            Text("Use 0 for any length.")
                        } else {
                            Text("Use 0 for any length. Foreign Only requires a detected language different from your translation target.")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(adding ? "Add Rule" : "Edit Rule")
            .navigationBarTitleDisplayMode(.inline)
            .paneBar(edge: .bottom) {
                VStack {
                    if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.danger) }
                    HStack {
                        Button("Cancel") { dismiss() }.paneAction()
                        Spacer()
                        Button("Save") {
                            guard let characters else { return }
                            rule.minimum = characters
                            problem = save(rule)
                            if problem == nil { dismiss() }
                        }
                        .paneAction(prominent: true)
                        .accessibilityIdentifier("Rule.save")
                        .disabled(characters == nil)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
        }
    }
}

private struct RuleScopePicker: View {
    let kind: MobileRuleKind
    @Binding var scope: RuleScopeView
    @Environment(MobileModel.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            if search.isEmpty {
                choice(.all, name: kind == .fullText ? "All Subscriptions" : "All Articles")
            }
            let folders = store.folders.filter { matches($0) }
            if !folders.isEmpty {
                Section("Folders") {
                    ForEach(folders, id: \.self) { choice(.category(name: $0), name: $0) }
                }
            }
            let feeds = store.feeds.filter { matches($0.title) }
            if !feeds.isEmpty {
                Section("Subscriptions") {
                    ForEach(feeds, id: \.id) { choice(.source(id: $0.id), name: $0.title) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Scope")
        .searchable(text: $search, prompt: "Folders and subscriptions")
    }

    private func matches(_ name: String) -> Bool {
        search.isEmpty || name.localizedStandardContains(search)
    }

    private func choice(_ target: RuleScopeView, name: String) -> some View {
        Button {
            scope = target
            dismiss()
        } label: {
            HStack {
                Text(name).foregroundStyle(Theme.text1)
                Spacer()
                if scope == target { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(scope == target ? .isSelected : [])
    }
}
