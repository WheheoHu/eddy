import AppKit
import EddyKit
import SwiftUI

// MARK: - Translation and summary settings

/// Used to prompt before saving or testing. The engine also verifies the
/// credential's actual binding under the configuration lock.
private struct ProviderOrigin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ address: String) {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              (url.port ?? 0) <= 65535 else { return nil }
        self.scheme = scheme
        self.host = host
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    var address: String { "\(scheme)://\(host):\(port)" }
}

private struct ProviderDraft: Equatable {
    var proto: AiProtocolView
    var baseURL: String
    var modelID: String
    var concurrency: Int

    init(_ provider: ProviderView? = nil) {
        proto = provider?.protocol ?? .auto
        baseURL = provider?.baseUrl ?? ""
        modelID = provider?.model ?? ""
        concurrency = Int(provider?.maxConcurrency ?? 1)
    }

    var origin: ProviderOrigin? { ProviderOrigin(baseURL) }
    var empty: Bool { url.isEmpty && model.isEmpty }
    private var url: String { baseURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var model: String { modelID.trimmingCharacters(in: .whitespacesAndNewlines) }

    var value: ProviderView? {
        guard origin != nil, !model.isEmpty else { return nil }
        return ProviderView(protocol: proto, baseUrl: url, model: model, maxConcurrency: UInt32(concurrency))
    }

    func merged(from original: ProviderDraft, into current: ProviderDraft) -> ProviderView? {
        if self == original { return current.value }
        guard !empty else { return nil }
        var merged = current
        if proto != original.proto { merged.proto = proto }
        if url != original.url { merged.baseURL = url }
        if model != original.model { merged.modelID = model }
        if concurrency != original.concurrency { merged.concurrency = concurrency }
        return merged.value
    }
}

/// Compare the editable values to the last load, never to the latest sync.
private struct AISettingsDraft {
    var provider = ProviderDraft()
    var language = "English"
    var glossary = ""
    var sync = true
    var localEnabled = false
    var dailyLimitEnabled = false
    var dailyLimitValue = 100
    var dailyLimit: UInt32? { dailyLimitEnabled ? UInt32(dailyLimitValue) : nil }
    var rules: [AIRuleDraft] = []

    init() {}

    init(_ settings: AiSettingsView, role: AiRoleView) {
        let translation = role == .translation
        provider = ProviderDraft(translation ? settings.translationProvider : settings.summaryProvider)
        language = translation ? settings.targetLanguage : settings.summaryLanguage
        glossary = settings.glossary
        sync = translation ? settings.syncTranslations : settings.syncSummaries
        localEnabled = translation ? settings.localTranslationEnabled : settings.localSummaryEnabled
        if let limit = translation ? settings.translationDailyLimit : settings.summaryDailyLimit {
            dailyLimitEnabled = true
            dailyLimitValue = Int(limit)
        }
        rules = settings.rules.filter { ($0.action == .translate) == translation }.map(AIRuleDraft.init)
    }

    func merged(role: AiRoleView, from original: AiSettingsView, into current: AiSettingsView,
                provider: ProviderView?) -> AiSettingsView {
        let translation = role == .translation
        let replacements = rules.compactMap(\.value)
        var updatedRules = current.rules
        for action in [AutoActionView.translate, .summarize, .tag] where (action == .translate) == translation {
            let edited = replacements.filter { $0.action == action }
            if edited != original.rules.filter({ $0.action == action }) {
                updatedRules = updatedRules.replacing(action, with: edited)
            }
        }
        return AiSettingsView(
            translationProvider: translation && localEnabled ? provider : current.translationProvider,
            localTranslationEnabled: translation && localEnabled != original.localTranslationEnabled ? localEnabled : current.localTranslationEnabled,
            targetLanguage: translation && language != original.targetLanguage ? language : current.targetLanguage,
            glossary: translation && glossary != original.glossary ? glossary : current.glossary,
            syncTranslations: translation && sync != original.syncTranslations ? sync : current.syncTranslations,
            translationDailyLimit: translation && dailyLimit != original.translationDailyLimit ? dailyLimit : current.translationDailyLimit,
            summaryProvider: !translation && localEnabled ? provider : current.summaryProvider,
            localSummaryEnabled: !translation && localEnabled != original.localSummaryEnabled ? localEnabled : current.localSummaryEnabled,
            summaryLanguage: !translation && language != original.summaryLanguage ? language : current.summaryLanguage,
            syncSummaries: !translation && sync != original.syncSummaries ? sync : current.syncSummaries,
            summaryDailyLimit: !translation && dailyLimit != original.summaryDailyLimit ? dailyLimit : current.summaryDailyLimit,
            rules: updatedRules
        )
    }
}

private extension AiSettingsSnapshotView {
    func hasKey(_ role: AiRoleView) -> Bool {
        role == .translation ? hasTranslationKey : hasSummaryKey
    }

