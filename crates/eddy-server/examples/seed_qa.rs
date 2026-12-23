//! Local QA fixture seeder and byte-range static media server for full-stack
//! manual testing across macOS, iOS/iPadOS/Duo, and Web/PWA.
//!
//! Usage:
//!   cargo run --locked -p eddy-server --example seed_qa -- seed <data_dir> <media_base_url> <files_dir>
//!   cargo run --locked -p eddy-server --example seed_qa -- media-serve <media_dir> <bind_addr>

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;

use axum::Router;
use axum::body::Body;
use axum::extract::{Path as AxumPath, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use eddy_core::{
    ChapterLink, Engine, EngineOptions, MediaEgressPolicy, MemoryPlatform, PdfLine, PdfPage,
    PdfReader, PdfRun, PdfText, TextFormat,
};
use eddy_doc::{ConvertOptions, SCHEMA_VERSION, html_to_document};
use eddy_model::{
    ContentOrigin, ContentVersion, Entity, FullTextMode, HlcClock, Item, ItemKind, Op, Source,
    SourceKind, fields, ids, now_ms,
};
use eddy_store::Store;
use serde_json::json;

const QA_ACCOUNT: &str = "qa-local-seed";

struct SeedCtx {
    store: Store,
    clock: HlcClock,
}

impl SeedCtx {
    fn open(dir: &Path) -> Result<Self, String> {
        let store = Store::open(dir).map_err(|e| e.to_string())?;
        let device_id = store.device_id().map_err(|e| e.to_string())?;
        let clock = HlcClock::new(device_id);
        if let Some(max) = store.max_hlc().map_err(|e| e.to_string())? {
            clock.observe(&max);
        }
        Ok(Self { store, clock })
    }

    fn record(
        &self,
        entity: Entity,
        entity_id: &str,
        field: &str,
        value: serde_json::Value,
    ) -> Result<(), String> {
        let op = Op {
            op_id: ids::new_local_id(),
            hlc: self.clock.now(),
            entity,
            entity_id: entity_id.to_owned(),
            field: field.to_owned(),
            value,
        };
        self.store
            .record_local(&op, false)
            .map_err(|e| e.to_string())
    }

    fn seed_source(
        &self,
        slug: &str,
        title: &str,
        category: &str,
        site_url: &str,
        gallery: bool,
    ) -> Result<String, String> {
        let id = ids::feed_source_id(QA_ACCOUNT, slug);
        let source = Source {
            id: id.clone(),
            account_id: None,
            upstream_id: None,
            kind: SourceKind::Feed,
            title: title.to_owned(),
            category: Some(category.to_owned()),
            site_url: Some(site_url.to_owned()),
            full_text: FullTextMode::Auto,
            truncated: false,
            gallery,
        };
        self.record(
            Entity::Source,
            &id,
            fields::CREATE,
            serde_json::to_value(&source).map_err(|e| e.to_string())?,
        )?;
        if gallery {
            self.record(Entity::Source, &id, fields::GALLERY, json!(true))?;
        }
        Ok(id)
    }

    #[allow(clippy::too_many_arguments)]
    fn seed_feed_item(
        &self,
        slug: &str,
        source_id: &str,
        title: &str,
        author: &str,
        url: &str,
        published_at: i64,
        html: &str,
    ) -> Result<(String, Option<String>), String> {
        let item_id = ids::feed_item_id(QA_ACCOUNT, slug);
        if self
            .store
            .item(&item_id)
            .map_err(|e| e.to_string())?
            .is_some()
        {
            return Ok((item_id, None));
        }

        let doc = html_to_document(
            html,
            &ConvertOptions {
                base_url: Some(url),
                title: Some(title),
            },
        );
        let mid_block = if doc.blocks.len() > 6 {
            Some(doc.blocks[doc.blocks.len() / 2].id.clone())
        } else {
            doc.blocks.first().map(|b| b.id.clone())
        };

        let raw_blob = self
            .store
            .put_blob(html.as_bytes(), "text/html; charset=utf-8", false)
            .map_err(|e| e.to_string())?;
        let doc_bytes = serde_json::to_vec(&doc).map_err(|e| e.to_string())?;
        let doc_blob = self
            .store
            .put_blob(&doc_bytes, "application/json", false)
            .map_err(|e| e.to_string())?;
        let text_len = doc.text_len() as u32;
        let excerpt = doc.excerpt(200);
        let version_hash =
            ids::sha256_hex(format!("{item_id}:feed:{raw_blob}:{SCHEMA_VERSION}").as_bytes());
        let created_at = now_ms();
        let version = ContentVersion {
            hash: version_hash.clone(),
            item_id: item_id.clone(),
            origin: ContentOrigin::Feed,
            source_url: Some(url.to_owned()),
            raw_blob,
            raw_mime: "text/html".into(),
            doc_blob: Some(doc_blob),
            doc_schema: Some(SCHEMA_VERSION),
            text_len,
            created_at,
        };
        let item = Item {
            id: item_id.clone(),
            source_id: Some(source_id.to_owned()),
            account_id: None,
            upstream_id: None,
            kind: ItemKind::Feed,
            url: Some(url.to_owned()),
            title: title.to_owned(),
            author: Some(author.to_owned()),
            published_at,
            added_at: published_at,
            reading_state: eddy_model::ReadingState::Unread,
            read: false,
            starred: false,
            series_id: None,
            chapter_index: None,
            chapter_level: 0,
            current_version: None,
            excerpt: None,
            lang: None,
            text_len: 0,
            progress: 0.0,
            finished: false,
            last_read_at: None,
        };

        self.record(
            Entity::Item,
            &item_id,
            fields::CREATE,
            serde_json::to_value(&item).map_err(|e| e.to_string())?,
        )?;
        self.record(
            Entity::ContentVersion,
            &version_hash,
            fields::CREATE,
            serde_json::to_value(&version).map_err(|e| e.to_string())?,
        )?;
        self.record(Entity::Item, &item_id, fields::VERSION, json!(version_hash))?;
        self.record(
            Entity::Item,
            &item_id,
            "meta",
            json!({
                "excerpt": excerpt,
                "text_len": text_len,
                "lang": detect_lang(title, html),
            }),
        )?;
        Ok((item_id, mid_block))
    }

    fn seed_saved_media(
        &self,
        slug: &str,
        title: &str,
        media_url: &str,
        published_at: i64,
    ) -> Result<String, String> {
        let item_id = ids::feed_item_id(QA_ACCOUNT, slug);
        if self
            .store
            .item(&item_id)
            .map_err(|e| e.to_string())?
            .is_some()
        {
            return Ok(item_id);
        }
        let item = Item {
            id: item_id.clone(),
            source_id: None,
            account_id: None,
            upstream_id: None,
            kind: ItemKind::Saved,
            url: Some(media_url.to_owned()),
            title: title.to_owned(),
            author: Some("QA Media".into()),
            published_at,
            added_at: published_at,
            reading_state: eddy_model::ReadingState::Unread,
            read: false,
            starred: false,
            series_id: None,
            chapter_index: None,
            chapter_level: 0,
            current_version: None,
            excerpt: None,
            lang: Some("en".into()),
            text_len: 0,
            progress: 0.0,
            finished: false,
            last_read_at: None,
        };
        self.record(
            Entity::Item,
            &item_id,
            fields::CREATE,
            serde_json::to_value(&item).map_err(|e| e.to_string())?,
        )?;
        Ok(item_id)
    }
}

fn detect_lang(title: &str, html: &str) -> &'static str {
    let has_cjk = title
        .chars()
        .chain(html.chars().take(400))
        .any(|c| ('\u{4E00}'..='\u{9FFF}').contains(&c));
    if has_cjk { "zh" } else { "en" }
}

