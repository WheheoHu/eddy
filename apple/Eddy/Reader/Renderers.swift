import EddyKit
import SwiftUI
import WebKit

/// Everything a renderer needs to show one item.
struct RenderContext {
    let item: ItemView
    let document: DocumentView?
    /// The item belongs in the Gallery: its subscription is shown there,
    /// or it is a saved media link.
    var inGallery = false
}

/// A way to present an item. Renderers register here; new content types
/// (EPUB, PDF) add entries without touching the reader.
struct RendererEntry: Identifiable {
    let id: String
    let title: String
    let icon: String
    let supports: (RenderContext) -> Bool
}

enum RendererRegistry {
    /// The item's pictures and videos, played in place: Gallery items and
    /// posts whose link is media.
    static let media = RendererEntry(id: "media", title: "Media", icon: "play.rectangle", supports: { $0.inGallery || $0.item.url.map(isMediaUrl(url:)) == true })
    static let pdf = RendererEntry(id: "pdf", title: "PDF", icon: "doc.richtext", supports: { $0.item.format == .pdf })
    static let article = RendererEntry(id: "article", title: "Reader", icon: "doc.plaintext", supports: { $0.document?.blocks.isEmpty == false })
    static let web = RendererEntry(id: "web", title: "Web Page", icon: "safari", supports: { $0.item.webURL != nil })

    static let all: [RendererEntry] = [media, pdf, article, web]

    static func available(for context: RenderContext) -> [RendererEntry] {
        all.filter { $0.supports(context) }
    }

    /// What an item opens in: a PDF as itself, a Gallery item as its
    /// media, everything else as text.
    static func preferred(for item: ItemView?, inGallery: Bool = false) -> RendererEntry {
        if item?.format == .pdf { return pdf }
        return inGallery ? media : article
    }
}

/// The first web view of a session loads WebKit and starts its helper
/// processes: some 40 ms on the main thread, which fell in the middle of the
/// slide from an article's text to its page. One made at a quiet moment
/// after launch pays that ahead; it is let go when a real one is made.
@MainActor
enum WebWarmUp {
    private static var view: WKWebView?
    private static var done = false

    static func begin() {
        guard !done else { return }
        done = true
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadHTMLString("", baseURL: nil)
        self.view = view
    }

    static func finish() {
        done = true
        view = nil
    }
}

/// The original page, for content the reflowed reader cannot express.
/// A sideways swipe goes back to the reader, so WebKit's own back and
/// forward swipes are off.
struct WebPageView: NSViewRepresentable {
    let url: URL
    var gestures = EdgeGestures()
    var onEscape: (() -> Void)?
    /// Keyboard focus belongs in the page.
    var focused = false
    var onFocus: (() -> Void)?
    /// Pages that style themselves for dark mode follow it; nil inherits
    /// the app's appearance.
    var appearance: NSAppearance?
    let palette: ReaderPalette
    /// Translates the page in place when a translation is asked for.
    var translator: WebTranslator?
    /// Takes the links the user clicks to other pages; nil follows them in
    /// this view.
    var onLink: ((URL) -> Void)?
    /// The address the page is at and its title, as they change.
    var onPage: ((URL?, String?) -> Void)?
    /// Mirror the translator's reset on navigation, including SPA history
    /// changes. The flag says the new page is ready for manual requests.
    var onNavigation: ((_ ready: Bool) -> Void)?

    func makeNSView(context: Context) -> GestureContainer {
        WebWarmUp.finish()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.addUserScript(WebTranslator.script)
        let view = ReaderWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = false
        view.navigationDelegate = view
        view.uiDelegate = view
        view.observePage()
        let container = GestureContainer(content: view)
        view.tracker = container.tracker
        return container
    }

    func updateNSView(_ container: GestureContainer, context: Context) {
        container.tracker.gestures = gestures
        guard let view = container.content as? ReaderWebView else { return }
        view.onEscape = onEscape
        view.onFocus = onFocus
        view.onLink = onLink
        view.onPage = onPage
        translator?.webView = view
        view.translator = translator
        view.onNavigation = onNavigation
        view.wantsFocus = focused
        // Apply the app's appearance and both overscroll colors before
        // the first navigation, including when replacing a Comfort article.
        if view.appearance?.name != appearance?.name { view.appearance = appearance }
        container.gapColor = palette.overscroll
        if view.underPageBackgroundColor != palette.overscroll { view.underPageBackgroundColor = palette.overscroll }
        // Only another item's page is loaded: a page that redirected or
        // rewrote its own address stays, however often the view updates.
        if view.shown != url { view.show(url) }
    }

