import EddyKit
import SwiftUI
import WebKit

struct BrowserLink: Identifiable {
    let url: URL
    let id = UUID()

    init?(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
        self.url = url
    }
}

@MainActor @Observable
final class BrowserPage: NSObject, WKNavigationDelegate {
    let view: WKWebView
    let engine: EddyEngine
    var url: URL
    var reader = false
    var shared = false
    var busy = true
    var summary: SummaryView?
    var summarizing = false
    var message: String?
    var needsSetup: MobileAIPage?
    var language = ReadingLanguage.original
    private var revision = 0
    @ObservationIgnored private var location: NSKeyValueObservation?
    @ObservationIgnored lazy var translator = WebTranslator(model: self, key: UUID().uuidString)

    init(url: URL, engine: EddyEngine) {
        self.url = url
        self.engine = engine
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = BrowserStorage.data
        configuration.userContentController.addUserScript(WebTranslator.script)
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        translator.webView = view
        view.navigationDelegate = self
        location = view.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let url = change.newValue ?? nil, BrowserLink(url) != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, url != self.url else { return }
                self.resetPage()
                self.url = url
                self.shared = BrowserStorage.allowed(url)
            }
        }
    }

    func open() {
        guard view.url == nil, !view.isLoading else { return }
        view.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, BrowserLink(url) != nil else {
            decisionHandler(action.targetFrame?.isMainFrame == false ? .allow : .cancel)
            return
        }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated { webView.load(action.request) }
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        resetPage()
        busy = true
    }

    func resetPage() {
        revision += 1
        needsSetup = nil
        summary = nil
        summarizing = false
        message = nil
        language = .original
        reader = false
        translator.pageLoaded()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        url = webView.url ?? url
        shared = BrowserStorage.allowed(url)
        busy = false
        translator.pageLoaded()
        // Pages restored by WebKit may still have the reader stylesheet.
        view.evaluateJavaScript("document.getElementById('eddy-reader-style')?.remove()")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        busy = false
        message = "Page unavailable. Try reloading or open in Safari."
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func toggleReader() {
        reader.toggle()
        view.evaluateJavaScript("""
        (() => {
          const old = document.getElementById('eddy-reader-style');
          if (old) { old.remove(); return; }
          const main = document.querySelector('article') || document.querySelector('main') || document.body;
          const path = [];
          for (let n = main; n && n !== document.body; n = n.parentElement) {
            n.classList.add('eddy-reader-path');
            path.push(n);
          }
          const s = document.createElement('style');
          s.id = 'eddy-reader-style';
          s.textContent = 'body,body *{background:#fff!important;color:#202020!important;float:none!important;position:static!important;max-width:100%!important}body{max-width:40em!important;margin:auto!important;padding:16px!important}p,li{font:19px/1.65 Georgia,serif!important}nav,aside,footer,form,iframe,[role=banner],*:has(>.eddy-reader-path)>:not(.eddy-reader-path){display:none!important} a{color:#165999!important}img{height:auto!important}';
          document.head.appendChild(s);
        })()
        """)
    }

    func configured(_ role: AiRoleView) -> Bool {
        let settings = try? engine.aiSettings()
        needsSetup = nil
        message = nil
        if engine.hasAiRoleKey(role: role),
           role == .translation ? settings?.translationProvider != nil : settings?.summaryProvider != nil { return true }
        message = "Set up Local for live pages, or save the URL and use Server on the synced library copy."
        needsSetup = MobileAIPage(id: role)
        return false
    }

    func translate(_ mode: ReadingLanguage, force: Bool = false) {
        guard mode == .original || configured(.translation) else { return }
        language = mode
        if mode != .original { UserDefaults.standard.set(mode.rawValue, forKey: "reader.translationMode") }
        if force { translator.retry(mode) } else { translator.show(mode) }
    }
    func cancelTranslation(_ key: String) { engine.cancelTranslation(itemId: key) }
    func translateText(_ key: String, _ segments: [SegmentView],
                       onBatch: @escaping @MainActor @Sendable ([String: String]) -> Void) async throws -> [String: String] {
        try await engine.translateText(key: key, segments: segments, listener: ReadingBatches(onBatch))
    }
    func report(_ error: Error) { message = "Local translation stopped. Check your provider or connection." }

    func summarize() async {
        guard !summarizing, configured(.summary) else { return }
        let token = revision
        summarizing = true
        defer { if token == revision { summarizing = false } }
        do {
            let script = """
            (() => {const root = document.documentElement.cloneNode(true);
            root.querySelectorAll('script,style,form,input,textarea,[contenteditable],.eddy-tr').forEach(n => n.remove());
            return root.outerHTML;})()
            """
            guard let html = try await view.evaluateJavaScript(script) as? String, token == revision else { return }
            let result = try await engine.summarizePage(url: url.absoluteString, html: html)
            if token == revision { summary = result }
        } catch { if token == revision { message = "Local summary failed." } }
    }
}

