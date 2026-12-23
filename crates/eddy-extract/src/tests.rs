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
fn readability_preserves_inline_image_hints_before_stripping_classes_and_styles() {
    let page = article_page().replace(
        "</article>",
        r#"<p>小众软件<img src="https://s.w.org/images/core/emoji/15.0.3/svg/1f602.svg"
            alt="😂" class="wp-smiley" style="height: 1em; max-height: 1em;" />推荐</p>
        <p><img src="/a.png" class="icon emoji" alt="laugh"></p>
        <p>Try<img src="/b.png" style="max-height: 1em !important">here.</p>
        <p>Click<img src="/c.png" style="height: 16px">to continue.</p>
        <p><img src="/photo.jpg" alt="图1" width="800"></p>
        </article>"#,
    );
    let url = "https://www.appinn.com/post/";
    let out = extract(&page, url, None).unwrap();
    let html = Html::parse_fragment(&out.content_html);
    let marked: Vec<_> = html
        .select(&Selector::parse(r#"img[data-eddy-inline="1"]"#).unwrap())
        .map(|img| img.attr("src").unwrap())
        .collect();
    assert_eq!(
        marked,
        [
            "https://s.w.org/images/core/emoji/15.0.3/svg/1f602.svg",
            "https://www.appinn.com/a.png",
            "https://www.appinn.com/b.png",
        ]
    );
    let d = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some(url),
            title: out.title.as_deref(),
        },
    );
    let blocks: Vec<_> = d
        .blocks
        .iter()
        .filter_map(|block| match &block.kind {
            eddy_model::BlockKind::Image { src, .. } => Some(src.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(blocks, ["https://www.appinn.com/photo.jpg"]);
    assert!(d.plain_text().contains("小众软件[😂]推荐"));
    assert!(d.plain_text().contains("[laugh]"));
}

#[test]
fn readability_keeps_lazy_figures_with_extensionless_urls() {
    let page = article_page().replace(
        "</article>",
        r#"<p>The integral is shown below.</p>
        <div><figure><img class="lazy-load" alt="Integral"
            data-delayed-url="https://cdn.example/image/42?w=744&amp;v=2"></figure></div>
        <div><figure><img data-original="/render/5">
            <figcaption>Converged result</figcaption></figure></div>
        </article>"#,
    );
    let url = "https://blog.example/posts/pt";
    let out = extract(&page, url, None).unwrap();
    let doc = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some(url),
            title: out.title.as_deref(),
        },
    );
    let images: Vec<_> = doc
        .blocks
        .iter()
        .filter_map(|block| match &block.kind {
            eddy_model::BlockKind::Image { src, caption, .. } => {
                Some((src.as_str(), eddy_model::runs_plain_text(caption)))
            }
            _ => None,
        })
        .collect();
    assert_eq!(
        images,
        [
            ("https://cdn.example/image/42?w=744&v=2", String::new()),
            ("https://blog.example/render/5", "Converged result".into()),
        ]
    );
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

#[test]
fn nga_keeps_smiley_classes_and_icon_sizes_when_rewriting_images() {
    let page = r#"<table class="postbox"><tr class="postrow">
        <td class="c2"><p class="postcontent">Reply<img class="emoticon" src="/laugh.png" alt="laugh"><img width="24" src="/icon.png" alt="ok"><img src="/photo.jpg" width="800" alt="👍"></p></td>
    </tr></table>"#;
    let out = extract(page, "https://bbs.nga.cn/read.php?tid=1", None).unwrap();
    let d = html_to_document(&out.content_html, &ConvertOptions::default());
    assert_eq!(d.blocks[0].plain_text(), "Reply[laugh][ok]");
    assert!(
        matches!(&d.blocks[1].kind, eddy_model::BlockKind::Image { src, .. }
        if src == "https://bbs.nga.cn/photo.jpg")
    );
}

#[test]
fn nga_thread_extracts_op_floors_quotes_smilies_and_scores() {
    let page = r#"<!doctype html><html><head><title>这猪术也太没脑子了吧 NGA玩家社区</title></head><body>
    <div id="mainmenu">开始 登录</div>
    <div id="m_nav"><div class="nav"><a class="nav_root">N G A</a><a href="/read.php?tid=47987217" class="nav_link">这猪术也太没脑子了吧</a></div></div>
    <div id="m_posts"><div id="m_posts_c">
      <table class="forumbox postbox"><tbody>
        <tr id="post1strow0" class="postrow row2">
          <td class="c1"></td>
          <td class="c2" id="postcontainer0">
            <span id="posterinfo0" class="posterInfoLine">
              <img src="data:image/svg+xml,abc" class="avatar">
              <a href="nuke.php?func=ucp&amp;uid=62831279" id="postauthor0" class="userlink author b">UID:6283<b class="block_txt">1279</b></a>
              <span class="usercol nobr">声望 <span class="userval">持盾卫士</span></span>
            </span>
            <div class="postInfo" id="postInfo0">
              <a class="postinfot postoptswb stxt" id="postoptswb0">#0</a>
              <span id="postdate0" class="postinfot postdatec stxt">2026-11-26 12:16</span>
            </div>
            <span id="postcontentandsubject0">
              <div><h3 id="postsubject0">这猪术也太没脑子了吧</h3></div>
              <p id="postcontent0" class="postcontent ubbcode">我是玩脏牧的<img class="smile_ac" src="https://img4.nga.cn/ngabbs/post/smile/ac18.png" alt="喷"><img src="https://img.nga.cn/attachments/mon_202611/26/a.jpg" alt=""></p>
            </span>
            <h4 class="silver subtitle postbodysubtitle">附件</h4>
            <span id="postattach0"><a class="contentFullWidthButton">显示全部附件</a></span>
          </td>
        </tr>
      </tbody></table>
      <table class="forumbox postbox"><tbody>
        <tr id="post1strow2" class="postrow row1">
          <td class="c1"></td>
          <td class="c2" id="postcontainer2">
            <span id="posterinfo2" class="posterInfoLine">
              <a href="nuke.php?func=ucp&amp;uid=62831279" id="postauthor2" class="userlink author b">UID:6283<b>1279</b></a>
            </span>
            <div class="postInfo" id="postInfo2">
              <a class="postinfot postoptswb stxt" id="postoptswb2">#2</a>
              <span id="postdate2" class="postinfot postdatec stxt">2026-11-26 12:25</span>
            </div>
            <span id="postcontentandsubject2">
              <span id="postcontent2" class="postcontent ubbcode">
                <div class="quote">
                  <a href="/read.php?tid=47987217#pid1" class="block_txt block_txt_c2">+</a>
                  <a href="javascript:void(0)" class="block_txt block_txt_c0">R</a>
                  by <a href="/nuke.php?func=ucp&amp;uid=41290211" class="userlink b">[<b class="block_txt">未</b>央之界]</a>
                  <span class="xtxt silver">(2026-11-26 12:24)</span>不然怎么叫轮椅
                </div>有个手指头就能玩，胜率还高
              </span>
            </span>
            <div class="posterInfoLine posterInfoLineB"><span class="recommendvalue">2</span></div>
          </td>
        </tr>
      </tbody></table>
    </div></div></body></html>"#;

    let out = extract(page, "https://bbs.nga.cn/read.php?tid=47987217", None).unwrap();
    assert_eq!(out.title.as_deref(), Some("这猪术也太没脑子了吧"));
    assert_eq!(out.byline.as_deref(), Some("UID:62831279"));
    assert!(!out.content_html.contains("持盾卫士"));
    assert!(!out.content_html.contains("显示全部附件"));

    let doc = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some("https://bbs.nga.cn/read.php?tid=47987217"),
            title: out.title.as_deref(),
        },
    );
    // Main post keeps inline smiley inside the paragraph and attachment image as block image.
    let op_para = doc
        .blocks
        .iter()
        .find(|b| b.comment_depth == 0 && matches!(b.kind, eddy_model::BlockKind::Paragraph { .. }))
        .unwrap();
    let eddy_model::BlockKind::Paragraph { runs } = &op_para.kind else {
        panic!()
    };
    assert!(
        runs.iter().any(|r| r.image.as_deref()
            == Some("https://img4.nga.cn/ngabbs/post/smile/ac18.png")
            && r.text == "喷"),
        "{runs:?}"
    );
    assert!(doc.blocks.iter().any(|b| b.comment_depth == 0
        && matches!(&b.kind, eddy_model::BlockKind::Image { src, .. } if src == "https://img.nga.cn/attachments/mon_202611/26/a.jpg")));

    // Floor #2 is marked OP with floor, time, and +2 score; quote has quote_depth=1 without "+ R".
    let header = doc
        .blocks
        .iter()
        .find(|b| matches!(b.kind, eddy_model::BlockKind::CommentHeader { .. }))
        .unwrap();
    assert_eq!(header.comment_depth, 1);
    assert_eq!(
        header.kind,
        eddy_model::BlockKind::CommentHeader {
            author: "UID:62831279".into(),
            is_op: true,
            floor: Some("#2".into()),
            time: Some("2026-11-26 12:25".into()),
            score: Some("+2".into()),
        }
    );
    assert!(doc.blocks.iter().any(|b| b.comment_depth == 1
        && b.quote_depth == 1
        && b.plain_text().contains("不然怎么叫轮椅")
        && !b.plain_text().contains("+ R")));
    assert!(doc.blocks.iter().any(|b| b.comment_depth == 1
        && b.quote_depth == 0
        && b.plain_text().contains("有个手指头就能玩")));
}