    func provider(_ role: AiRoleView) -> ProviderView? {
        role == .translation ? settings.translationProvider : settings.summaryProvider
    }
}

struct AISettingsPage: View {
    @Environment(AppModel.self) private var model
    let role: AiRoleView
    @AppStorage("reader.translationMode") private var layout: ReadingMode = .bilingual
    @State private var loadedGeneration: Int?
    @State private var serverFirst = false
    @State private var usageToday: UInt32 = 0
    @State private var baseline: AiSettingsSnapshotView?
    @State private var draft = AISettingsDraft()
    @State private var key = ""
    @State private var testing = false
    @State private var testNote = ""
    @State private var note = ""
    @State private var noteFade: Task<Void, Never>?
    @FocusState private var focus: Field?

    private enum Field: Hashable { case baseURL, model, key, glossary }

    private var paired: Bool { model.status?.mode == .server }
    private var translation: Bool { role == .translation }
    private var hasSavedKey: Bool { baseline?.hasKey(role) == true }
    private var newKey: String? {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func needsConsent(_ snapshot: AiSettingsSnapshotView) -> Bool {
        snapshot.hasKey(role) && newKey == nil &&
            (draft.provider.origin == nil || draft.provider.origin != snapshot.provider(role).flatMap { ProviderOrigin($0.baseUrl) })
    }

    var body: some View {
        Form {
            if translation {
                Section {
                    SettingsChoice("Translation layout", selection: $layout, options: [
                        (.bilingual, "Bilingual"), (.translation, "Translation only"),
                    ])
                    languageField
                    SettingsField("Glossary", text: $draft.glossary, prompt: Text("term = translation, one per line"), lines: 2...4, width: 320)
                        .focused($focus, equals: .glossary)
                    Toggle("Sync translations across devices", isOn: $draft.sync)
                        .onChange(of: draft.sync) { save() }
                    TranslationRuleEditor(rules: $draft.rules) { save() }
                } header: {
                    Text("Translation")
                } footer: {
                    Text("Rules apply when articles arrive or you open them. Set the minimum to 0 for any length. “Foreign only” requires a detected language different from the target language.")
                        .foregroundStyle(Theme.text2)
                }
            } else {
                Section {
                    languageField
                    Toggle("Sync summaries across devices", isOn: $draft.sync)
                        .onChange(of: draft.sync) { save() }
                    rulesList(for: .summarize)
                } header: {
                    Text("Summaries")
                } footer: {
                    Text("Rules summarize new articles as they arrive.").foregroundStyle(Theme.text2)
                }
                Section {
                    rulesList(for: .tag)
                } header: {
                    Text("Tagging")
                } footer: {
                    Text("Rules tag new articles using your own tags. Articles you have tagged already are left alone.")
                        .foregroundStyle(Theme.text2)
                }
            }
            providerSection
            Section {
                Toggle("Daily limit for automatic work", isOn: $draft.dailyLimitEnabled)
                    .onChange(of: draft.dailyLimitEnabled) { save() }
                if draft.dailyLimitEnabled {
                    SettingsStepper("Requests per day", value: $draft.dailyLimitValue, in: 0...2000, step: 25)
                        .onChange(of: draft.dailyLimitValue) { save() }
                    LabeledContent("Used today", value: "\(usageToday) / \(draft.dailyLimitValue)")
                        .onAppear(perform: refreshUsage)
                        .onChange(of: model.revision) { refreshUsage() }
                }
            } header: {
                Text("Daily Limit")
            } footer: {
                Text(translation
                     ? "Set 0 to pause automatic translations on this Mac. Manual requests still count and can exceed the limit."
                     : "Summaries and tagging share this limit on this Mac. Set 0 to pause automatic work. Manual requests can exceed the limit.")
            }
            if !note.isEmpty { Text(note).foregroundStyle(Theme.text2).font(.callout) }
        }
        .disabled(baseline == nil)
        .onSubmit { save() }
        .onChange(of: focus) { old, _ in if old != nil { save() } }
        .onAppear(perform: load)
        .onDisappear { save(); key = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in save() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in save() }
    }

    private var languageField: some View {
        SettingsLanguage(translation ? "Translate into" : "Summary language",
                         language: Binding(get: { draft.language }, set: { draft.language = $0; save() }))
    }

    private var providerSection: some View {
        Section {
            Toggle("Enable Local Provider", isOn: $draft.localEnabled)
                .onChange(of: draft.localEnabled) {
                    if !draft.localEnabled { key = ""; testNote = "" }
                    save()
                }
            if draft.localEnabled {
                if paired {
                    SettingsChoice("Prefer", selection: Binding(get: { serverFirst }, set: { enabled in
                        guard let engine = model.engine else { return }
                        do {
                            try engine.setServerFirst(role: role, enabled: enabled)
                            serverFirst = enabled
                        } catch { flash("Couldn’t save the preferred provider.", fade: false) }
                    }), options: [(false, "Local"), (true, "Server")])
                }
                providerFields
            }
        } header: {
            Text("Local Provider")
        } footer: {
            if !draft.localEnabled {
                Text(paired
                     ? "Using your Eddy Server for saved articles. Turn on Local Provider to run models on this Mac or translate live web pages."
                     : "Turn on Local Provider to configure a model on this Mac, or pair an Eddy Server in Accounts & Servers.")
            } else {
                Text(translation
                     ? "Supports OpenAI-compatible Chat Completions (/v1) and Gemini native (/v1beta) endpoints. The API key stays in this Mac’s keychain and is never synced."
                     : "Used for summaries, automatic tagging and Video stages left blank. The API key stays in this Mac’s keychain and is never synced.")
            }
        }
    }

    @ViewBuilder private var providerFields: some View {
        aiProtocolPicker($draft.provider.proto) { save() }
        let gemini = draft.provider.proto == .gemini
        SettingsField("API URL", text: $draft.provider.baseURL, prompt: Text(gemini ? "https://generativelanguage.googleapis.com/v1beta" : "https://api.openai.com/v1"), width: 320)
            .focused($focus, equals: .baseURL)
        SettingsField("Model", text: $draft.provider.modelID, prompt: Text(gemini ? (translation ? "gemini-2.5-flash" : "gemini-2.5-pro") : (translation ? "gpt-4.1-mini" : "gpt-4.1")))
            .focused($focus, equals: .model)
        HStack {
            SettingsField("API key", text: $key, prompt: hasSavedKey ? Text("Saved in keychain") : nil, secure: true)
                .focused($focus, equals: .key)
            if hasSavedKey {
                Button("Remove Key", role: .destructive) { key = ""; save(.clear) }
            }
        }
        if draft.provider.value == nil, !draft.provider.empty || newKey != nil {
            Text("Enter an HTTP or HTTPS API URL and a model, or clear both to disable this provider.")
                .foregroundStyle(Theme.danger)
        } else if let baseline, needsConsent(baseline) {
            if let origin = draft.provider.origin {
                Text("The API address has changed. Enter a new key, remove the saved key, or allow \(origin.address) to use it.")
                    .foregroundStyle(Theme.danger)
                Button("Save and Reuse Key for This Address") { save(.reuseForNewOrigin) }
            } else {
                Text("Remove the saved key to disable this provider.").foregroundStyle(Theme.danger)
            }
        }
        SettingsStepper("Concurrent requests", value: $draft.provider.concurrency, in: 1...Int(model.engine?.maxAiConcurrency() ?? 8))
            .onChange(of: draft.provider.concurrency) { save() }
        HStack {
            Button("Test") { Task { await test() } }
                .disabled(testing || draft.provider.value == nil || (newKey == nil && !hasSavedKey) || baseline.map(needsConsent) == true)
                .help("Send one test request per concurrent request. Your provider may charge for these requests.")
            if testing { ProgressView().controlSize(.small) }
            Text(testNote).foregroundStyle(Theme.text2).textSelection(.enabled)
        }
    }

    private func refreshUsage() {
        usageToday = (try? model.engine?.aiRoleUsageToday(role: role)) ?? 0
    }

    @ViewBuilder
    private func rulesList(for action: AutoActionView) -> some View {
        ForEach($draft.rules) { $row in
            if row.rule.action == action {
                let id = row.id
                AIRuleRow(rule: $row.rule, feeds: model.feeds, folders: model.folders) {
                    draft.rules.removeAll { $0.id == id }
                    save()
                }
                .onChange(of: row.rule) { save() }
            }
        }
        Button(action == .summarize ? "Add Summary Rule" : "Add Tagging Rule") {
            draft.rules.append(AIRuleDraft(AutoRuleView(scope: .all, action: action, minChars: 2000, onlyForeign: false)))
            save()
        }
    }

    private func load() {
        guard let engine = model.engine else { return }
        do {
            let snapshot = try engine.aiSettingsSnapshot()
            loadedGeneration = model.profileGeneration
            serverFirst = engine.serverFirst(role: role)
            baseline = snapshot
            draft = AISettingsDraft(snapshot.settings, role: role)
        } catch {
            flash("Couldn’t load AI settings. Unlock the keychain and reopen this page.", fade: false)
        }
    }

    private func save(_ choice: AiKeyActionView = .keep) {
        guard loadedGeneration == model.profileGeneration, let baseline, let engine = model.engine else { return }
        guard !draft.rules.contains(where: { $0.value == nil }) else {
            flash("Enter a whole number of characters, or 0 for any length.", fade: false)
            return
        }
        do {
            let latest = try engine.aiSettingsSnapshot()
            let original = ProviderDraft(baseline.provider(role))
            let current = ProviderDraft(latest.provider(role))
            let provider = draft.provider.merged(from: original, into: current)
            // Keep the URL and credential together, including when a blur
            // saves an unrelated field while the user is still editing.
            let incomplete = !draft.provider.empty && draft.provider.value == nil
            let pending = draft.localEnabled && (incomplete || (choice == .keep && (needsConsent(baseline) || needsConsent(latest))))
            var action = draft.localEnabled ? choice : .keep
            if pending, action != .clear { action = .keep }
            if draft.localEnabled, !pending, let newKey { action = .set(key: newKey) }
            if action != .keep && action != .clear {
                guard let provider, ProviderOrigin(provider.baseUrl) == draft.provider.origin,
                      current.origin == original.origin else {
                    flash("Check the provider address and model. Reopen this page if the provider changed.", fade: false)
                    return
                }
            }
            let updated = draft.merged(role: role, from: baseline.settings, into: latest.settings,
                                       provider: pending ? latest.provider(role) : provider)
            let changed = updated != latest.settings || action != .keep
            guard changed || latest != baseline else { return }
            var saved = latest
            if changed {
                try engine.commitAiSettings(settings: updated, translation: translation ? action : .keep,
                                            summary: translation ? .keep : action)
                model.reloadSoon()
                if action != .keep { key = "" }
                saved = try engine.aiSettingsSnapshot()
            }
            // A concurrent edit may already equal our draft. Rebase even
            // in that case so a subsequent edit back is still recognized.
            self.baseline = saved
            var refreshed = AISettingsDraft(saved.settings, role: role)
            if draft.localEnabled, (pending && draft.provider != original) || (draft.provider.empty && provider == nil) {
                refreshed.provider = draft.provider
            }
            if refreshed.rules.map(\.rule) == draft.rules.compactMap(\.value) { refreshed.rules = draft.rules }
            draft = refreshed
            if changed { flash(pending ? "Provider changes are still pending." : "Saved", fade: !pending) }
        } catch {
            flash("Couldn’t save AI settings. Check the provider address and unlock the keychain.", fade: false)
        }
    }

    private func flash(_ text: String, fade: Bool = true) {
        noteFade?.cancel()
        note = text
        guard fade else { return }
        noteFade = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { note = "" }
        }
    }