private struct BrowserCanvas: UIViewRepresentable {
    let page: BrowserPage
    func makeUIView(context: Context) -> WKWebView { page.view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct InAppBrowser: View {
    @Environment(MobileModel.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reader.translationMode") private var preferred = "Bilingual"
    @State private var page: BrowserPage
    @State private var clear = false
    @State private var setup: MobileAIPage?
    @State private var saving = false
    init(url: URL, engine: EddyEngine) { _page = State(initialValue: BrowserPage(url: url, engine: engine)) }

    private var mode: ReadingLanguage { preferred == "Translation" ? .translation : .bilingual }
    private func back() {
        if page.view.canGoBack { page.view.goBack() }
        else { dismiss() }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button("Back", systemImage: "chevron.backward", action: back).paneButton()
                Text(page.url.host ?? "Website").font(.caption).lineLimit(1)
                Spacer()
                if page.busy || page.summarizing || saving { ProgressView() }
                Button("Reader", systemImage: page.reader ? "globe" : "text.page", action: page.toggleReader)
                    .paneButton().disabled(page.busy)
                Button("Translate", systemImage: page.translator.translating ? "stop.circle" : "translate") {
                    if page.translator.translating { page.translator.cancel() }
                    else { page.translate(page.language == .original || page.translator.stopped ? mode : .original) }
                }.paneButton().disabled(page.busy)
                .contextMenu {
                    ForEach(ReadingLanguage.allCases, id: \.self) { choice in
                        Button(choice.rawValue) { page.translate(choice) }
                    }
                    Button("Retranslate") { page.translate(mode, force: true) }
                }
                menu
                Button("Close", systemImage: "xmark") { dismiss() }.paneButton()
            }.labelStyle(.iconOnly)
            if let message = page.message {
                HStack {
                    Text(message).font(.footnote)
                    if let config = page.needsSetup { Button("Settings") { setup = config } }
                    Button("Dismiss", systemImage: "xmark") { page.message = nil }.labelStyle(.iconOnly)
                }.padding(10)
            }
            if let summary = page.summary {
                ScrollView {
                    Text(summary.tldr).bold()
                    ForEach(summary.points.indices, id: \.self) { Text(summary.points[$0]) }
                    Button("Hide Summary") { page.summary = nil }
                }.frame(maxHeight: 180)
            }
            BrowserCanvas(page: page)
                .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { drag in
                    if drag.startLocation.x < 30, drag.translation.width > 70,
                       drag.translation.width > abs(drag.translation.height) * 2 { back() }
                })
        }
        .onAppear { page.open() }
        .onDisappear { page.translator.cancel() }
        .sheet(item: $setup) { $0 }
        .confirmationDialog("Clear all website data and local capture permissions?", isPresented: $clear) {
            Button("Clear Website Data", role: .destructive) {
                Task { await BrowserStorage.clear(); dismiss() }
            }
        }
    }

    private var menu: some View {
        Menu {
            Button("Summarize", systemImage: "sparkles") { Task { await page.summarize() } }.disabled(page.busy)
            Button("Save URL to Library", systemImage: "bookmark") {
                let url = page.url
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        _ = try await page.engine.saveUrl(url: url.absoluteString)
                        store.changed()
                        page.message = "Saved to Library."
                    } catch { page.message = "Could not save the URL." }
                }
            }.disabled(saving || page.busy)
            Button("Reload", systemImage: "arrow.clockwise") { page.view.reload() }
            Button("Open in Safari", systemImage: "safari") { UIApplication.shared.open(page.url) }
            Divider()
            Toggle("Allow local capture to use login for \(page.url.host ?? "site")", isOn: Binding(
                get: { page.shared }, set: { _ in
                    BrowserStorage.toggle(page.url)
                    page.shared = BrowserStorage.allowed(page.url)
                })).disabled(page.url.scheme != "https" || page.busy)
            Button("Clear Website Data", role: .destructive) { clear = true }
        } label: { Label("More", systemImage: "ellipsis") }.paneButton()
    }
}