#[test]
fn hacker_news_extracts_nesting_quotes_and_strips_chrome() {
    let page = r##"<!doctype html><html><head><title>Tell HN: Test | Hacker News</title></head><body>
    <table class="fatitem"><tbody>
      <tr class="athing submission" id="100">
        <td class="title"><span class="titleline"><a href="https://example.org/paper">Tell HN: Test</a></span></td>
      </tr>
      <tr><td class="subtext"><span class="subline">
        <span class="score">249 points</span> by <a href="user?id=dang">dang</a>
        <span class="age"><a href="item?id=100">7 hours ago</a></span> | <a href="item?id=100">91 comments</a>
      </span></td></tr>
      <tr><td><div class="toptext">Opening context paragraph.</div></td></tr>
    </tbody></table>
    <table class="comment-tree"><tbody>
      <tr class="athing comtr" id="101"><td><table><tr>
        <td class="ind" indent="0"><img src="s.gif" width="0"></td>
        <td class="default">
          <div><span class="comhead"><a href="user?id=alice">alice</a> <span class="age"><a href="item?id=101">2 hours ago</a></span><span class="navs"> | <a href="#102">next</a> <a class="togg">[–]</a></span></span></div>
          <div class="comment"><div class="commtext">Top level comment.<p>Second paragraph.</p></div><div class="reply"><p><font><u><a href="reply?id=101">reply</a></u></font></p></div></div>
        </td>
      </tr></table></td></tr>
      <tr class="athing comtr" id="102"><td><table><tr>
        <td class="ind" indent="1"><img src="s.gif" width="40"></td>
        <td class="default">
          <div><span class="comhead"><a href="user?id=dang">dang</a> <span class="age"><a href="item?id=102">1 hour ago</a></span><span class="navs"> | <a href="#101">parent</a></span></span></div>
          <div class="comment"><div class="commtext">&gt; Top level comment.<p>OP replies here.</p></div><div class="reply"><a href="reply?id=102">reply</a></div></div>
        </td>
      </tr></table></td></tr>
      <tr class="athing comtr" id="103"><td><table><tr>
        <td class="ind" indent="2"><img src="s.gif" width="80"></td>
        <td class="default">
          <div><span class="comhead"><a href="user?id=bob">bob</a> <span class="age"><a href="item?id=103">30 minutes ago</a></span></span></div>
          <div class="comment"><div class="commtext">[dead]</div></div>
        </td>
      </tr></table></td></tr>
    </tbody></table></body></html>"##;

    let out = extract(page, "https://news.ycombinator.com/item?id=100", None).unwrap();
    assert_eq!(out.title.as_deref(), Some("Tell HN: Test"));
    assert!(!out.content_html.contains("reply?id="));
    assert!(!out.content_html.contains("[–]"));

    let doc = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some("https://news.ycombinator.com/item?id=100"),
            title: out.title.as_deref(),
        },
    );
    let headers: Vec<_> = doc
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            eddy_model::BlockKind::CommentHeader { author, is_op, .. } => {
                Some((b.comment_depth, author.as_str(), *is_op))
            }
            _ => None,
        })
        .collect();
    // Leaf [dead] comment is skipped; alice is depth 1, dang (OP) is depth 2.
    assert_eq!(headers, vec![(1, "alice", false), (2, "dang", true)]);
    // Quoted `>` line in dang's comment became a blockquote at comment_depth=2, quote_depth=1.
    assert!(doc.blocks.iter().any(|b| b.comment_depth == 2
        && b.quote_depth == 1
        && b.plain_text() == "Top level comment."));
    // Translation skips CommentHeader blocks.
    let segs = eddy_doc::translation_segments(&doc);
    assert!(
        segs.iter()
            .all(|s| s.text != "alice" && s.text != "dang (OP)")
    );
}