    private func test() async {
        guard draft.localEnabled, loadedGeneration == model.profileGeneration,
              let engine = model.engine, let baseline, let provider = draft.provider.value,
              !needsConsent(baseline), !testing else { return }
        testing = true
        testNote = ""
        defer { testing = false }
        do {
            let latest = try engine.aiSettingsSnapshot()
            guard !needsConsent(latest), newKey != nil || latest.hasKey(role) else {
                testNote = "Enter a key for this address or confirm reuse before testing."
                return
            }
            let result = try await engine.testProviderConnection(role: role, provider: provider, key: newKey,
                                                                 language: draft.language, shareTranslationKey: false)
            let seconds = (Double(result.elapsedMs) / 1000).formatted(.number.precision(.fractionLength(1)))
            testNote = String(localized: "\(result.passed)/\(result.total) passed in \(seconds) s")
            if result.error != nil { testNote += " — Check the URL, protocol, model and API key." }
        } catch {
            testNote = "Test failed. Check the URL, protocol, model and API key."
        }
    }
}

// MARK: - Subscription translation rules

private extension Array where Element == AutoRuleView {
    /// Keep the relative order of rules for other sources and AI actions.
    func replacing(_ action: AutoActionView, for sourceID: String? = nil, with replacements: [AutoRuleView]) -> [AutoRuleView] {
        var pending = replacements[...]
        var result = compactMap { rule -> AutoRuleView? in
            guard rule.action == action else { return rule }
            if let sourceID, rule.scope != .source(id: sourceID) { return rule }
            return pending.popFirst()
        }
        result.append(contentsOf: pending)
        return result
    }
}

/// Keep partial numeric input out of the synced settings until committed.
private struct AIRuleDraft: Identifiable {
    let id = UUID()
    var rule: AutoRuleView
    var minimum: String

