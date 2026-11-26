use eddy_doc::{ConvertOptions, html_to_document};
use eddy_fetch::SiteRule;

use super::*;

fn article_page() -> String {
    let paragraphs: String = (0..12)
        .map(|i| format!("<p>Paragraph {i} explains how a path tracer integrates incoming radiance over the hemisphere, sample by sample, until the estimate converges.</p>"))
        .collect();
    format!(
        r#"<html><head><title>Path Tracing Notes | Blog</title><meta property="og:title" content="Path Tracing Notes"></head>
        <body><nav><a href="/">Home</a><a href="/about">About</a></nav>
        <div class="ad">Buy now</div>
        <article><h1>Path Tracing Notes</h1>{paragraphs}
        <p>The estimator is <script type="math/tex">L_o = \int L_i \cos\theta</script> as usual.</p>
        <script type="math/tex; mode=display">\frac{{1}}{{N}} \sum f(x_i)</script>
        </article>
        <footer>Copyright</footer></body></html>"#
    )
}

#[test]
fn readability_extracts_article_and_keeps_math() {
    let page = article_page();
    let out = extract(&page, "https://blog.example/posts/pt", None).unwrap();
    assert_eq!(out.title.as_deref(), Some("Path Tracing Notes"));
    assert!(out.text_len > 1000);
    assert!(!out.content_html.contains("Copyright"));
    let doc = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some("https://blog.example/posts/pt"),
            title: out.title.as_deref(),
        },
    );
    let text = doc.plain_text();
    assert!(text.contains("$L_o = \\int L_i \\cos\\theta$"), "{text}");
    assert!(doc.blocks.iter().any(
        |b| matches!(&b.kind, eddy_model::BlockKind::Math { tex } if tex.contains("\\frac{1}{N}"))
    ));
}

#[test]
fn wikipedia_style_mathml_survives_readability() {
    let filler: String = (0..10).map(|i| format!("<p>Filler paragraph {i} with enough words to look like an article body for readability scoring.</p>")).collect();
    let page = format!(
        r#"<html><head><title>Rendering equation</title></head><body><div id="content"><h1>Rendering equation</h1>{filler}
        <p>The equation <span class="mwe-math-element"><span class="mwe-math-mathml-inline mwe-math-mathml-a11y" style="display: none;"><math xmlns="http://www.w3.org/1998/Math/MathML" alttext="{{\displaystyle L_o}}"><semantics><mrow><msub><mi>L</mi><mi>o</mi></msub></mrow><annotation encoding="application/x-tex">{{\displaystyle L_o}}</annotation></semantics></math></span><img src="https://wikimedia.org/api/rest_v1/media/math/render/svg/abc" class="mwe-math-fallback-image-inline" alt="{{\displaystyle L_o}}"></span> is outgoing radiance.</p>
        <math display="block" alttext="{{\displaystyle \int_\Omega f}}"><mrow><mo>∫</mo></mrow></math>
        <p>Parsoid output: <math class="mwe-math-element" data-mw='{{"name":"math","body":{{"extsrc":"x &lt; y&apos;"}}}}'><mi>x</mi></math> holds.</p>
        </div></body></html>"#
    );
    let out = extract(
        &page,
        "https://en.wikipedia.org/wiki/Rendering_equation",
        None,
    )
    .unwrap();
    assert!(!out.content_html.contains("mwe-math-fallback"));
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    let para = doc
        .blocks
        .iter()
        .find(|b| b.plain_text().starts_with("The equation"))
        .unwrap();
    assert_eq!(
        para.plain_text(),
        "The equation $L_o$ is outgoing radiance."
    );
    assert!(doc.blocks.iter().any(
        |b| matches!(&b.kind, eddy_model::BlockKind::Math { tex } if tex == "\\int_\\Omega f")
    ));
    let parsoid = doc
        .blocks
        .iter()
        .find(|b| b.plain_text().starts_with("Parsoid"))
        .unwrap();
    assert_eq!(parsoid.plain_text(), "Parsoid output: $x < y'$ holds.");
}

