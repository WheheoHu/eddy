import EddyKit
import SwiftUI

/// Only the non-secret fields for this role. The other provider and automatic
/// rules may change during a sync while the sheet is open.
struct MobileAIDraft {
    let role: AiRoleView
    private let original: AiSettingsView
    var api: AiProtocolView
    var baseURL: String
    var model: String
    var concurrency: UInt32
    var languageChoice: String
    var customLanguage: String
    var language: String {
        get { languageChoice == AiLanguagePreset.otherValue ? customLanguage : languageChoice }
        set {
            languageChoice = AiLanguagePreset.pickerValue(for: newValue)
            customLanguage = AiLanguagePreset.isPreset(newValue) ? "" : newValue
        }
    }
    var localEnabled: Bool
    var dailyLimitEnabled: Bool
    var dailyLimitValue: UInt32
    var dailyLimit: UInt32? { dailyLimitEnabled ? dailyLimitValue : nil }
    var glossary: String
    var syncResults: Bool

    init(role: AiRoleView, settings: AiSettingsView) {
        self.role = role
        let translation = role == .translation
        let provider = translation ? settings.translationProvider : settings.summaryProvider
        original = settings
        api = provider?.protocol ?? .auto
        baseURL = provider?.baseUrl ?? ""
        model = provider?.model ?? ""
        concurrency = provider?.maxConcurrency ?? 1
        let language = translation ? settings.targetLanguage : settings.summaryLanguage
        languageChoice = AiLanguagePreset.pickerValue(for: language)
        customLanguage = AiLanguagePreset.isPreset(language) ? "" : language
        localEnabled = translation ? settings.localTranslationEnabled : settings.localSummaryEnabled
        let limit = translation ? settings.translationDailyLimit : settings.summaryDailyLimit
        dailyLimitEnabled = limit != nil
        dailyLimitValue = limit ?? 100
        glossary = settings.glossary
        syncResults = translation ? settings.syncTranslations : settings.syncSummaries
    }

    private var endpoint: URL? {
        guard let address = baseURL.mobileAddress, let url = URL(string: address),
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    var provider: ProviderView? {
        guard endpoint != nil, !model.mobileTrimmed.isEmpty else { return nil }
        return ProviderView(protocol: api, baseUrl: baseURL.mobileTrimmed,
                            model: model.mobileTrimmed, maxConcurrency: concurrency)
    }

    /// Don't silently send a saved key to another server, even for a test.
    var sameServer: Bool {
        let saved = role == .translation ? original.translationProvider : original.summaryProvider
        guard let originalURL = saved?.baseUrl, let old = URL(string: originalURL), let endpoint else { return false }
        return old.scheme?.lowercased() == endpoint.scheme?.lowercased()
            && old.host?.lowercased() == endpoint.host?.lowercased() && old.port == endpoint.port
    }

    var problem: String? {
        if language.mobileTrimmed.isEmpty || language.mobileTrimmed == AiLanguagePreset.otherValue {
            return "Enter a language."
        }
        guard localEnabled else { return nil }
        if !baseURL.mobileTrimmed.isEmpty && endpoint == nil {
            return "Enter an HTTP or HTTPS URL without credentials, query parameters or a fragment."
        }
        if baseURL.mobileTrimmed.isEmpty != model.mobileTrimmed.isEmpty {
            return "Enter both the API URL and the model, or clear both to disable this provider."
        }
        return nil
    }

    func merged(into current: AiSettingsView) -> AiSettingsView {
        let translation = role == .translation
        let initial = MobileAIDraft(role: role, settings: original)
        var latest = MobileAIDraft(role: role, settings: current)
        if localEnabled != initial.localEnabled { latest.localEnabled = localEnabled }
        if dailyLimit != initial.dailyLimit {
            latest.dailyLimitEnabled = dailyLimitEnabled
            latest.dailyLimitValue = dailyLimitValue
        }
        if localEnabled {
            if api != initial.api { latest.api = api }
            if baseURL != initial.baseURL { latest.baseURL = baseURL }
            if model != initial.model { latest.model = model }
            if concurrency != initial.concurrency { latest.concurrency = concurrency }
        }
        if language != initial.language, !language.mobileTrimmed.isEmpty, language.mobileTrimmed != AiLanguagePreset.otherValue {
            latest.language = language.mobileTrimmed
        }
        if glossary != initial.glossary { latest.glossary = glossary }
        if syncResults != initial.syncResults { latest.syncResults = syncResults }
        return AiSettingsView(
            translationProvider: translation && localEnabled ? latest.provider : current.translationProvider,
            localTranslationEnabled: translation ? latest.localEnabled : current.localTranslationEnabled,
            targetLanguage: translation ? latest.language : current.targetLanguage,
            glossary: translation ? latest.glossary : current.glossary,
            syncTranslations: translation ? latest.syncResults : current.syncTranslations,
            translationDailyLimit: translation ? latest.dailyLimit : current.translationDailyLimit,
            summaryProvider: !translation && localEnabled ? latest.provider : current.summaryProvider,
            localSummaryEnabled: translation ? current.localSummaryEnabled : latest.localEnabled,
            summaryLanguage: translation ? current.summaryLanguage : latest.language,
            syncSummaries: translation ? current.syncSummaries : latest.syncResults,
            summaryDailyLimit: translation ? current.summaryDailyLimit : latest.dailyLimit,
            rules: current.rules
        )
    }

    func commit(to engine: EddyEngine, removeKey: Bool, newKey: String?, reuseKey: Bool) throws {
        let current = try engine.aiSettingsSnapshot().settings
        let updated = merged(into: current)
        let target = role == .translation ? updated.translationProvider : updated.summaryProvider
        let action: AiKeyActionView
        if !localEnabled {
            action = .keep
        } else if removeKey {
            action = .clear
        } else if let newKey {
            // A second settings window could have changed the endpoint.
            guard target?.baseUrl == provider?.baseUrl else { throw URLError(.badURL) }
            action = .set(key: newKey)
        } else if reuseKey && !sameServer {
            guard target?.baseUrl == provider?.baseUrl else { throw URLError(.badURL) }
            action = .reuseForNewOrigin
        } else {
            action = .keep
        }
        try engine.commitAiSettings(settings: updated, translation: role == .translation ? action : .keep,
                                    summary: role == .summary ? action : .keep)
    }
}

struct MobileAISettings: View {
    let role: AiRoleView
    var pushed = false
    let changed: () -> Void

