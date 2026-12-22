import Foundation
import WebKit

#if os(iOS)
@MainActor
public enum BrowserStorage {
    private static let key = "browser.allowedHosts"
    public static let data = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "BA67B065-A440-4F7B-B7AE-701BF9570F11")!)

    public static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return UserDefaults.standard.stringArray(forKey: key)?.contains(host) == true
    }

    public static func toggle(_ url: URL) {
        guard url.scheme == "https", let host = url.host?.lowercased() else { return }
        var hosts = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if !hosts.insert(host).inserted { hosts.remove(host) }
        UserDefaults.standard.set(Array(hosts), forKey: key)
    }

    public static func clear() async {
        UserDefaults.standard.removeObject(forKey: key)
        await data.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    static func captureStore(for url: URL) async -> (WKWebsiteDataStore, Bool) {
        let isolated = WKWebsiteDataStore.nonPersistent()
        guard allowed(url), let host = url.host?.lowercased() else { return (isolated, false) }
        for cookie in await data.httpCookieStore.allCookies() {
            let domain = cookie.domain.lowercased()
            guard host == domain || domain.hasPrefix(".") &&
                (host == domain.dropFirst() || host.hasSuffix(domain)) else { continue }
            // Scope parent-domain cookies to the authorized origin.
            guard var props = cookie.properties else { continue }
            props[.domain] = host
            props[.secure] = "TRUE"
            if let scoped = HTTPCookie(properties: props) {
                await isolated.httpCookieStore.setCookie(scoped)
            }
        }
        return (isolated, true)
    }
}
#endif

/// Renders pages in an offscreen WKWebView for the `webview` fetch strategy.
/// On iOS only explicitly authorized sites can reuse browser cookies.
public final class WebViewRenderer: NSObject, WebPageRenderer, @unchecked Sendable {
    private let timeout: TimeInterval
    private let settleDelay: TimeInterval

    public init(timeout: TimeInterval = 30, settleDelay: TimeInterval = 1.5) {
        self.timeout = timeout
        self.settleDelay = settleDelay
    }

    public func render(url: String) async -> RenderedPage? {
        guard let target = URL(string: url) else { return nil }
        return await MainActor.run { RenderJob(timeout: timeout, settleDelay: settleDelay) }.run(target)
    }
}

@MainActor
private final class RenderJob: NSObject, WKNavigationDelegate {
    private let timeout: TimeInterval
    private let settleDelay: TimeInterval
    private var webView: WKWebView?
    private var authenticated = false
    private var continuation: CheckedContinuation<RenderedPage?, Never>?
    private var pollTask: Task<Void, Never>?

    init(timeout: TimeInterval, settleDelay: TimeInterval) {
        self.timeout = timeout
        self.settleDelay = settleDelay
    }

    #if os(macOS)
    private func checkSession(_ data: WKWebsiteDataStore, url: URL?) async {
        guard !authenticated, let host = url?.host?.lowercased() else { return }
        let cookies = await data.httpCookieStore.allCookies()
        if cookies.contains(where: { cookie in
            let domain = cookie.domain.lowercased()
            return host == domain || domain.hasPrefix(".") &&
                (host == domain.dropFirst() || host.hasSuffix(domain))
        }) {
            authenticated = true
        }
    }
    #endif

    func run(_ url: URL) async -> RenderedPage? {
        #if os(iOS)
        let (data, authorized) = await BrowserStorage.captureStore(for: url)
        authenticated = authorized
        #else
        let data = WKWebsiteDataStore.default()
        await checkSession(data, url: url)
        #endif
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let config = WKWebViewConfiguration()
            config.websiteDataStore = data
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 2000), configuration: config)
            view.navigationDelegate = self
            webView = view
            view.load(URLRequest(url: url, timeoutInterval: timeout))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(nil) }
        }
    }

    private func finish(_ html: String?) {
        pollTask?.cancel()
        pollTask = nil
        guard let continuation else { return }
        self.continuation = nil
        webView?.stopLoading()
        webView = nil
        continuation.resume(returning: html.map { RenderedPage(html: $0, authenticated: authenticated) })
    }

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        Task { @MainActor in
            // A JS redirect started a newer navigation; wait for that one to finish.
            pollTask?.cancel()
            pollTask = nil
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [self, webView] in
            pollTask?.cancel()
            pollTask = Task { @MainActor [weak self, weak webView] in
                // Bot checks ("Checking your browser…") and guest/ad redirects
                // resolve themselves after a moment and navigate on; keep
                // waiting until the real page is there or time runs out.
                for _ in 0..<12 {
                    guard let self, let webView, !Task.isCancelled, self.continuation != nil else { return }
                    try? await Task.sleep(for: .seconds(self.settleDelay))
                    guard !Task.isCancelled, self.continuation != nil else { return }
                    if webView.isLoading { continue }
                    #if os(macOS)
                    await self.checkSession(webView.configuration.websiteDataStore, url: webView.url)
                    #endif
                    guard !Task.isCancelled, self.continuation != nil else { return }
                    let script = self.authenticated ? Self.visiblePage : "'<!doctype html>\\n' + document.documentElement.outerHTML"
                    let html = try? await webView.evaluateJavaScript(script) as? String
                    guard !Task.isCancelled, self.continuation != nil else { return }
                    if let html, !Self.looksLikeChallenge(html) {
                        self.finish(html)
                        return
                    }
                }
                self?.finish(nil)
            }
        }
    }

    // Rust enforces the allowlist. Only the live DOM knows which elements
    // are hidden by an external stylesheet. Never change the running page.
    private static let visiblePage = """
        (() => {
            const root = document.documentElement;
            const clone = root.cloneNode(true);
            const source = root.querySelectorAll("*");
            const copy = clone.querySelectorAll("*");
            for (let i = source.length - 1; i >= 0; --i) {
                if (!document.body.contains(source[i])) continue;
                const style = getComputedStyle(source[i]);
                if (style.display === "none" || style.visibility !== "visible" ||
                    style.contentVisibility === "hidden" || style.opacity === "0") copy[i].remove();
            }
            return clone.outerHTML;
        })()
        """

    private static func looksLikeChallenge(_ html: String) -> Bool {
        [
            "Checking your browser",
            "Just a moment...",
            "challenge-platform",
            "cf-browser-verification",
            "captcha-delivery.com",
            "name=\"js_challenge\"",
            "访客不能直接访问",
            "加载中 请稍候",
            "adpage_insert",
        ].contains { html.contains($0) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in finish(nil) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        Task { @MainActor in finish(nil) }
    }
}

/// Watches the capture spool directory and calls `onChange` when the browser
/// host drops a new page.
public final class SpoolWatcher: @unchecked Sendable {
    private var source: DispatchSourceFileSystemObject?

    public init?(path: String, onChange: @escaping @Sendable () -> Void) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    deinit { source?.cancel() }
}