#[test]
fn mathjax_v2_rendered_output_is_not_duplicated() {
    let filler: String = (0..10).map(|i| format!("<p>Filler paragraph {i} with enough words to look like an article body for scoring purposes.</p>")).collect();
    let page = format!(
        r#"<html><head><title>T</title></head><body><article>{filler}
        <p>Reflectance <span class="MathJax_Preview"></span><span class="mjx-chtml MathJax_CHTML" id="MathJax-Element-1-Frame"><span class="mjx-mi">R</span></span><script type="math/tex" id="MathJax-Element-1">R</script> scatters.</p>
        </article></body></html>"#
    );
    let out = extract(&page, "https://raytracing.example/book.html", None).unwrap();
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    assert!(
        doc.blocks
            .iter()
            .any(|b| b.plain_text() == "Reflectance $R$ scatters."),
        "{:?}",
        doc.plain_text()
    );
}

#[test]
fn titles_drop_site_names() {
    let body: String = (0..12).map(|i| format!("<p>Ownership paragraph {i} explains moves, borrows and lifetimes in enough words to count.</p>")).collect();
    let page = format!(
        "<html><head><title>What is Ownership? - The Rust Programming Language</title></head><body><div class='menu'><h1 class='menu-title'>The Rust Programming Language</h1></div><main><h2>What Is Ownership?</h2>{body}</main></body></html>"
    );
    assert_eq!(
        extract(&page, "https://doc.rust-lang.org/book/ch04-01.html", None)
            .unwrap()
            .title
            .as_deref(),
        Some("What is Ownership?")
    );
    let blog = format!(
        "<html><head><title>My Post | Some Blog</title></head><body><article><h1>My Post</h1>{body}</article></body></html>"
    );
    assert_eq!(
        extract(&blog, "https://blog.example/p", None)
            .unwrap()
            .title
            .as_deref(),
        Some("My Post")
    );
}

#[test]
fn wikipedia_block_wrapper_marks_display_math() {
    let filler: String = (0..10).map(|i| format!("<p>Filler paragraph {i} with enough words to look like an article body for scoring.</p>")).collect();
    let long_json = "x".repeat(2000);
    let page = format!(
        r#"<html><head><title>Eq</title></head><body><div id="content"><h1>Eq</h1>{filler}
        <p>Inline <span class="mwe-math-element mwe-math-element-inline" data-mw='{{"a":"{long_json}"}}'><span class="mwe-math-mathml-a11y" style="display: none;"><math alttext="{{\displaystyle a}}"><mi>a</mi></math></span></span> here.</p>
        <dl><dd><span class="mwe-math-element mwe-math-element-block" data-mw='{{"a":"{long_json}"}}'><span class="mwe-math-mathml-a11y" style="display: none;"><math alttext="{{\displaystyle L=\int f}}"><mi>L</mi></math></span></span></dd></dl>
        </div></body></html>"#
    );
    let out = extract(&page, "https://en.wikipedia.org/wiki/Eq", None).unwrap();
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    assert!(
        doc.blocks
            .iter()
            .any(|b| matches!(&b.kind, eddy_model::BlockKind::Math { tex } if tex == "L=\\int f"))
    );
    assert!(
        doc.blocks
            .iter()
            .any(|b| b.plain_text() == "Inline $a$ here.")
    );
}

#[test]
fn site_rules_override_readability() {
    let page = article_page();
    let rule = SiteRule {
        body: vec!["article".into()],
        strip: vec![".ad".into(), "article p:first-of-type".into()],
        title: Some("h1".into()),
        ..Default::default()
    };
    let out = extract(&page, "https://blog.example/posts/pt", Some(&rule)).unwrap();
    assert!(!out.content_html.contains("Paragraph 0 "));
    assert!(out.content_html.contains("Paragraph 1 "));
    assert_eq!(out.title.as_deref(), Some("Path Tracing Notes"));
}

#[test]
fn truncation_detection() {
    let teaser = html_to_document(
        "<p>A short teaser about the new renderer…</p>",
        &ConvertOptions::default(),
    );
    assert!(truncation_hint(&teaser));
    let long_text =
        "<p>Full body sentence with enough words to count as real content.</p>".repeat(20);
    let full = html_to_document(&long_text, &ConvertOptions::default());
    assert!(!truncation_hint(&full));
    let read_more = html_to_document(
        &format!("{long_text}<p><a href='/x'>Continue reading →</a></p>"),
        &ConvertOptions::default(),
    );
    assert!(truncation_hint(&read_more));
    let picture = html_to_document(
        "<p>Rope practice tonight</p><p><img src='https://i.example/a.jpg'></p>",
        &ConvertOptions::default(),
    );
    assert!(!truncation_hint(&picture));
    let picture_teaser = html_to_document(
        "<p><img src='https://i.example/a.jpg'></p><p>The first lines of the review…</p>",
        &ConvertOptions::default(),
    );
    assert!(truncation_hint(&picture_teaser));
    assert!(is_truncated(200, 3000));
    assert!(!is_truncated(2900, 3000));
}