/// Provides structured reflow text for the generated fixture PDFs so native
/// PDF viewing AND text-reflow / search / outline work identically on all clients.
struct FixturePdfReader {
    docs: HashMap<String, PdfText>,
}

impl FixturePdfReader {
    fn new() -> Self {
        let mut docs = HashMap::new();
        docs.insert(
            "architecture-paper".into(),
            make_pdf_text(
                "Local-First Sync and TextKit 2 Architecture Notes",
                "Eddy Systems Group",
                8,
                "This technical note explains how hybrid logical clocks, immutable content hashes, \
                 UTF-16 locators, and TextKit 2 layout managers cooperate across macOS, iOS, iPadOS, \
                 and the built-in Web reader without blocking scrolling.",
            ),
        );
        docs.insert(
            "design-deck".into(),
            make_pdf_text(
                "Eddy Visual Layout & Duo Fold Field Deck",
                "Eddy Design QA",
                6,
                "Flat two-tone surfaces, hinge-aligned Duo split panes, landscape gallery overlays, \
                 and bounded formula caches keep reading fluid across compact phones and wide displays.",
            ),
        );
        Self { docs }
    }
}

fn make_pdf_text(title: &str, author: &str, pages: usize, lead: &str) -> PdfText {
    let mut out = Vec::with_capacity(pages);
    for idx in 0..pages {
        let page_no = idx + 1;
        let heading = format!("{page_no}. Section {page_no} — {title}");
        let p1 = format!(
            "Page {page_no} of {pages}. {lead} Every reading locator anchors to a stable block ID \
             and UTF-16 offset so switching between raw PDF pages and reflowed text never clobbers \
             the user's original page position."
        );
        let p2 = format!(
            "Implementation checklist for page {page_no}: verify smooth scrolling, outline jump \
             targets, search snippet highlighting, bilingual translation overlays, and atomic export \
             cancellation without touching any existing destination file."
        );
        let mk_line = |text: String, y: f32, size: f32, bold: bool| PdfLine {
            runs: vec![PdfRun {
                text: text.clone(),
                x: 60.0,
                width: 480.0,
                bold,
                underline: false,
                mono: false,
                space_before: false,
            }],
            text,
            x: 60.0,
            y,
            width: 480.0,
            height: size * 1.25,
            font_size: size,
            bold,
        };
        out.push(PdfPage {
            width: 612.0,
            height: 792.0,
            lines: vec![
                mk_line(heading, 710.0, 18.0, true),
                mk_line(p1, 640.0, 12.0, false),
                mk_line(p2, 560.0, 12.0, false),
            ],
            ..Default::default()
        });
    }
    PdfText {
        title: Some(title.into()),
        author: Some(author.into()),
        pages: out,
    }
}

impl PdfReader for FixturePdfReader {
    fn read(&self, path: &Path) -> Option<PdfText> {
        let bytes = std::fs::read(path).ok()?;
        let text = String::from_utf8_lossy(&bytes);
        if text.contains("Single-page reading check") {
            Some(make_pdf_text(
                "Single-page reading check",
                "Eddy QA",
                1,
                "This PDF finishes on open.",
            ))
        } else if text.contains("Eddy Visual Layout") {
            self.docs.get("design-deck").cloned()
        } else {
            self.docs.get("architecture-paper").cloned()
        }
    }
}

fn long_tech_html(index: usize, base: &str) -> String {
    let img_a = format!("{base}/media/photo-{:02}.png", (index % 16) + 1);
    let img_b = format!("{base}/media/photo-{:02}.png", ((index + 5) % 16) + 1);
    let diagram = format!("{base}/media/diagram-01.svg");
    let link_a = format!("{base}/pages/linked-essay.html");
    let mut html = format!(
        r#"<article>
<p>Episode #{index}: Building predictable, local-first reading pipelines requires deterministic IDs, \
explicit cancellation tokens, and bounded caches. You can also inspect the \
<a href="{link_a}">companion live web essay</a> to verify in-app browser navigation and history gestures.</p>
<figure><img src="{img_a}" width="1200" height="800" alt="Lead architecture visual #{index}"><figcaption>Figure 1: Visual overview for Systems note #{index}.</figcaption></figure>
<h2>1. Hybrid Logical Clocks &amp; Sync Convergence</h2>
<p>Every local edit writes an operation log entry stamped with an HLC before mutating state tables. \
When two devices edit different fields while offline, per-field clocks merge deterministically without \
dropping either update.</p>
<pre><code class="language-rust">pub fn reserve_quota(store: &amp;Store, role: AiRole, limit: u32) -&gt; Result&lt;bool&gt; {{
    let used = store.ai_role_usage_today(role)?;
    if used &gt;= limit {{
        return Ok(false);
    }}
    store.increment_ai_usage(role)?;
    Ok(true)
}}</code></pre>
<h2>2. Layout Stability &amp; Scroll Anchoring</h2>
<blockquote><p>Never rebuild the entire scrolling view hierarchy when an image, formula, or translation batch arrives mid-scroll.</p></blockquote>
<figure><img src="{diagram}" width="960" height="480" alt="Sync dataflow diagram"><figcaption>Figure 2: SVG sync pipeline diagram (verified &amp; sanitized by media proxy).</figcaption></figure>
"#
    );
    for p in 1..=14 {
        html.push_str(&format!(
            "<h3>Section 2.{p}: Throughput and Memory Envelope</h3>\
             <p>Paragraph {p} of article #{index} provides realistic reading length so vertical scroll \
             momentum, TextKit 2 viewport anchoring, progress throttling, and resume-point persistence \
             can be exercised thoroughly on macOS, iPhone, iPad, iPhone Duo, and Web. \
             When switching modes or rotating a foldable display, the visible paragraph stays anchored \
             without jumping back to the top of the document.</p>"
        ));
    }
    html.push_str(&format!(
        r#"<figure><img src="{img_b}" width="1200" height="800" alt="Closing visual #{index}"><figcaption>Figure 3: Closing illustration for note #{index}.</figcaption></figure>
<ul><li>Zero silent API key reuse across provider origins.</li><li>Per-batch automatic AI budget enforcement.</li><li>Atomic staging exports that keep existing files intact on cancel.</li></ul>
</article>"#
    ));
    html
}

