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
    var language: String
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
        language = translation ? settings.targetLanguage : settings.summaryLanguage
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
        if !baseURL.mobileTrimmed.isEmpty && endpoint == nil {
            return "Enter an HTTP or HTTPS URL without credentials, query parameters or a fragment."
        }
        if baseURL.mobileTrimmed.isEmpty != model.mobileTrimmed.isEmpty {
            return "Enter both the API URL and the model, or clear both to disable this provider."
        }
        return language.mobileTrimmed.isEmpty ? "Enter a language." : nil
    }

    func merged(into current: AiSettingsView) -> AiSettingsView {
        let translation = role == .translation
        let initial = MobileAIDraft(role: role, settings: original)
        var latest = MobileAIDraft(role: role, settings: current)
        if api != initial.api { latest.api = api }
        if baseURL != initial.baseURL { latest.baseURL = baseURL }
        if model != initial.model { latest.model = model }
        if concurrency != initial.concurrency { latest.concurrency = concurrency }
        if language != initial.language { latest.language = language.mobileTrimmed }
        if glossary != initial.glossary { latest.glossary = glossary }
        if syncResults != initial.syncResults { latest.syncResults = syncResults }
        return AiSettingsView(
            translationProvider: translation ? latest.provider : current.translationProvider,
            targetLanguage: translation ? latest.language : current.targetLanguage,
            glossary: translation ? latest.glossary : current.glossary,
            syncTranslations: translation ? latest.syncResults : current.syncTranslations,
            translationDailyLimit: current.translationDailyLimit,
            summaryProvider: translation ? current.summaryProvider : latest.provider,
            summaryLanguage: translation ? current.summaryLanguage : latest.language,
            syncSummaries: translation ? current.syncSummaries : latest.syncResults,
            summaryDailyLimit: current.summaryDailyLimit,
            rules: current.rules
        )
    }

    func commit(to engine: EddyEngine, removeKey: Bool, newKey: String?, reuseKey: Bool) throws {
        let current = try engine.aiSettingsSnapshot().settings
        let updated = merged(into: current)
        let target = role == .translation ? updated.translationProvider : updated.summaryProvider
        let action: AiKeyActionView
        if removeKey {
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
    let engine: EddyEngine
    let role: AiRoleView
    var pushed = false
    let changed: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var request = MobileSheetRequest()
    @State private var draft: MobileAIDraft?
    @State private var savedKey = false
    @State private var key = ""
    @State private var removeKey = false
    @State private var reuseKey = false

    private var translation: Bool { role == .translation }
    private var newKey: String? { key.mobileTrimmed.isEmpty ? nil : key.mobileTrimmed }
    private var usingStoredKey: Bool { savedKey && !removeKey && newKey == nil }

    var body: some View {
        MobileActionPage(title: translation ? "Translation" : "Summaries", request: request, pushed: pushed) {
            if let draft = Binding($draft) {
                ExecutionPreferences(engine: engine, role: role)
                Divider()
                providerFields(draft)
                Divider()
                outputFields(draft)
            }
        } controls: {
            if let draft {
                let requiresConsent = usingStoredKey && draft.provider != nil && !draft.sameServer && !reuseKey
                Button("Test") { test(draft) }.paneAction()
                    .disabled(draft.problem != nil || draft.provider == nil || requiresConsent
                              || (newKey == nil && (!usingStoredKey || !draft.sameServer)))
                Button("Save") { save(draft) }.paneAction(prominent: true)
                    .disabled(draft.problem != nil || requiresConsent || (newKey != nil && draft.provider == nil))
            } else {
                Button("Try Again", action: load).paneAction()
            }
        }
        .onAppear(perform: load)
        .onDisappear { key = "" }
    }

    private func providerFields(_ draft: Binding<MobileAIDraft>) -> some View {
        let values = draft.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Protocol") {
                Picker("Protocol", selection: draft.api) {
                    Text("Automatic").tag(AiProtocolView.auto)
                    Text("OpenAI Compatible").tag(AiProtocolView.openAi)
                    Text("Gemini Native").tag(AiProtocolView.gemini)
                }.labelsHidden().pickerStyle(.menu)
            }
            TextField("API URL", text: draft.baseURL)
                .keyboardType(.URL).textContentType(.URL).mobileInput()
                .onChange(of: values.baseURL) { reuseKey = false }
            TextField("Model ID", text: draft.model).mobileInput()
            if let problem = values.problem {
                Text(problem).mobileHint().foregroundStyle(Theme.danger)
            }
            if !removeKey {
                SecureField(savedKey ? "API key saved · Enter to replace" : "API key", text: $key)
                    .privacySensitive().mobileInput()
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
                .font(.subheadline.weight(.medium))
                .foregroundStyle(removeKey ? Theme.accent : Theme.danger)
            }
            Text("API keys stay in this device’s keychain. Provider settings stay on this device.")
                .mobileHint()
            Stepper("Concurrent requests · \(values.concurrency)", value: draft.concurrency,
                    in: 1...engine.maxAiConcurrency())
            Text("Test sends one sample per concurrent request. Your provider may charge for them.").mobileHint()
        }
    }

    private func outputFields(_ draft: Binding<MobileAIDraft>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(translation ? "Translate into" : "Summarize in").font(.headline)
            HStack {
                TextField("Language", text: draft.language).mobileInput()
                Menu {
                    Button("Chinese (Simplified)") { draft.language.wrappedValue = "简体中文" }
                    Button("English") { draft.language.wrappedValue = "English" }
                } label: {
                    Label("Choose Language", systemImage: "globe").labelStyle(.iconOnly)
                }.paneButton()
            }
            if translation {
                Text("Glossary").font(.headline)
                TextField("term = translation, one per line", text: draft.glossary, axis: .vertical)
                    .lineLimit(2...6).mobileInput()
            }
            Toggle(translation ? "Sync translations" : "Sync summaries", isOn: draft.syncResults)
        }
    }

    private func load() {
        guard draft == nil else { return }
        do {
            let snapshot = try engine.aiSettingsSnapshot()
            draft = MobileAIDraft(role: role, settings: snapshot.settings)
            savedKey = translation ? snapshot.hasTranslationKey : snapshot.hasSummaryKey
            request.problem = nil
        } catch {
            request.problem = "Couldn’t load AI settings."
        }
    }

    private func save(_ draft: MobileAIDraft) {
        do {
            try draft.commit(to: engine, removeKey: removeKey, newKey: newKey, reuseKey: reuseKey)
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
            let result = try await engine.testProviderConnection(role: role, provider: provider, key: newKey,
                                                                language: draft.language.mobileTrimmed,
                                                                shareTranslationKey: false)
            // Upstream error text can include the full request or credentials.
            if result.passed == result.total && result.error == nil {
                request.notice = "\(result.passed) of \(result.total) passed in \(result.elapsedMs) ms."
            } else {
                request.problem = "\(result.passed) of \(result.total) passed. \(failure)"
            }
        }
    }
}