#[test]
fn detects_a_docs_table_of_contents() {
    let toc: String = (1..=8)
        .map(|i| format!("<li><a href=\"/book/ch{i:02}.html\">Chapter {i}</a></li>"))
        .collect();
    let page = format!(
        r#"<html><head><title>The Book</title></head><body>
        <header><a href="/">Home</a><a href="https://twitter.com/x">Twitter</a></header>
        <nav class="sidebar"><ol>{toc}<li><a href="/book/ch01.html#intro">Intro</a></li></ol></nav>
        <main><p>Welcome. See <a href="/blog/news">news</a>.</p></main></body></html>"#
    );
    let series = detect_series(&page, "https://docs.example/book/index.html").unwrap();
    assert_eq!(series.title, "The Book");
    assert_eq!(series.chapters.len(), 8);
    assert_eq!(
        series.chapters[0].url,
        "https://docs.example/book/ch01.html"
    );
    assert_eq!(series.chapters[7].title, "Chapter 8");
    assert!(series.chapters.iter().all(|c| c.level == 0));
    assert!(detect_series(&article_page(), "https://blog.example/posts/pt").is_none());
}

#[test]
fn nested_lists_give_chapters_their_levels() {
    let page = r#"<html><head><title>PBR</title></head><body><div class="contents">
        <ul>
          <li><a href="Preface.html">Preface</a>
            <ul><li><a href="Preface/Further_Reading.html">Further Reading</a></li></ul></li>
          <li><a href="Introduction.html">Introduction</a>
            <ul>
              <li><a href="Introduction/Literate_Programming.html">Literate Programming</a></li>
              <li><a href="Introduction/Overview.html">Overview</a>
                <ul><li><a href="Introduction/Overview/Phases.html">Phases</a></li></ul></li>
            </ul></li>
          <li><a href="Geometry.html">Geometry</a></li>
        </ul></div></body></html>"#;
    let series = detect_series(page, "https://pbr.example/3ed/contents").unwrap();
    let levels: Vec<(&str, u32)> = series
        .chapters
        .iter()
        .map(|c| (c.title.as_str(), c.level))
        .collect();
    assert_eq!(
        levels,
        vec![
            ("Preface", 0),
            ("Further Reading", 1),
            ("Introduction", 0),
            ("Literate Programming", 1),
            ("Overview", 1),
            ("Phases", 2),
            ("Geometry", 0),
        ]
    );
}

#[test]
fn dotted_numbering_gives_a_flat_list_its_levels() {
    let titles = [
        "1 Introduction",
        "1.1 Scope",
        "1.2 History",
        "2 Geometry",
        "2.1 Vectors",
        "2.1.1 Dot Product",
        "Appendix",
    ];
    let toc: String = titles
        .iter()
        .enumerate()
        .map(|(i, t)| format!("<li><a href=\"/book/{i}.html\">{t}</a></li>"))
        .collect();
    let page = format!(
        "<html><head><title>Book</title></head><body><nav><ol>{toc}</ol></nav></body></html>"
    );
    let series = detect_series(&page, "https://docs.example/book/").unwrap();
    let levels: Vec<u32> = series.chapters.iter().map(|c| c.level).collect();
    assert_eq!(levels, vec![0, 1, 1, 0, 1, 2, 2]);

    // A year isn't a chapter number; a flat list stays flat.
    let flat: String = ["2023 in review", "2024 in review", "Plans", "Thanks"]
        .iter()
        .enumerate()
        .map(|(i, t)| format!("<li><a href=\"/blog/{i}.html\">{t}</a></li>"))
        .collect();
    let page = format!(
        "<html><head><title>Blog</title></head><body><nav><ol>{flat}</ol></nav></body></html>"
    );
    let series = detect_series(&page, "https://docs.example/blog/").unwrap();
    assert!(series.chapters.iter().all(|c| c.level == 0));
}