#[test]
fn v2ex_reddit_and_lobsters_threads_extract_structured_comments() {
    let v2ex = r#"<html><head><title>Rust 问题 - V2EX</title></head><body><div id="Main">
      <div class="box">
        <div class="header"><h1>Rust 问题</h1><small class="gray"><a href="/member/alice">alice</a></small></div>
        <div class="cell"><div class="topic_content"><p>主贴内容在这里。</p></div></div>
        <div class="subtle"><span class="fade">第 1 条附言</span><div class="topic_content">补充说明。</div></div>
      </div>
      <div class="box">
        <div class="cell" id="r_1"><strong><a class="dark" href="/member/bob">bob</a></strong><span class="ago">10 分钟前</span><span class="small fade">♥ 3</span><span class="no">1</span><div class="reply_content">很好的问题。</div></div>
      </div>
    </div></body></html>"#;
    let out = extract(v2ex, "https://v2ex.com/t/12345", None).unwrap();
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    assert!(doc.blocks.iter().any(|b| matches!(
        &b.kind,
        eddy_model::BlockKind::CommentHeader { author, floor: Some(f), score: Some(s), .. }
        if author == "bob" && f == "#1" && s == "♥ 3"
    )));

    let reddit = r#"<html><body>
      <shreddit-post post-title="Ask Reddit" author="opuser" score="99" comment-count="2">
        <div slot="text-body"><p>Post body text.</p></div>
      </shreddit-post>
      <shreddit-comment author="c1" depth="0" score="12"><div slot="comment"><p>First reply.</p></div>
        <shreddit-comment author="opuser" depth="1" score="5"><div slot="comment"><p>OP follow-up.</p></div></shreddit-comment>
      </shreddit-comment>
    </body></html>"#;
    let out = extract(
        reddit,
        "https://www.reddit.com/r/rust/comments/abc/ask/",
        None,
    )
    .unwrap();
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    let headers: Vec<_> = doc
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            eddy_model::BlockKind::CommentHeader { author, is_op, .. } => {
                Some((b.comment_depth, author.as_str(), *is_op))
            }
            _ => None,
        })
        .collect();
    assert_eq!(headers, vec![(1, "c1", false), (2, "opuser", true)]);

    let lobsters = r#"<html><body>
      <div class="story_liner"><div class="link"><a class="u-url" href="https://example.com/a">A Story</a></div><div class="byline"><a class="u-author" href="/~carol">carol</a></div></div>
      <ol class="comments comments1"><li class="comments_subtree">
        <div class="comment"><div class="byline"><a href="/~dave">dave</a></div><div class="comment_text"><p>Nice post.</p></div></div>
        <ol class="comments"><li class="comments_subtree">
          <div class="comment"><div class="byline"><a href="/~carol" class="op">carol</a></div><div class="comment_text"><p>Thanks!</p></div></div>
        </li></ol>
      </li></ol>
    </body></html>"#;
    let out = extract(lobsters, "https://lobste.rs/s/xyz/a_story", None).unwrap();
    let doc = html_to_document(&out.content_html, &ConvertOptions::default());
    let headers: Vec<_> = doc
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            eddy_model::BlockKind::CommentHeader { author, is_op, .. } => {
                Some((b.comment_depth, author.as_str(), *is_op))
            }
            _ => None,
        })
        .collect();
    assert_eq!(headers, vec![(1, "dave", false), (2, "carol", true)]);
}