    init(_ rule: AutoRuleView) {
        self.rule = rule
        minimum = String(rule.minChars)
    }

    var value: AutoRuleView? {
        guard let characters = UInt32(minimum) else { return nil }
        return AutoRuleView(scope: rule.scope, action: rule.action, minChars: characters, onlyForeign: rule.onlyForeign)
    }
}

struct SubscriptionTranslationRules: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let feed: SourceView
    @State private var original: [AutoRuleView]?
    @State private var rules: [AIRuleDraft] = []
    @State private var inherited: [AutoRuleView] = []
    @State private var warning = ""
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Translate Rules").font(Theme.title(20)).padding(.horizontal, 28)
            Form {
                Section {
                    TranslationRuleEditor(rules: $rules, feed: feed) {}
                } header: {
                    Text(verbatim: feed.title)
                } footer: {
                    Text("Articles are translated when they arrive or you open them. Set the minimum to 0 for any length. “Foreign only” requires a detected language different from the target language.")
                }
                if !inherited.isEmpty {
                    Section {
                        ForEach(Array(inherited.enumerated()), id: \.offset) { _, rule in
                            HStack {
                                if case let .category(name) = rule.scope {
                                    Text("Folder “\(name)”")
                                } else {
                                    Text("All articles")
                                }
                                Spacer()
                                Text("Minimum \(rule.minChars) characters").foregroundStyle(Theme.text2)
                                if rule.onlyForeign { Text("Foreign only").foregroundStyle(Theme.text2) }
                            }
                        }
                    } header: {
                        Text("Other Rules That Apply")
                    } footer: {
                        Text("Any matching rule can trigger translation, even if you remove all rules for this subscription. Edit these rules in Settings → Translation.")
                    }
                }
            }
            .disabled(original == nil)
            if !warning.isEmpty { Text(warning).foregroundStyle(Theme.text2).padding(.horizontal, 28) }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(Theme.danger).padding(.horizontal, 28) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(original == nil || rules.contains { $0.value == nil } || original == rules.compactMap(\.value))
            }
            .padding(.horizontal, 28)
        }
        .padding(.vertical, 22)
        .settingsPageStyle()
        .frame(width: 510, height: 400)
        .background(Theme.list)
        .onAppear(perform: load)
    }

    private func belongsToFeed(_ rule: AutoRuleView) -> Bool {
        rule.action == .translate && rule.scope == .source(id: feed.id)
    }

    private func load() {
        guard let engine = model.engine else { return }
        do {
            let snapshot = try engine.aiSettingsSnapshot()
            let settings = snapshot.settings
            let sourceRules = settings.rules.filter(belongsToFeed)
            original = sourceRules
            rules = sourceRules.map(AIRuleDraft.init)
            inherited = settings.rules.filter {
                $0.action == .translate && !belongsToFeed($0) && $0.scope.matches(sourceID: feed.id, category: feed.category)
            }
            if model.status?.mode == .server { return }
            if !settings.localTranslationEnabled || settings.translationProvider == nil || !snapshot.hasTranslationKey {
                warning = String(localized: "Set up a provider and API key in Settings → Translation to run these rules.")
            } else if settings.translationDailyLimit == 0 {
                warning = String(localized: "Automatic translation is paused. Increase the daily limit in Settings → Translation.")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        guard let engine = model.engine, let original else { return }
        let replacements = rules.compactMap(\.value)
        guard replacements.count == rules.count, original != replacements else { return }
        do {
            // A sync may have changed other rules or providers while the
            // sheet was open. Replace only this subscription's translations.
            let current = try engine.aiSettingsSnapshot().settings
            guard current.rules.filter(belongsToFeed) == original else {
                errorMessage = String(localized: "These rules changed on another device. Reopen this sheet to see the changes.")
                return
            }
            let updated = AiSettingsView(
                translationProvider: current.translationProvider, localTranslationEnabled: current.localTranslationEnabled,
                targetLanguage: current.targetLanguage,
                glossary: current.glossary, syncTranslations: current.syncTranslations,
                translationDailyLimit: current.translationDailyLimit, summaryProvider: current.summaryProvider,
                localSummaryEnabled: current.localSummaryEnabled, summaryLanguage: current.summaryLanguage,
                syncSummaries: current.syncSummaries,
                summaryDailyLimit: current.summaryDailyLimit,
                rules: current.rules.replacing(.translate, for: feed.id, with: replacements)
            )
            try engine.commitAiSettings(settings: updated, translation: .keep, summary: .keep)
            model.reloadSoon()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct TranslationRuleEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var rules: [AIRuleDraft]
    var feed: SourceView? = nil
    let save: () -> Void

    var body: some View {
        ForEach($rules) { $draft in
            let id = draft.id
            AIRuleRow(
                rule: $draft.rule,
                feeds: feed == nil ? model.feeds : [],
                folders: feed == nil ? model.folders : [],
                fixedScope: feed != nil,
                minimum: $draft.minimum,
                commit: save
            ) {
                rules.removeAll { $0.id == id }
                save()
            }
            .onChange(of: draft.rule) { _, _ in save() }
        }
        Button("Add Translation Rule") {
            let scope = feed.map { RuleScopeView.source(id: $0.id) } ?? .all
            rules.append(AIRuleDraft(AutoRuleView(scope: scope, action: .translate, minChars: 2000, onlyForeign: false)))
            save()
        }
    }
}

// MARK: - Shared Controls

@ViewBuilder
private func aiProtocolPicker(_ selection: Binding<AiProtocolView>, onChange: @escaping () -> Void) -> some View {
    SettingsChoice("Protocol", selection: selection, options: [
        (AiProtocolView.auto, String(localized: "Automatic")),
        (.openAi, String(localized: "OpenAI Compatible (/v1)")),
        (.gemini, String(localized: "Gemini Native (/v1beta)")),
    ])
    .onChange(of: selection.wrappedValue) { _, _ in onChange() }
}

/// One automatic rule: where it applies, and for translation whether it
/// skips articles already in the target language.
struct AIRuleRow: View {
    @Binding var rule: AutoRuleView
    let feeds: [SourceView]
    let folders: [String]
    var fixedScope = false
    var minimum: Binding<String>? = nil
    var commit: (() -> Void)? = nil
    let remove: () -> Void
    @FocusState private var minimumFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if fixedScope { minimumField } else { scopePicker }
                Spacer(minLength: 8)
                if rule.action == .translate {
                    Toggle("Foreign only", isOn: Binding(get: { rule.onlyForeign }, set: { rule = AutoRuleView(scope: rule.scope, action: rule.action, minChars: rule.minChars, onlyForeign: $0) }))
                        .toggleStyle(FlatToggleStyle(compact: true))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text2)
                }
                Button(role: .destructive, action: remove) { Image(systemName: "minus") }
                    .buttonStyle(FlatButtonStyle(size: 26)).help("Remove")
            }
            if !fixedScope && rule.action == .translate { minimumField }
            if let minimum, UInt32(minimum.wrappedValue) == nil {
                Text("Enter a whole number of characters, or 0 for any length.")
                    .font(.system(size: 12)).foregroundStyle(Theme.danger)
            }
        }
    }

    @ViewBuilder private var minimumField: some View {
        if let minimum {
            HStack {
                Text("Minimum characters").font(.system(size: 12)).foregroundStyle(Theme.text2)
                TextField("Minimum characters", text: minimum)
                    .labelsHidden()
                    .flatField(focused: minimumFocused)
                    .focused($minimumFocused)
                    .frame(width: 106)
                    .onChange(of: minimumFocused) { _, focused in
                        if !focused { commit?() }
                    }
            }
        }
    }

    private var scopePicker: some View {
        Picker("", selection: Binding(get: { scopeTag }, set: { rule = AutoRuleView(scope: scope(from: $0), action: rule.action, minChars: rule.minChars, onlyForeign: rule.onlyForeign) })) {
            Text("All articles").tag("all")
            if !folders.isEmpty {
                Divider()
                ForEach(folders, id: \.self) { Text("Folder: \($0)").tag("category:\($0)") }
            }
            Divider()
            ForEach(feeds) { Text($0.title).tag("source:\($0.id)") }
            if case let .source(id) = rule.scope, !feeds.contains(where: { $0.id == id }) {
                Text("Removed subscription").tag(scopeTag)
            }
        }
        .labelsHidden()
        .flatPopup()
    }

    private var scopeTag: String {
        switch rule.scope {
        case .all: "all"
        case let .source(id): "source:\(id)"
        case let .category(name): "category:\(name)"
        }
    }

    private func scope(from tag: String) -> RuleScopeView {
        if tag.hasPrefix("source:") { return .source(id: String(tag.dropFirst(7))) }
        if tag.hasPrefix("category:") { return .category(name: String(tag.dropFirst(9))) }
        return .all
    }
}