    @Environment(MobileModel.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reader.translationMode") private var layout = ReadingLanguage.bilingual.rawValue
    @State private var request = MobileSheetRequest()
    @State private var draft: MobileAIDraft?
    @State private var savedKey = false
    @State private var key = ""
    @State private var removeKey = false
    @State private var reuseKey = false
    @State private var serverFirst = false
    @State private var originalServerFirst = false
    @State private var usage: UInt32?

    private var paired: Bool { store.status?.mode == .server }
    private var translation: Bool { role == .translation }
    private var newKey: String? { key.mobileTrimmed.isEmpty ? nil : key.mobileTrimmed }
    private var usingStoredKey: Bool { savedKey && !removeKey && newKey == nil }

    var body: some View {
        VStack(spacing: 0) {
            if let draft = Binding($draft) {
                MobileRulesList(kind: translation ? .translation : .summary) {
                    outputFields(draft)
                } after: {
                    providerSection(draft)
                    dailyLimit(draft)
                }
            } else {
                List {
                    MobileRequestFeedback(request: request)
                    Button("Try Again", action: load)
                }
                .listStyle(.insetGrouped)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let problem = draft?.problem ?? request.problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.danger)
                }
                HStack {
                    if !pushed { Button("Close") { dismiss() }.paneAction() }
                    Spacer()
                    if let draft {
                        let needsConsent = usingStoredKey && draft.provider != nil && !draft.sameServer && !reuseKey
                        Button("Save") { save(draft) }.paneAction(prominent: true)
                            .disabled(draft.problem != nil || draft.localEnabled && (needsConsent || (newKey != nil && draft.provider == nil)))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .listSectionSpacing(12)
        .scrollDismissesKeyboard(.interactively)
        .disabled(request.working != nil)
        .interactiveDismissDisabled(request.working != nil)
        .navigationBarBackButtonHidden(pushed && request.working != nil)
        .onAppear(perform: load)
        .onDisappear { key = "" }
    }

    private func outputFields(_ draft: Binding<MobileAIDraft>) -> some View {
        Section("Output") {
            if translation {
                Picker("Translation Layout", selection: $layout) {
                    Text("Bilingual").tag(ReadingLanguage.bilingual.rawValue)
                    Text("Translation Only").tag(ReadingLanguage.translation.rawValue)
                }
                .pickerStyle(.menu)
            }
            Picker(translation ? "Translate Into" : "Summary Language", selection: draft.languageChoice) {
                ForEach(AiLanguagePreset.common, id: \.self) { Text($0).tag($0) }
                Text("Other…").tag(AiLanguagePreset.otherValue)
            }
            .pickerStyle(.menu)
            if draft.wrappedValue.languageChoice == AiLanguagePreset.otherValue {
                TextField("Custom language", text: draft.customLanguage)
            }
            if translation {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Glossary")
                    TextField("term = translation, one per line", text: draft.glossary, axis: .vertical)
                        .font(.subheadline).lineLimit(1...6)
                }
            }
            Toggle(translation ? "Sync Translations" : "Sync Summaries", isOn: draft.syncResults)
        }
    }

    private func providerSection(_ draft: Binding<MobileAIDraft>) -> some View {
        let values = draft.wrappedValue
        return Section {
            Toggle("Enable Local Provider", isOn: draft.localEnabled)
            if values.localEnabled {
                if paired {
                    Picker("Prefer", selection: $serverFirst) {
                        Text("Server").tag(true)
                        Text("Local").tag(false)
                    }.pickerStyle(.menu)
                }
                Picker("Protocol", selection: draft.api) {
                    Text("Automatic").tag(AiProtocolView.auto)
                    Text("OpenAI Compatible").tag(AiProtocolView.openAi)
                    Text("Gemini Native").tag(AiProtocolView.gemini)
                }.pickerStyle(.menu)
                TextField("API URL", text: draft.baseURL)
                    .keyboardType(.URL).textContentType(.URL)
                    .onChange(of: values.baseURL) { reuseKey = false }
                TextField("Model ID", text: draft.model)
                keyFields(values)
                Stepper("Concurrent requests · \(values.concurrency)", value: draft.concurrency,
                        in: 1...max(1, store.engine?.maxAiConcurrency() ?? 1))
                Button("Test Provider") { test(values) }
                    .disabled(values.problem != nil || values.provider == nil
                              || (newKey == nil && (!usingStoredKey || !values.sameServer)))
                if request.problem == nil { MobileRequestFeedback(request: request) }
            }
        } header: {
            Text("Local Provider")
        } footer: {
            if values.localEnabled {
                Text("Keys stay in this device’s keychain. Testing sends one sample per concurrent request and may incur charges.")
            } else if paired {
                Text("Using your Eddy Server for saved articles. Live web pages require enabling a local provider or saving the page first.")
            } else {
                Text("Turn on to configure your own API provider on this device, or pair an Eddy Server in Accounts & Sync.")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    @ViewBuilder private func keyFields(_ values: MobileAIDraft) -> some View {
        if !removeKey {
            SecureField(savedKey ? "API Key saved · Enter to replace" : "API Key", text: $key)
                .privacySensitive()
        }
        if savedKey {
            if usingStoredKey && values.provider != nil && !values.sameServer {
                Toggle("Use saved key with the new server", isOn: $reuseKey)
                if reuseKey { Text("Save the new server before testing with the saved key.").mobileHint() }
            }
            Button(removeKey ? "Keep Saved Key" : "Remove Key on Save") {
                key = ""
                removeKey.toggle()
            }
            .foregroundStyle(removeKey ? Theme.accent : Theme.danger)
        }
    }

    private func dailyLimit(_ draft: Binding<MobileAIDraft>) -> some View {
        let values = draft.wrappedValue
        return Section {
            Toggle("Daily Limit", isOn: draft.dailyLimitEnabled)
            if values.dailyLimitEnabled {
                Stepper("Requests per day · \(values.dailyLimitValue)", value: draft.dailyLimitValue,
                        in: 0...2000, step: 25)
                Text("Used today: \(usage.map { $0.formatted() } ?? "Unavailable")").font(.caption)
                    .foregroundStyle(Theme.text2)
                    .onAppear { usage = try? store.engine?.aiRoleUsageToday(role: role) }
            }
        } footer: {
            Text("Limits automatic background requests on this device. Manual requests are never limited.")
        }
    }

    private func load() {
        guard draft == nil, let engine = store.engine else { return }
        do {
            let snapshot = try engine.aiSettingsSnapshot()
            draft = MobileAIDraft(role: role, settings: snapshot.settings)
            serverFirst = engine.serverFirst(role: role)
            originalServerFirst = serverFirst
            savedKey = translation ? snapshot.hasTranslationKey : snapshot.hasSummaryKey
            request.problem = nil
        } catch {
            request.problem = "Couldn’t load AI settings."
        }
    }

    private func save(_ draft: MobileAIDraft) {
        guard let engine = store.engine else { return }
        do {
            try draft.commit(to: engine, removeKey: removeKey, newKey: newKey, reuseKey: reuseKey)
            if draft.localEnabled, paired, serverFirst != originalServerFirst {
                try engine.setServerFirst(role: role, enabled: serverFirst)
            }
            key = ""
            changed()
            dismiss()
        } catch {
            request.problem = "Couldn’t save AI settings or update the API key. Unlock this device and check the URL and model."
        }
    }

    private func test(_ draft: MobileAIDraft) {
        guard let provider = draft.provider else { return }
        let failure = "Test failed. Check the URL, protocol, model and API key."
        request.run("Testing provider…", failure: failure) {
            guard let engine = store.engine else { throw CancellationError() }
            let result = try await engine.testProviderConnection(role: role, provider: provider, key: newKey,
                                                                language: draft.language.mobileTrimmed,
                                                                shareTranslationKey: false)
            // Upstream error text can include the full request or credentials.
            if result.passed == result.total && result.error == nil {
                usage = try? engine.aiRoleUsageToday(role: role)
                request.notice = "\(result.passed) of \(result.total) passed in \(result.elapsedMs) ms."
            } else {
                request.problem = "\(result.passed) of \(result.total) passed. \(failure)"
            }
        }
    }
}
