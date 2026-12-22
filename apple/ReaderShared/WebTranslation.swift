import EddyKit
import Observation
import WebKit

#if os(iOS)
typealias PageHost = BrowserPage
typealias ReadingMode = ReadingLanguage
#else
typealias PageHost = AppModel
#endif

/// Translates a web page where it stands, the way the reflowed reader shows
/// a translation: each paragraph followed by its translation, or replaced
/// by it. The page's paragraphs are found by a script in the page, sent to
/// the engine in batches starting from the one on screen, and written back
/// as they arrive. Nothing is stored or synced: the text is the page's,
/// and goes with it when the page does.
@Observable
@MainActor
final class WebTranslator {
    private(set) var translating = false
    /// Stopped part-way, by a cancel or an error; `show` continues it.
    private(set) var stopped = false
    @ObservationIgnored weak var webView: WKWebView?

    @ObservationIgnored private weak var model: PageHost?
    @ObservationIgnored private let key: String
    @ObservationIgnored private var mode: ReadingMode = .original
    /// Segments of the current page already translated.
    @ObservationIgnored private var done: Set<String> = []
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var page: Page?

    /// A navigation, including a same-URL reload, gets a new token. WebKit
    /// may change documents between submitting a script and executing it.
    private struct Page {
        weak var view: WKWebView?
        let url: URL?
        let token = UUID().uuidString

        func script(_ call: String) -> String {
            "window.__eddy?.matches('\(token)') && window.__eddy.\(call)"
        }
    }

    private func isCurrent(_ page: Page, _ generation: Int) -> Bool {
        guard self.generation == generation, let webView else { return false }
        return webView === page.view && webView.url == page.url && self.page?.token == page.token
    }

    #if os(macOS)
    convenience init(model: AppModel, itemID: String) {
        self.init(model: model, key: "web:\(itemID)")
    }

    #endif

    /// `key` names the run for cancelling; any page has one.
    init(model: PageHost, key: String) {
        self.model = model
        self.key = key
    }

    /// Shows the page in `mode`: original hides the translations and stops
    /// translating; the others show what is translated and translate the
    /// rest.
    func show(_ mode: ReadingMode) {
        self.mode = mode
        if mode == .original {
            cancel()
        } else if !translating {
            start()
        }
        if let page { setPageMode(page, generation: generation) }
    }

    /// Invalidate pending collection and batches immediately. A history
    /// change can reuse the document without a subsequent didFinish.
    func pageWillNavigate(clearDOM: Bool = true) {
        generation += 1
        if translating { model?.cancelTranslation(key) }
        translating = false
        stopped = false
        done = []
        mode = .original
        page = nil
        guard clearDOM, let webView else { return }
        let page = Page(view: webView, url: webView.url)
        self.page = page
        // Submit synchronously so a prompt manual translation follows cleanup.
        webView.evaluateJavaScript("window.__eddy?.navigate('\(page.token)')", in: nil, in: Self.world)
    }

    /// A newly loaded or restored document always starts in the original.
    func pageLoaded() {
        pageWillNavigate()
    }

    /// URL observation also sees same-document history changes.
    func pageURLChanged() {
        if webView?.url != page?.url { pageWillNavigate() }
    }

    /// Stops after the batch in flight; what is translated stays shown.
    func cancel() {
        guard translating else { return }
        generation += 1
        model?.cancelTranslation(key)
        translating = false
        stopped = true
    }

    /// Removes injected translations on the page and translates from scratch.
    func retry(_ mode: ReadingMode) {
        guard mode != .original else { return }
        self.mode = mode
        cancel()
        start(reset: true)
    }

    private func start(reset: Bool = false) {
        guard let page, let webView, let model, isCurrent(page, generation) else { return }
        generation += 1
        let generation = generation
        translating = true
        stopped = false
        let previous = run
        run = Task { [self] in
            await previous?.value
            guard isCurrent(page, generation) else { return }
            if reset {
                done = []
                _ = try? await webView.evaluateJavaScript(page.script("reset()"), in: nil, contentWorld: Self.world)
                guard isCurrent(page, generation) else { return }
                setPageMode(page, generation: generation)
            }
            // Paragraphs the page added while the first ones were being
            // translated (a script filling in the article) get a second
            // pass; it stops when a pass finds nothing new.
            for _ in 0..<3 {
                let collected = await collect(from: webView, page: page, generation: generation)
                guard isCurrent(page, generation) else { return }
                let segments = collected.filter { !done.contains($0.id) }
                guard !segments.isEmpty else { break }
                do {
                    let all = try await model.translateText(key, segments) { [weak self] batch in
                        self?.write(batch, page: page, generation: generation)
                    }
                    // Not every batch reaches the page when the run is
                    // cancelled mid-way; the translation keeps what did.
                    guard isCurrent(page, generation) else { return }
                    write(all, page: page, generation: generation)
                    if all.count < segments.count {
                        translating = false
                        stopped = true
                        return
                    }
                } catch {
                    guard isCurrent(page, generation) else { return }
                    model.report(error)
                    translating = false
                    stopped = true
                    return
                }
            }
            translating = false
        }
    }