fn swift_craft_html(index: usize, base: &str) -> String {
    let img = format!("{base}/media/photo-{:02}.png", ((index + 2) % 16) + 1);
    let link_a = format!("{base}/pages/linked-essay.html");
    let mut html = format!(
        r#"<article>
<p>Swift &amp; Apple Craft #{index}: Practical patterns for TextKit 2, dual-slot Keychain safety, \
and smooth hinge-aligned layouts on foldable screens. Open the <a href="{link_a}">linked reference page</a> \
to test in-app browser handoff without inheriting AI panels.</p>
<figure><img src="{img}" width="900" height="900" alt="Swift craft visual #{index}"><figcaption>Layout geometry specimen #{index}.</figcaption></figure>
<pre><code class="language-swift">@MainActor
func anchorOffset(in textView: UITextView, visibleOrigin: CGPoint) -&gt; Int {{
    guard let pos = textView.closestPosition(to: visibleOrigin) else {{ return 0 }}
    return textView.offset(from: textView.beginningOfDocument, to: pos)
}}</code></pre>"#
    );
    for p in 1..=10 {
        html.push_str(&format!(
            "<p>Design note {p} (issue #{index}): Separating temporary pane occlusion from true article \
             departure ensures swiping back to the feed list on iPhone keeps an active translation alive, \
             while switching to another article stops local token consumption cleanly.</p>"
        ));
    }
    html.push_str("</article>");
    html
}

fn bilingual_essay_html(index: usize, base: &str) -> String {
    let img = format!("{base}/media/photo-{:02}.png", ((index + 7) % 16) + 1);
    let link_a = format!("{base}/pages/linked-essay.html");
    let mut html = format!(
        r#"<article>
<p>双语长文精选 #{index}：本地优先（Local-First）阅读器在离线与多端同步之间的设计取舍。中文与 English 混排时的字距、UTF-16 偏移锚点，以及双语对照译文的视觉层次，都会直接决定长文阅读的舒适度。</p>
<figure><img src="{img}" width="1200" height="800" alt="双语长文配图 #{index}"><figcaption>图 {index}：长文排版与图文混排测试样例。</figcaption></figure>
<h2>一、离线优先与状态收敛</h2>
<p>在高铁、飞机或弱网环境中，读者打开一篇三千字长文并顺手标星、划词或滚动到 60% 进度，所有改动都应先写入本地 SQLite 与操作日志。即使服务端暂时返回 502 或 429，前端离线队列也必须保留队首并按指数退避重试，绝不能静默丢弃用户的阅读记录。</p>
<p>Meanwhile, once connectivity returns, opening a long article on Web leaves it Unread until you scroll. It then appears in Continue Reading on macOS and iOS. See also <a href="{link_a}">the linked demo page</a>.</p>
<h2>二、长文滚动与断点续读</h2>"#
    );
    for p in 1..=14 {
        html.push_str(&format!(
            "<p>第 {p} 段（编号 #{index}）：在三栏与双栏折展视图之间切换时，阅读器应当保持同一个 TextKit 2 文本视图实例不重建，避免出现滚动回跳、选区丢失或重复发起 AI 翻译请求。随着篇幅拉长，您可以流畅地上下快速滑动、测试目录跳转、搜索高亮以及底部收尾时的已读状态收敛。</p>"
        ));
    }
    html.push_str("</article>");
    html
}