#[test]
fn markdown_scripts_render_into_the_page() {
    let page = r#"<!doctype html><html><head><title>Language Tour · Bento</title></head><body>
<noscript><p class="wrap">This page is written in Markdown and needs JavaScript to render.</p></noscript>
<script type="text/markdown">
# Language tour

## Example

In GLSL the inputs are loose globals. In Bento an entry point receives a struct.

```bento hello.bento
fn main(px: Pixel) -> Color {
	let corner = px.uv.x * px.uv.y;
}
```

| Kind | Written |
| --- | --- |
| Booleans | `b8 b16 b32` |
</script>
</body></html>"#;
    let extracted = extract(page, "https://bento.example/language.html", None).unwrap();
    assert_eq!(extracted.title.as_deref(), Some("Language tour"));
    assert!(
        extracted.content_html.contains("<h2>Example</h2>"),
        "{}",
        extracted.content_html
    );
    assert!(
        extracted.content_html.contains("data-lang=\"bento\""),
        "{}",
        extracted.content_html
    );
    assert!(extracted.content_html.contains("<table>"));
    assert!(!extracted.content_html.contains("needs JavaScript"));
    assert!(extracted.text_len > 100);
}

#[test]
fn icon_links_are_ordered_for_a_small_square() {
    let html = r#"<html><head>
        <link rel="apple-touch-icon" sizes="180x180" href="/touch.png">
        <link rel="stylesheet" href="/site.css">
        <link rel="icon" href="data:image/png;base64,AAAA">
        <link rel="shortcut icon" href="favicon.ico">
        <link rel="ICON" type="image/png" sizes="32x32" href="//cdn.example.com/icon-32.png">
        <link rel="icon" sizes="any" href="/icon.svg">
        <link rel="icon" sizes="32x32" href="//cdn.example.com/icon-32.png">
        <link rel="alternate" type="application/rss+xml" href="/feed">
        </head><body></body></html>"#;
    assert_eq!(
        icon_links(html, "https://example.com/blog/"),
        [
            "https://cdn.example.com/icon-32.png",
            "https://example.com/blog/favicon.ico",
            "https://example.com/icon.svg",
            "https://example.com/touch.png",
        ]
    );
    assert!(icon_links("<html></html>", "https://example.com/").is_empty());
    assert!(icon_links(html, "not an address").is_empty());
}

#[test]
fn latexml_arxiv_articles_keep_figures_tables_and_mathml() {
    let page = r#"<!doctype html><html><head><title>Real Cameras</title></head><body>
    <header class="arxiv-html-header">arXiv nav</header>
    <article class="ltx_document">
      <h1 class="ltx_title ltx_title_document">Real Cameras</h1>
      <div class="ltx_authors">
        <span class="ltx_creator"><span class="ltx_personname">Alice Smith</span></span>
        <span class="ltx_creator"><span class="ltx_personname">Bob Jones</span></span>
      </div>
      <figure id="S1.F1" class="ltx_figure">
        <table class="ltx_tabular ltx_guessed_headers">
          <tr><th>Col</th><td><svg width="340" height="185"><foreignObject width="340" height="185"><img src="2611.25265v2/fig/a.png" width="340" height="185"></foreignObject></svg></td></tr>
        </table>
        <figcaption>Figure 1: Teaser</figcaption>
      </figure>
      <figure id="S1.T1" class="ltx_table">
        <table class="ltx_tabular ltx_guessed_headers">
          <tr><th>Model</th><th>Score</th></tr>
          <tr><td>Ours</td><td><math display="inline"><semantics><mn>1</mn><annotation encoding="application/x-tex">1.0</annotation></semantics></math></td></tr>
        </table>
        <figcaption>Table 1: Results</figcaption>
      </figure>
    </article>
    <footer class="arxiv-html-footer">License</footer>
    </body></html>"#;
    let out = extract(page, "https://arxiv.org/html/2611.25265v2", None).unwrap();
    assert_eq!(out.title.as_deref(), Some("Real Cameras"));
    assert_eq!(out.byline.as_deref(), Some("Alice Smith, Bob Jones"));
    assert!(!out.content_html.contains("arXiv nav"));
    assert!(!out.content_html.contains("License"));
    assert!(out.content_html.contains("2611.25265v2/fig/a.png"));
    assert!(out.content_html.contains("ltx_guessed_headers"));
    assert!(out.content_html.contains("<math"));
}