    private func collect(from webView: WKWebView, page: Page, generation: Int) async -> [SegmentView] {
        let result = try? await webView.evaluateJavaScript(page.script("collect()"), in: nil, contentWorld: Self.world)
        guard isCurrent(page, generation), let list = result as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let id = entry["id"] as? String, let text = entry["text"] as? String else { return nil }
            return SegmentView(id: id, text: text)
        }
    }

    private func write(_ batch: [String: String], page: Page, generation: Int) {
        guard isCurrent(page, generation), let webView, !batch.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: batch),
              let json = String(data: data, encoding: .utf8) else { return }
        done.formUnion(batch.keys)
        webView.evaluateJavaScript(page.script("apply(\(json))"), in: nil, in: Self.world)
    }

    private func setPageMode(_ page: Page, generation: Int) {
        guard isCurrent(page, generation), let webView else { return }
        let name = switch mode {
        case .original: "off"
        case .bilingual: "bilingual"
        case .translation: "only"
        }
        webView.evaluateJavaScript(page.script("mode('\(name)')"), in: nil, in: Self.world)
    }

    /// Runs in every page: finds the paragraphs, writes translations in,
    /// switches how they show. Injected at the end of the document.
    private static let world = WKContentWorld.world(name: "dev.eddy.web-translation")
    static let script = WKUserScript(source: pageScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world)

    private static let pageScript = #"""
    (function () {
      let token, href;
      const BLOCK_SEL = 'p, div, section, article, main, header, footer, aside, nav, address, center, ul, ol, li, dl, dd, dt, table, thead, tbody, tfoot, tr, td, th, blockquote, pre, h1, h2, h3, h4, h5, h6, figure, figcaption, form, fieldset, details, summary, hr';
      const BLOCK_TAGS = new Set(BLOCK_SEL.toUpperCase().split(', '));
      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'CODE', 'PRE', 'KBD', 'SAMP', 'TEXTAREA', 'INPUT', 'BUTTON', 'SELECT', 'OPTION', 'LABEL', 'NAV', 'SVG', 'MATH', 'IFRAME', 'VIDEO', 'AUDIO', 'CANVAS', 'OBJECT', 'EMBED', 'TIME']);
      const CONTROL_ROLES = new Set(['button', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'tab', 'option', 'navigation', 'menubar', 'menu', 'toolbar']);
      let next = 0;

      // The translation reads like the reader's: the page's own text,
      // dimmed the way a secondary label is. Alone, it shows in full.
      let style;
      const css = [
        '.eddy-src{display:contents}',
        '.eddy-tr{display:block;margin-top:.35em;opacity:.6}',
        'html.eddy-only [data-eddy-seg]:has(> .eddy-tr) > .eddy-src{display:none}',
        'html.eddy-only .eddy-tr{display:inline;margin:0;opacity:1}',
        'html.eddy-off .eddy-tr{display:none}',
      ].join('\n');

      function skipped(el) {
        if (SKIP.has(el.tagName) || el.classList.contains('eddy-tr')) return true;
        if (el.hidden || el.getAttribute('aria-hidden') === 'true' || el.getAttribute('translate') === 'no') return true;
        if (el.isContentEditable || CONTROL_ROLES.has(el.getAttribute('role') || '')) return true;
        return false;
      }

      // Rows of links and lone link labels are the page's chrome (a
      // comment's "user · 2 hours ago | next", "reply", "login"), not its
      // prose: the model has nothing to translate and often trips on them.
      function chrome(el, text) {
        const links = el.querySelectorAll('a');
        if (!links.length) return false;
        let linked = 0, longest = 0;
        links.forEach(a => {
          const t = a.textContent.replace(/\s+/g, ' ').trim();
          linked += t.length;
          longest = Math.max(longest, t.split(' ').length);
        });
        // A row of short links; a lone short label. A linked headline
        // (several words) stays.
        if (longest >= 4) return false;
        if (links.length >= 2) return linked >= text.length * 0.7;
        return linked >= text.length * 0.9 && text.split(' ').length < 3;
      }

      // A child that is a block, or holds one, ends a paragraph.
      function boundary(node) {
        return node.nodeType === 1 && (BLOCK_TAGS.has(node.tagName) || node.hasAttribute('data-eddy-wrap') ||
          node.classList.contains('eddy-tr') || node.querySelector(BLOCK_SEL) !== null);
      }

      // Walks down to the paragraphs: an element with no blocks inside is
      // one; in an element that holds blocks, each stretch of text and
      // inline elements between them (a comment whose first paragraph is
      // bare text before its <p>s) is wrapped so it can be one too.
      function visit(el, found) {
        if (el.nodeType !== 1 || skipped(el)) return;
        if (el.hasAttribute('data-eddy-seg')) { found.push(el); return; }
        const nodes = Array.from(el.childNodes);
        if (!nodes.some(boundary)) { found.push(el); return; }
        let run = [];
        const flush = () => {
          if (!run.length) return;
          const text = run.map(n => n.textContent).join('').trim();
          if (text.length >= 2) {
            const wrap = document.createElement('span');
            wrap.setAttribute('data-eddy-wrap', '');
            wrap.style.display = 'contents';
            el.insertBefore(wrap, run[0]);
            run.forEach(n => wrap.appendChild(n));
            found.push(wrap);
          }
          run = [];
        };
        for (const node of nodes) {
          if (boundary(node)) { flush(); visit(node, found); } else { run.push(node); }
        }
        flush();
      }

      function textOf(el) {
        return (el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim();
      }

      function worth(text) {
        return text.length >= 2 && /\p{L}/u.test(text);
      }

      function collect() {
        const found = [];
        visit(document.body, found);
        const segments = [];
        for (const el of found) {
          let r = el.getBoundingClientRect();
          if (el.style.display === 'contents') {
            // A wrapper has no box of its own; its contents do.
            const range = document.createRange();
            range.selectNodeContents(el);
            r = range.getBoundingClientRect();
          }
          if (r.width === 0 && r.height === 0) continue;
          const text = textOf(el);
          if (!worth(text) || chrome(el, text)) continue;
          let id = el.getAttribute('data-eddy-seg');
          if (!id) { id = 's' + (next++); el.setAttribute('data-eddy-seg', id); }
          segments.push({ id, text, top: r.top });
        }
        // From the first on screen on down, then the ones above.
        const first = segments.findIndex(s => s.top >= -8);
        const ordered = first > 0 ? segments.slice(first).concat(segments.slice(0, first)) : segments;
        return ordered.map(s => ({ id: s.id, text: s.text }));
      }

      function apply(map) {
        for (const id in map) {
          const el = document.querySelector('[data-eddy-seg="' + id + '"]');
          if (!el || el.querySelector(':scope > .eddy-tr')) continue;
          // Already in the target language: the translation is the source.
          if (String(map[id]).trim() === textOf(el)) continue;
          if (!el.querySelector(':scope > .eddy-src')) {
            const src = document.createElement('span');
            src.className = 'eddy-src';
            while (el.firstChild) src.appendChild(el.firstChild);
            el.appendChild(src);
          }
          const tr = document.createElement('span');
          tr.className = 'eddy-tr';
          tr.textContent = map[id];
          el.appendChild(tr);
        }
      }

      function mode(name) {
        if (!style) {
          if (name === 'off') return;
          style = document.createElement('style');
          style.setAttribute('data-eddy-style', '');
          style.textContent = css;
        }
        if (!style.isConnected) document.documentElement.appendChild(style);
        const c = document.documentElement.classList;
        c.remove('eddy-only', 'eddy-off');
        if (name === 'only') c.add('eddy-only');
        if (name === 'off') c.add('eddy-off');
      }

      function reset() {
        if (!style && !document.querySelector('style[data-eddy-style], [data-eddy-seg], [data-eddy-wrap]')) return;
        document.documentElement.classList.remove('eddy-only', 'eddy-off');
        document.querySelectorAll('.eddy-tr').forEach(el => el.remove());
        document.querySelectorAll('[data-eddy-seg]').forEach(el => el.removeAttribute('data-eddy-seg'));
        // Preserve the source nodes, including handlers and edits made by
        // the site while the translation was visible.
        document.querySelectorAll('.eddy-src, [data-eddy-wrap]').forEach(el => {
          while (el.firstChild) el.before(el.firstChild);
          el.remove();
        });
        document.querySelectorAll('style[data-eddy-style]').forEach(el => el.remove());
        style = null;
        next = 0;
      }

      function navigate(id) {
        reset();
        token = id;
        href = location.href;
      }

      function matches(id) {
        return token === id && href === location.href;
      }

      window.__eddy = { navigate, matches, collect, apply, mode, reset };
    })();
    """#
}