fn math_and_table_html(index: usize, base: &str) -> String {
    if index == 1 {
        // Tall 45-row x 7-column benchmark table to test macOS >2400pt table scrolling.
        let mut rows = String::new();
        for r in 1..=45 {
            rows.push_str(&format!(
                "<tr><td>Run-{r:02}</td><td>Dataset-{:02}</td><td>{:.2} ms</td><td>{:.2} ms</td>\
                 <td>{:.1} MiB</td><td>{} tok/s</td><td>{}</td></tr>",
                (r % 9) + 1,
                12.4 + (r as f64) * 0.73,
                28.1 + (r as f64) * 1.42,
                42.0 + (r as f64) * 1.85,
                140 + (r * 7) % 90,
                if r % 5 == 0 {
                    "Verified (Sync OK)"
                } else {
                    "Pass"
                }
            ));
        }
        return format!(
            r#"<article>
<p>This benchmark report includes a <strong>45-row × 7-column</strong> table specifically sized to \
exceed 2,400 pt on macOS so you can scroll smoothly through every row down to <code>Run-45</code> \
and also verify horizontal scrolling on narrow iPhone and Web screens.</p>
<h2>Complete 45-Row Cross-Platform Benchmark Table</h2>
<table>
<thead><tr><th>Run</th><th>Corpus</th><th>P50 Latency</th><th>P99 Latency</th><th>Peak RSS</th><th>Throughput</th><th>Status</th></tr></thead>
<tbody>{rows}</tbody>
</table>
<p>End of benchmark table: if you can read this line right below <code>Run-45</code>, tall-table layout and scrolling are working cleanly.</p>
</article>"#
        );
    }
    if index == 2 {
        // Multi-video article (2 distinct videos in one article) to test clicking the 2nd video.
        let v1 = format!("{base}/media/clip-01.mp4");
        let p1 = format!("{base}/media/clip-01-poster.png");
        let v2 = format!("{base}/media/clip-02.mp4");
        let p2 = format!("{base}/media/clip-02-poster.png");
        return format!(
            r#"<article>
<p>This article embeds <strong>two distinct local H.264 MP4 videos</strong> so you can verify that \
clicking the second video opens Clip #2 directly instead of resetting to Clip #1.</p>
<h2>Clip 1: Motion &amp; Sync Timing Test</h2>
<video controls poster="{p1}" width="960" height="540"><source src="{v1}" type="video/mp4"></video>
<p>Scroll down past the first clip to inspect the second clip below. Both clips are served with full \
HTTP <code>Accept-Ranges: bytes</code> support for native <code>AVPlayer</code> scrubbing.</p>
<h2>Clip 2: Second Video Selection Verification</h2>
<video controls poster="{p2}" width="960" height="540"><source src="{v2}" type="video/mp4"></video>
<p>Verify that tapping or clicking Clip 2 plays Clip 2 with its own audio track and frame counter.</p>
</article>"#
        );
    }
    if index == 3 {
        // Nested forum / discussion thread to test OP filtering & comment indentation.
        return r#"<article>
<div class="post op">
<p><strong>@alice (OP)</strong>: How are you handling offline conflict resolution when a phone and laptop both update reading progress on the same article?</p>
<p>We keep per-field HLC timestamps plus a version hash guard so stale feed previews never mark a newer full-text edition as finished.</p>
</div>
<blockquote class="comment"><p><strong>@bob</strong>: Passing <code>expected_hash</code> into <code>recordProgressVersioned</code> solved 100% of our false-finished reports.</p>
<blockquote class="comment"><p><strong>@alice (OP)</strong>: Exactly! And on Web we also lock scroll writeback immediately after Mark Unread so <code>pagehide</code> cannot resurrect the old offset.</p></blockquote>
</blockquote>
<blockquote class="comment"><p><strong>@charlie</strong>: What about multi-tab IndexedDB flushes on Safari/Chrome?</p>
<blockquote class="comment"><p><strong>@dana</strong>: Wrap the drain in <code>navigator.locks</code> and delete only acknowledged op revisions inside a single <code>readwrite</code> transaction.</p></blockquote>
</blockquote>
<p>Additional long discussion notes follow so you can test thread scrolling, OP-only filtering, and comment collapsing smoothly.</p>
</article>"#
            .to_owned();
    }

    // Formula-dense article (16+ inline & display LaTeX formulas) to test MathRenderer,
    // PDF export MainActor pre-rendering, and iOS bounded NSCache formula cache.
    let mut html = format!(
        r#"<article>
<p>Formula-dense paper #{index}: Evaluating light transport, Bayesian updates, and bounded raster \
caches for inline math such as $\alpha + \beta = \gamma$, $\nabla \cdot \mathbf{{E}} = \frac{{\rho}}{{\varepsilon_0}}$, \
and $O(N \log N)$ complexity.</p>
<h2>1. Rendering Equation &amp; Spectral Integration</h2>
<p>$$L_o(\mathbf{{x}}, \omega_o) = L_e(\mathbf{{x}}, \omega_o) + \int_{{\Omega}} f_r(\mathbf{{x}}, \omega_i, \omega_o)\, L_i(\mathbf{{x}}, \omega_i)\, (\omega_i \cdot \mathbf{{n}})\, d\omega_i$$</p>
<p>With importance sampling density $p(\omega_i)$, the unbiased Monte Carlo estimator over $N$ samples is:</p>
<p>$$\hat{{L}}_N = \frac{{1}}{{N}} \sum_{{k=1}}^{{N}} \frac{{f_r(\mathbf{{x}}, \omega_k, \omega_o)\, L_i(\mathbf{{x}}, \omega_k)\, \cos\theta_k}}{{p(\omega_k)}}$$</p>
<h2>2. Variational Lower Bound &amp; Attention Scaling</h2>
<p>$$\mathcal{{L}}(\theta, \phi; \mathbf{{x}}) = \mathbb{{E}}_{{q_\phi(\mathbf{{z}}|\mathbf{{x}})}}[\log p_\theta(\mathbf{{x}}|\mathbf{{z}})] - D_{{\mathrm{{KL}}}}\!\left(q_\phi(\mathbf{{z}}|\mathbf{{x}}) \,\|\, p(\mathbf{{z}})\right)$$</p>
<p>$$\mathrm{{Attention}}(Q, K, V) = \mathrm{{softmax}}\!\left(\frac{{QK^\top}}{{\sqrt{{d_k}}}}\right) V$$</p>
"#
    );
    for k in 1..=8 {
        html.push_str(&format!(
            "<p>Derivation step {k} (paper #{index}): Let $x_{k} \\in \\mathbb{{R}}^d$ satisfy \
             $\\|x_{k} - x^*\\|_2 \\le \\eta^{k} \\|x_0 - x^*\\|_2$ with contraction factor \
             $\\eta = 1 - \\frac{{\\mu}}{{L}}$. Summing across all batches confirms bounded memory \
             growth when rendering display and inline formulas.</p>\
             <p>$$\\sum_{{j=1}}^{{{k}}} \\frac{{1}}{{j^2}} < \\frac{{\\pi^2}}{{6}}, \\qquad \
             e^{{i\\pi}} + 1 = 0$$</p>"
        ));
    }
    html.push_str("</article>");
    html
}