#[test]
fn mathjax_v4_svg_container_recovers_tex_from_assistive_mathml() {
    let filler: String = (0..10)
        .map(|i| {
            format!(
                "<p>Filler paragraph {i} with enough words to look like an article body for readability scoring.</p>"
            )
        })
        .collect();
    let page = format!(
        r##"<html><head><title>Roughness</title></head><body><main><h1>Roughness</h1>{filler}
        <p class="math">
          <mjx-container class="MathJax" jax="SVG" display="true">
            <svg><use xlink:href="#MJX-1"></use></svg>
            <mjx-assistive-mml display="block"><math xmlns="http://www.w3.org/1998/Math/MathML" display="block">
              <mi>D</mi><mo stretchy="false">(</mo><mover><mi>m</mi><mo stretchy="false">→</mo></mover><mo stretchy="false">)</mo>
              <mo>=</mo>
              <mfrac><mrow><msubsup><mi>α</mi><mi>g</mi><mn>2</mn></msubsup></mrow><mi>π</mi></mfrac>
            </math></mjx-assistive-mml>
          </mjx-container>
        </p>
        <p>Where <mjx-container class="MathJax" jax="SVG"><svg><use xlink:href="#MJX-2"></use></svg><mjx-assistive-mml display="inline"><math><mover><mi>n</mi><mo>→</mo></mover></math></mjx-assistive-mml></mjx-container> is the macrosurface normal and <mjx-container class="MathJax" jax="SVG"><svg></svg><mjx-assistive-mml><math><mi>x</mi><mo>&gt;</mo><mn>0</mn></math></mjx-assistive-mml></mjx-container> holds.</p>
        </main></body></html>"##
    );
    let out = extract(&page, "http://gpfault.net/posts/roughness.html", None).unwrap();
    let doc = html_to_document(
        &out.content_html,
        &ConvertOptions {
            base_url: Some("http://gpfault.net/posts/roughness.html"),
            title: out.title.as_deref(),
        },
    );
    assert!(
        doc.blocks.iter().any(|b| matches!(
            &b.kind,
            eddy_model::BlockKind::Math { tex } if tex.contains(r"\vec{m}") && tex.contains(r"\frac") && tex.contains(r"\alpha")
        )),
        "{:?}",
        doc.blocks
    );
    let para = doc
        .blocks
        .iter()
        .find(|b| b.plain_text().starts_with("Where"))
        .unwrap();
    let eddy_model::BlockKind::Paragraph { runs } = &para.kind else {
        panic!()
    };
    let maths: Vec<&str> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(maths, vec![r"\vec{n}", "x>0"]);
}