    static func dismantleNSView(_ container: GestureContainer, coordinator: ()) {
        container.tracker.cancel()
        guard let view = container.content as? ReaderWebView else { return }
        view.onNavigation = nil
        view.onPage = nil
        view.translator = nil
    }
}

final class ReaderWebView: WKWebView, WKNavigationDelegate, WKUIDelegate {
    weak var translator: WebTranslator?
    weak var tracker: EdgeGestureTracker?
    var onEscape: (() -> Void)?
    var onFocus: (() -> Void)?
    var onNavigation: ((_ ready: Bool) -> Void)?
    var onLink: ((URL) -> Void)?
    var onPage: ((URL?, String?) -> Void)?
    /// The address asked for, which the page may have moved on from.
    private(set) var shown: URL?
    private var observations: [NSKeyValueObservation] = []

    func show(_ url: URL) {
        guard url.isWebLink else { return }
        shown = url
        load(URLRequest(url: url))
    }

    var wantsFocus = false {
        didSet { if wantsFocus, !oldValue { claimFocus(self) } }
    }

    func observePage() {
        observations = [
            observe(\.url, options: [.old, .new]) { view, change in
                MainActor.assumeIsolated {
                    if change.oldValue != change.newValue {
                        view.translator?.pageURLChanged()
                        view.onNavigation?(!view.isLoading)
                    }
                    view.onPage?(view.url, view.title)
                }
            },
            observe(\.title) { view, _ in MainActor.assumeIsolated { view.onPage?(view.url, view.title) } },
        ]
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        translator?.pageWillNavigate()
        onNavigation?(false)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        translator?.pageWillNavigate()
        onNavigation?(false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        translator?.pageLoaded()
        onNavigation?(true)
    }

    /// Links in frames, jumps within the page and links that open a new
    /// window (handled below) are followed as WebKit does.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Let WebKit load embedded frames, but never hand off an app
        // scheme or navigate the top-level document to a non-web URL.
        if navigationAction.targetFrame?.isMainFrame == false, navigationAction.navigationType != .linkActivated {
            return decisionHandler(.allow)
        }
        guard let url = navigationAction.request.url, url.isWebLink else { return decisionHandler(.cancel) }
        guard navigationAction.navigationType == .linkActivated,
              navigationAction.targetFrame?.isMainFrame == true, !isSamePage(url)
        else { return decisionHandler(.allow) }
        guard onLink != nil || navigationAction.modifierFlags.contains(.command) else {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        open(url, navigationAction.modifierFlags)
    }

    /// `target="_blank"` links: no second window, the link opens as any
    /// other does.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            open(url, navigationAction.modifierFlags)
        }
        return nil
    }

    private func open(_ url: URL, _ modifiers: NSEvent.ModifierFlags) {
        guard url.isWebLink else { return }
        if let onLink, !modifiers.contains(.command) {
            onLink(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private func isSamePage(_ target: URL) -> Bool {
        guard target.fragment != nil, let current = url else { return false }
        return target.withoutFragment == current.withoutFragment
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { claimFocus(self) }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func scrollWheel(with event: NSEvent) {
        if tracker?.handle(event, in: nil) == true { return }
        super.scrollWheel(with: event)
    }

    /// Esc cancels a swipe, else leaves the page for the column before it.
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if event.keyCode == 53, tracker?.active == true {
            tracker?.cancel()
        } else if event.keyCode == 53, let onEscape {
            onEscape()
        } else if plain, event.specialKey == .leftArrow {
            // Held, Left does what a swipe to the right does here: back to
            // the text the page was reached from.
            tracker?.hold(swipe: .right, key: event.keyCode)
        } else {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        tracker?.release(key: event.keyCode)
        super.keyUp(with: event)
    }
}

extension ItemView {
    var webURL: URL? {
        guard let url, let address = URL(string: url), address.isWebLink else { return nil }
        return address
    }
}

extension URL {
    /// Only web pages may leave the reader for WebKit or the default browser.
    var isWebLink: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = host(percentEncoded: false), !host.isEmpty else { return false }
        return !host.contains(where: { $0.isWhitespace })
    }

    var withoutFragment: URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = nil
        return components.url ?? self
    }
}