fn gallery_photo_html(index: usize, base: &str) -> (String, String) {
    match index {
        // Put a 4-image album right next to a 2-image album to directly exercise M-P0-2!
        1 => {
            let imgs: Vec<String> = (1..=4)
                .map(|k| format!(r#"<figure><img src="{base}/media/photo-{k:02}.png" width="1200" height="800" alt="Album A frame {k}"></figure>"#))
                .collect();
            (
                "4-Image Landscape Study (Slide 4 -> Next 2-Image Post Test)".into(),
                format!(
                    "<p>Four-image album for testing swipe from photo 4 of 4 into the adjacent 2-image album.</p>{}",
                    imgs.join("\n")
                ),
            )
        }
        2 => {
            let imgs: Vec<String> = [5, 6]
                .iter()
                .map(|k| format!(r#"<figure><img src="{base}/media/photo-{k:02}.png" width="800" height="1100" alt="Album B frame {k}"></figure>"#))
                .collect();
            (
                "2-Image Portrait Pair (Adjacent to 4-Image Album)".into(),
                format!(
                    "<p>Two-image portrait set immediately following the 4-image album.</p>{}",
                    imgs.join("\n")
                ),
            )
        }
        3 => {
            let imgs: Vec<String> = (7..=12)
                .map(|k| format!(r#"<figure><img src="{base}/media/photo-{k:02}.png" width="900" height="900" alt="Six-up frame {k}"></figure>"#))
                .collect();
            (
                "6-Image Architectural Series (Multi-Page Pager)".into(),
                format!(
                    "<p>Six-image gallery album for pager dots, thumbnail strip, and fold-retention tests.</p>{}",
                    imgs.join("\n")
                ),
            )
        }
        4 => (
            "Animated GIF Loop Specimen".into(),
            format!(
                r#"<p>Smooth multi-frame animated GIF served through the verified media pipeline.</p>
<figure><img src="{base}/media/anim-01.gif" width="480" height="320" alt="Animated color pulse GIF"></figure>"#
            ),
        ),
        _ => {
            let n = ((index - 1) % 16) + 1;
            let (w, h, kind) = match n % 4 {
                1 => (1200, 800, "Landscape"),
                2 => (800, 1100, "Portrait"),
                3 => (900, 900, "Square"),
                _ => (1440, 600, "Ultrawide"),
            };
            let second = if index.is_multiple_of(3) {
                let n2 = (n % 16) + 1;
                format!(
                    r#"<figure><img src="{base}/media/photo-{n2:02}.png" width="{w}" height="{h}" alt="Photo #{index} B"></figure>"#
                )
            } else {
                String::new()
            };
            (
                format!("{kind} Frame #{index:02}"),
                format!(
                    r#"<p>Gallery item #{index:02} ({kind} {w}×{h}) for grid scroll &amp; fullscreen viewer testing.</p>
<figure><img src="{base}/media/photo-{n:02}.png" width="{w}" height="{h}" alt="Photo #{index}"></figure>
{second}"#
                ),
            )
        }
    }
}

fn gallery_video_html(index: usize, base: &str) -> (String, String) {
    let clip_no = ((index - 1) % 4) + 1;
    let video = format!("{base}/media/clip-{clip_no:02}.mp4");
    let poster = format!("{base}/media/clip-{clip_no:02}-poster.png");
    if index.is_multiple_of(3) {
        let img_no = ((index * 2) % 16) + 1;
        let photo = format!("{base}/media/photo-{img_no:02}.png");
        let clip_no2 = (clip_no % 4) + 1;
        let video2 = format!("{base}/media/clip-{clip_no2:02}.mp4");
        let poster2 = format!("{base}/media/clip-{clip_no2:02}-poster.png");
        (
            format!("Mixed Photo + Dual Video Reel #{index:02}"),
            format!(
                r#"<p>Mixed gallery album containing a lead photo followed by two playable H.264 MP4 clips.</p>
<figure><img src="{photo}" width="1200" height="800" alt="Reel cover #{index}"></figure>
<video controls poster="{poster}" width="960" height="540"><source src="{video}" type="video/mp4"></video>
<video controls poster="{poster2}" width="960" height="540"><source src="{video2}" type="video/mp4"></video>"#
            ),
        )
    } else {
        (
            format!("Motion Clip #{index:02} (H.264 + Audio)"),
            format!(
                r#"<p>Playable local MP4 video clip #{index:02} with poster thumbnail and byte-range streaming.</p>
<video controls poster="{poster}" width="960" height="540"><source src="{video}" type="video/mp4"></video>"#
            ),
        )
    }
}

/// A real one-page PDF for the finish-on-open case, alongside the two
/// multi-page fixtures generated by the shell script.
fn single_page_pdf() -> String {
    use std::fmt::Write;
    let text = "BT /F1 18 Tf 60 700 Td (Single-page reading check) Tj ET";
    let stream = format!("<< /Length {} >>\nstream\n{text}\nendstream", text.len());
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        &stream,
    ];
    let mut pdf = String::from("%PDF-1.4\n");
    let mut xref = String::from("xref\n0 6\n0000000000 65535 f \n");
    for (i, object) in objects.iter().enumerate() {
        writeln!(xref, "{:010} 00000 n ", pdf.len()).unwrap();
        writeln!(pdf, "{} 0 obj\n{object}\nendobj", i + 1).unwrap();
    }
    let start = pdf.len();
    format!("{pdf}{xref}trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n")
}

async fn seed_midpoint(engine: &Engine, id: &str) -> Result<(), String> {
    let doc = engine
        .document(id)
        .await
        .map_err(|e| e.to_string())?
        .ok_or("Missing fixture document")?
        .document;
    let block = doc
        .blocks
        .get(doc.blocks.len() / 2)
        .ok_or("Empty fixture document")?;
    engine
        .record_progress(id, &block.id, 1, false, true)
        .map_err(|e| e.to_string())?;
    Ok(())
}

async fn run_seed(data_dir: &Path, media_base: &str, files_dir: &Path) -> Result<(), String> {
    let base = media_base.trim_end_matches('/');
    std::fs::create_dir_all(data_dir).map_err(|e| e.to_string())?;

    let mut feed_item_ids: Vec<(String, Option<String>)> = Vec::new();
    let mut gallery_item_ids: Vec<String> = Vec::new();
    let mut saved_media_ids: Vec<String> = Vec::new();

    // Step 1: Seed subscription sources, feed articles, gallery posts, and saved media links
    // via real HLC oplog entries so every paired client receives them via /v1/pull.
    {
        let ctx = SeedCtx::open(data_dir)?;
        let now = now_ms();
        let hour = 3_600_000_i64;

        let src_systems = ctx.seed_source(
            "systems-graphics",
            "Systems & Graphics",
            "Tech",
            &format!("{base}/sites/systems/"),
            false,
        )?;
        let src_swift = ctx.seed_source(
            "swift-apple-craft",
            "Swift & Apple Craft",
            "Tech",
            &format!("{base}/sites/swift/"),
            false,
        )?;
        let src_bilingual = ctx.seed_source(
            "bilingual-longreads",
            "Bilingual Longreads · 双语长文",
            "Essays",
            &format!("{base}/sites/essays/"),
            false,
        )?;
        let src_papers = ctx.seed_source(
            "formal-notes-math",
            "Formal Notes & Benchmarks",
            "Papers & Math",
            &format!("{base}/sites/math/"),
            false,
        )?;
        let src_photos = ctx.seed_source(
            "studio-photography",
            "Studio Photography",
            "Visual Media",
            &format!("{base}/sites/photos/"),
            true,
        )?;
        let src_motion = ctx.seed_source(
            "motion-clips",
            "Motion & Clips",
            "Visual Media",
            &format!("{base}/sites/motion/"),
            true,
        )?;

        let mut offset_hours = 1_i64;
        for i in 1..=14 {
            let title =
                format!("Systems Architecture Deep Dive #{i:02}: Local-First Storage & Sync");
            let html = long_tech_html(i, base);
            let item = ctx.seed_feed_item(
                &format!("sys-{i:02}"),
                &src_systems,
                &title,
                "Elena Vance",
                &format!("{base}/pages/linked-essay.html?ref=sys-{i:02}"),
                now - offset_hours * hour,
                &html,
            )?;
            feed_item_ids.push(item);
            offset_hours += 2;
        }

        for i in 1..=12 {
            let title = format!("SwiftUI & TextKit 2 Craft #{i:02}: Smooth Multi-Pane Interaction");
            let html = swift_craft_html(i, base);
            let item = ctx.seed_feed_item(
                &format!("swift-{i:02}"),
                &src_swift,
                &title,
                "Kenji Sato",
                &format!("{base}/pages/linked-essay.html?ref=swift-{i:02}"),
                now - offset_hours * hour,
                &html,
            )?;
            feed_item_ids.push(item);
            offset_hours += 2;
        }

        for i in 1..=12 {
            let title = format!("双语长文精选 #{i:02}：离线阅读与跨端续读体验观察");
            let html = bilingual_essay_html(i, base);
            let item = ctx.seed_feed_item(
                &format!("bilingual-{i:02}"),
                &src_bilingual,
                &title,
                "林清晏 / Clara Lin",
                &format!("{base}/pages/linked-essay.html?ref=zh-{i:02}"),
                now - offset_hours * hour,
                &html,
            )?;
            feed_item_ids.push(item);
            offset_hours += 2;
        }

        for i in 1..=10 {
            let title = match i {
                1 => "Cross-Platform Benchmark Report: Tall 45-Row Table Scroll Test".into(),
                2 => "Dual-Video Technical Demo: Inline Clip #1 and Clip #2".into(),
                3 => "Discussion Thread: Offline Sync & Versioned Progress Locators".into(),
                _ => format!("Formal Paper #{i:02}: Spectral Transport & Attention Math"),
            };
            let html = math_and_table_html(i, base);
            let item = ctx.seed_feed_item(
                &format!("math-{i:02}"),
                &src_papers,
                &title,
                "Prof. M. Euler",
                &format!("{base}/pages/linked-essay.html?ref=math-{i:02}"),
                now - offset_hours * hour,
                &html,
            )?;
            feed_item_ids.push(item);
            offset_hours += 2;
        }

        // Gallery: 16 photo/album/GIF posts + 12 video/mixed-reel posts = 28 posts.
        for i in 1..=16 {
            let (title, html) = gallery_photo_html(i, base);
            let (id, _) = ctx.seed_feed_item(
                &format!("photo-post-{i:02}"),
                &src_photos,
                &title,
                "Studio Lens",
                &format!("{base}/posts/photo-{i:02}"),
                now - (i as i64) * hour,
                &html,
            )?;
            gallery_item_ids.push(id);
        }

        for i in 1..=12 {
            let (title, html) = gallery_video_html(i, base);
            let (id, _) = ctx.seed_feed_item(
                &format!("video-post-{i:02}"),
                &src_motion,
                &title,
                "Motion Lab",
                &format!("{base}/posts/video-{i:02}"),
                now - ((i * 2) as i64) * hour,
                &html,
            )?;
            gallery_item_ids.push(id);
        }

        // Saved Media Links (Collection -> Media & Gallery -> Saved).
        let saved_media = [
            (
                "saved-media-1",
                "Saved High-Res Still #1",
                format!("{base}/media/photo-01.png"),
            ),
            (
                "saved-media-2",
                "Saved Portrait Study #5",
                format!("{base}/media/photo-05.png"),
            ),
            (
                "saved-media-3",
                "Saved Animated Loop GIF",
                format!("{base}/media/anim-01.gif"),
            ),
            (
                "saved-media-4",
                "Saved Local H.264 Video Clip",
                format!("{base}/media/clip-01.mp4"),
            ),
        ];
        for (idx, (slug, title, url)) in saved_media.iter().enumerate() {
            let id = ctx.seed_saved_media(slug, title, url, now - ((idx + 1) as i64) * hour)?;
            saved_media_ids.push(id);
        }
    }

    // Step 2: Open Engine in server_role mode to seed Collection (EPUB, PDF, Web Series,
    // Saved Notes), Gallery folder setting, Tags, Starred, Continue Reading, and Search Index.
    let policy = MediaEgressPolicy::server_safe(base)?;
    let engine = Engine::open(
        data_dir,
        Arc::new(MemoryPlatform::default()),
        EngineOptions {
            default_cache_limit: u64::MAX,
            server_role: true,
            media_egress_policy: policy,
        },
    )
    .map_err(|e| e.to_string())?;
    engine.set_pdf_reader(Some(Arc::new(FixturePdfReader::new())));
    engine
        .set_folder_gallery("Visual Media", true)
        .map_err(|e| e.to_string())?;

    // Import generated EPUBs and PDFs.
    let check = files_dir.join("single-page-check.pdf");
    if !check.exists() {
        std::fs::write(check, single_page_pdf()).map_err(|e| e.to_string())?;
    }
    let mut imported_ids = Vec::new();
    for file_name in [
        "systems-reader-handbook.epub",
        "visual-notes-zh.epub",
        "architecture-paper.pdf",
        "design-deck.pdf",
        "single-page-check.pdf",
    ] {
        let path = files_dir.join(file_name);
        if path.exists() {
            let res = engine
                .import_file(&path)
                .await
                .map_err(|e| format!("import {file_name}: {e}"))?;
            if !res.existing {
                match file_name {
                    "systems-reader-handbook.epub" => {
                        let chapters = engine
                            .items(&eddy_core::ItemQuery {
                                filter: eddy_core::ItemFilter::Series(
                                    res.series_id.ok_or("Missing QA book")?,
                                ),
                                ..Default::default()
                            })
                            .map_err(|e| e.to_string())?;
                        engine
                            .mark_read(std::slice::from_ref(&res.item_id))
                            .map_err(|e| e.to_string())?;
                        if let Some(second) = chapters.get(1) {
                            seed_midpoint(&engine, &second.item.id).await?;
                        }
                    }
                    "architecture-paper.pdf" => {
                        engine
                            .record_page_progress(&res.item_id, 3, 8, true)
                            .map_err(|e| e.to_string())?;
                    }
                    "single-page-check.pdf" => {
                        engine
                            .record_page_progress(&res.item_id, 0, 1, true)
                            .map_err(|e| e.to_string())?;
                    }
                    _ => {}
                }
            }
            imported_ids.push(res.item_id);
        }
    }

    // Create a 5-chapter Web Series if not already present:
    // Chapters 1-3 get pre-populated text; Chapters 4-5 stay URL-only to test
    // Web pure-GET needs_prepare + POST /api/reader/{id}/prepare!
    let existing_series = engine.series_list().map_err(|e| e.to_string())?;
    if !existing_series
        .iter()
        .any(|s| s.title == "Field Guide to Local-First Sync")
    {
        let chapters = vec![
            ChapterLink {
                title: "Chapter 1: Operation Logs and HLCs".into(),
                url: format!("{base}/pages/series-ch-1.html"),
                level: 0,
            },
            ChapterLink {
                title: "Chapter 2: Immutable Content Versions".into(),
                url: format!("{base}/pages/series-ch-2.html"),
                level: 0,
            },
            ChapterLink {
                title: "Chapter 3: Offline Queues and Backoff".into(),
                url: format!("{base}/pages/series-ch-3.html"),
                level: 0,
            },
            ChapterLink {
                title: "Chapter 4: On-Demand Preparation (URL-Only Chapter)".into(),
                url: format!("{base}/pages/series-ch-4.html"),
                level: 0,
            },
            ChapterLink {
                title: "Chapter 5: Cross-Device Recovery (URL-Only Chapter)".into(),
                url: format!("{base}/pages/series-ch-5.html"),
                level: 0,
            },
        ];
        let series_id = engine
            .create_series(
                "Field Guide to Local-First Sync",
                Some(&format!("{base}/pages/linked-essay.html")),
                &chapters,
            )
            .map_err(|e| e.to_string())?;
        // Pre-fetch chapters 1..=3 via the local fixture server while leaving 4..=5 URL-only.
        let series_items = engine
            .items(&eddy_core::ItemQuery {
                filter: eddy_core::ItemFilter::Series(series_id),
                unread_only: false,
                reading_state: None,
                keep: Vec::new(),
                limit: 20,
                offset: 0,
            })
            .map_err(|e| e.to_string())?;
        for row in series_items.iter().take(3) {
            let _ = engine.fetch_full_text(&row.item.id).await;
        }
    }

    // Seed 10 diverse Saved Notes / Pages (only if fewer than 8 saved notes already exist).
    let existing_saved = engine
        .items(&eddy_core::ItemQuery {
            filter: eddy_core::ItemFilter::Saved,
            unread_only: false,
            reading_state: None,
            keep: Vec::new(),
            limit: 50,
            offset: 0,
        })
        .map_err(|e| e.to_string())?;
    let mut saved_note_ids = Vec::new();
    if existing_saved.len() < 12 {
        let notes = [
            (
                "QA Checklist: Cross-Client Sync & Security",
                format!(
                    "# QA Checklist: Cross-Client Sync & Security\n\n\
                     Use this note to test saved Markdown rendering, links to [companion page A]({base}/pages/linked-essay.html), \
                     and cross-device sync.\n\n\
                     - Origin-bound AI API keys across macOS, iOS, and Web\n\
                     - Atomic Keychain dual-slot persistence\n\
                     - Pure read-only `GET /api/reader` and `POST /api/export` EPUB downloads\n\
                     - Playable local MP4 video clips in Gallery\n\n\
                     ![Diagram]({base}/media/diagram-01.svg)\n"
                ),
            ),
            (
                "双语阅读与排印测试笔记",
                format!(
                    "# 双语阅读与排印测试笔记\n\n\
                     这篇保存笔记用来验证中文标点挤压、中英文混排间距、引用块与代码块。\n\n\
                     > 好的阅读器应该在滚动、旋转与分屏时保持文本锚点纹丝不动。\n\n\
                     ```swift\n\
                     let anchor = ReaderAnchor(blockID: \"b004\", utf16Offset: 128)\n\
                     ```\n\n\
                     ![测试插图]({base}/media/photo-03.png)\n"
                ),
            ),
            (
                "Math Formulas Quick Reference",
                "# Math Formulas Quick Reference\n\n\
                 Inline: $E = mc^2$, $\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}$.\n\n\
                 $$\n\
                 \\mathbf{{H}} = -\\sum_{i} p_i \\log_2 p_i\n\
                 $$\n\n\
                 $$\n\
                 \\det(A - \\lambda I) = 0\n\
                 $$\n"
                    .to_owned(),
            ),
            (
                "SQL & Rust Snippets Notebook",
                "# SQL & Rust Snippets Notebook\n\n\
                 ```sql\n\
                 SELECT id, title, progress, finished\n\
                 FROM items\n\
                 WHERE deleted = 0 AND reading_state = 'reading'\n\
                 ORDER BY last_read_at DESC;\n\
                 ```\n\n\
                 ```rust\n\
                 fn normalize_origin(url: &url::Url) -> Option<(String, String, u16)> {\n\
                     Some((url.scheme().into(), url.host_str()?.to_ascii_lowercase(), url.port_or_known_default()?))\n\
                 }\n\
                 ```\n"
                    .to_owned(),
            ),
            (
                "Saved Long Essay #5: Foldable & Multi-Pane UX",
                format!(
                    "# Foldable & Multi-Pane UX\n\n\
                     ![Foldable study]({base}/media/photo-08.png)\n\n\
                     {}\n",
                    (1..=12)
                        .map(|n| format!(
                            "Paragraph {n}: Folding and unfolding across compact and split widths \
                             must preserve the open article, active search query, gallery photo index, \
                             and reading scroll offset without triggering redundant network calls."
                        ))
                        .collect::<Vec<_>>()
                        .join("\n\n")
                ),
            ),
            (
                "Saved Essay #6: Media Proxy Egress Boundaries",
                format!(
                    "# Media Proxy Egress Boundaries\n\n\
                     Allowed local QA origin: `{base}`.\n\n\
                     Blocked by default: `169.254.169.254`, `127.0.0.1:8788`, `10.0.0.1`, `192.168.1.1`.\n\n\
                     ![Visual]({base}/media/photo-11.png)\n"
                ),
            ),
            (
                "Saved Essay #7: Web PWA Offline Queue Notes",
                "# Web PWA Offline Queue Notes\n\n\
                 1. Single `readwrite` transaction per enqueue.\n\
                 2. Cross-tab serialization with `navigator.locks`.\n\
                 3. Retain queue head with exponential backoff on 500/502/429.\n\
                 4. Versioned `/assets/<version>/*` shell assets for atomic SW upgrades.\n"
                    .to_owned(),
            ),
            (
                "Saved Note #8: Duo Browser Gesture Verification",
                format!(
                    "# Duo Browser Gesture Verification\n\n\
                     Open [Page A]({base}/pages/linked-essay.html), click through to Page B, then swipe \
                     from the left 30 pt edge in Duo focus mode: it should navigate back to Page A first \
                     without revealing the list. Swipe again on Page A (no history left) to reveal the list.\n"
                ),
            ),
            (
                "Saved Note #9: Table Layout Stress Sample",
                "# Table Layout Stress Sample\n\n\
                 | Platform | Engine | Storage | Sync |\n\
                 | --- | --- | --- | --- |\n\
                 | macOS | TextKit 2 | SQLite + Blobs | Protocol 5 |\n\
                 | iOS / Duo | TextKit 2 | SQLite + Blobs | Protocol 5 |\n\
                 | Web / PWA | Native ESM | IndexedDB + SW | WebSocket + HTTP |\n"
                    .to_owned(),
            ),
            (
                "Saved Note #10: 中文长文与标签搜索测试",
                "# 中文长文与标签搜索测试\n\n\
                 关键词：混合逻辑时钟、增量译文流、钥匙串双槽替换、白名单净化、图库视频播放。\n\n\
                 用于验证 Tantivy 中英文全文检索与摘要片段高亮。\n"
                    .to_owned(),
            ),
        ];
        for (title, md) in notes {
            let row = engine
                .save_text(Some(title), &md, TextFormat::Markdown, Some(base))
                .await
                .map_err(|e| format!("save_text {title}: {e}"))?;
            saved_note_ids.push(row.item.id);
        }
    }

    if let Some(long_note) = saved_note_ids.get(4) {
        seed_midpoint(&engine, long_note).await?;
        engine
            .mark_read(&saved_note_ids[..2])
            .map_err(|e| e.to_string())?;
    }

    // Create 7 tags and attach across feed articles, gallery posts, books/PDFs, and notes.
    let tag_names = [
        "Architecture",
        "AI",
        "Swift",
        "Rust",
        "Math",
        "Visual",
        "Read Later",
    ];
    let mut tag_ids = Vec::new();
    for name in tag_names {
        tag_ids.push(engine.create_tag(name).map_err(|e| e.to_string())?);
    }
    for (idx, (item_id, _)) in feed_item_ids.iter().enumerate() {
        let primary = &tag_ids[idx % 5];
        let _ = engine.set_item_tag(item_id, primary, true);
        if idx % 4 == 0 {
            let _ = engine.set_item_tag(item_id, &tag_ids[6], true);
        }
    }
    for (idx, item_id) in gallery_item_ids.iter().enumerate() {
        if idx % 2 == 0 {
            let _ = engine.set_item_tag(item_id, &tag_ids[5], true);
        }
    }
    for (idx, item_id) in imported_ids
        .iter()
        .chain(saved_note_ids.iter())
        .chain(saved_media_ids.iter())
        .enumerate()
    {
        let _ = engine.set_item_tag(item_id, &tag_ids[idx % tag_ids.len()], true);
    }

    // Populate Continue Reading (6 mid-read items with real locators).
    for (item_id, mid_block) in feed_item_ids.iter().step_by(7).take(6) {
        if let Some(block_id) = mid_block {
            let _ = engine.record_progress(item_id, block_id, 12, false, true);
        }
    }

    // Star 10 diverse items across feeds, gallery, and saved notes.
    for (item_id, _) in feed_item_ids.iter().step_by(6).take(6) {
        let _ = engine.set_starred(item_id, true).await;
    }
    for item_id in gallery_item_ids.iter().take(2) {
        let _ = engine.set_starred(item_id, true).await;
    }
    for item_id in saved_note_ids.iter().take(2) {
        let _ = engine.set_starred(item_id, true).await;
    }

    // Mark 12 older feed items as read/finished so unread vs all filters differ clearly.
    let finished_ids: Vec<String> = feed_item_ids
        .iter()
        .rev()
        .take(12)
        .map(|(id, _)| id.clone())
        .collect();
    if !finished_ids.is_empty() {
        engine.mark_read(&finished_ids).map_err(|e| e.to_string())?;
    }

    let indexed = engine.rebuild_search_index().map_err(|e| e.to_string())?;
    println!(
        "Seeded QA database at {}: {} reading feed articles, {} gallery posts, {} saved media, \
         {} imported books/PDFs, {} saved notes, {} tags ({} docs indexed).",
        data_dir.display(),
        feed_item_ids.len(),
        gallery_item_ids.len(),
        saved_media_ids.len(),
        imported_ids.len(),
        saved_note_ids.len(),
        tag_ids.len(),
        indexed
    );
    Ok(())
}

fn content_type_for(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(str::to_ascii_lowercase)
        .as_deref()
    {
        Some("png") => "image/png",
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("svg") => "image/svg+xml",
        Some("ico") => "image/x-icon",
        Some("mp4") => "video/mp4",
        Some("html" | "htm") => "text/html; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        _ => "application/octet-stream",
    }
}

fn safe_join(root: &Path, rel: &str) -> Option<PathBuf> {
    let mut out = root.to_path_buf();
    for comp in Path::new(rel).components() {
        match comp {
            Component::Normal(part) => out.push(part),
            Component::CurDir => {}
            _ => return None,
        }
    }
    if out.is_dir() {
        out.push("index.html");
    }
    Some(out)
}

fn parse_range(header_val: &str, total: usize) -> Option<(usize, usize)> {
    let spec = header_val.strip_prefix("bytes=")?.split(',').next()?.trim();
    let (start_s, end_s) = spec.split_once('-')?;
    if total == 0 {
        return None;
    }
    if start_s.is_empty() {
        let suffix: usize = end_s.parse().ok()?;
        if suffix == 0 {
            return None;
        }
        let start = total.saturating_sub(suffix);
        Some((start, total - 1))
    } else {
        let start: usize = start_s.parse().ok()?;
        if start >= total {
            return None;
        }
        let end = if end_s.is_empty() {
            total - 1
        } else {
            end_s.parse::<usize>().ok()?.min(total - 1)
        };
        (start <= end).then_some((start, end))
    }
}

async fn serve_file(
    State(root): State<Arc<PathBuf>>,
    AxumPath(rel): AxumPath<String>,
    headers: HeaderMap,
) -> Response {
    let Some(path) = safe_join(&root, &rel) else {
        return StatusCode::BAD_REQUEST.into_response();
    };
    let Ok(bytes) = tokio::fs::read(&path).await else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let mime = content_type_for(&path);
    let total = bytes.len();

    if let Some(range_val) = headers.get(header::RANGE).and_then(|v| v.to_str().ok()) {
        if let Some((start, end)) = parse_range(range_val, total) {
            let slice = bytes[start..=end].to_vec();
            let content_range = format!("bytes {start}-{end}/{total}");
            return (
                StatusCode::PARTIAL_CONTENT,
                [
                    (header::CONTENT_TYPE, HeaderValue::from_static(mime)),
                    (header::ACCEPT_RANGES, HeaderValue::from_static("bytes")),
                    (
                        header::CONTENT_LENGTH,
                        HeaderValue::from_str(&slice.len().to_string()).unwrap(),
                    ),
                    (
                        header::CONTENT_RANGE,
                        HeaderValue::from_str(&content_range).unwrap(),
                    ),
                ],
                Body::from(slice),
            )
                .into_response();
        }
        return (
            StatusCode::RANGE_NOT_SATISFIABLE,
            [(
                header::CONTENT_RANGE,
                HeaderValue::from_str(&format!("bytes */{total}")).unwrap(),
            )],
        )
            .into_response();
    }

    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, HeaderValue::from_static(mime)),
            (header::ACCEPT_RANGES, HeaderValue::from_static("bytes")),
            (
                header::CONTENT_LENGTH,
                HeaderValue::from_str(&total.to_string()).unwrap(),
            ),
        ],
        Body::from(bytes),
    )
        .into_response()
}

async fn run_media_serve(media_dir: PathBuf, bind: &str) -> Result<(), String> {
    let root = Arc::new(media_dir);
    let app = Router::new()
        .route("/health", get(|| async { "ok" }))
        .route("/{*path}", get(serve_file))
        .with_state(root);
    let listener = tokio::net::TcpListener::bind(bind)
        .await
        .map_err(|e| format!("bind {bind}: {e}"))?;
    println!("QA media fixture server listening on http://{bind}");
    axum::serve(listener, app)
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await
        .map_err(|e| e.to_string())
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let res = match args.first().map(String::as_str) {
        Some("seed") if args.len() == 4 => {
            run_seed(Path::new(&args[1]), &args[2], Path::new(&args[3])).await
        }
        Some("media-serve") if args.len() == 3 => {
            run_media_serve(PathBuf::from(&args[1]), &args[2]).await
        }
        _ => Err(
            "usage:\n  seed_qa seed <data_dir> <media_base_url> <files_dir>\n  seed_qa media-serve <media_dir> <bind_addr>".into(),
        ),
    };
    if let Err(err) = res {
        eprintln!("seed_qa: {err}");
        std::process::exit(1);
    }
}
