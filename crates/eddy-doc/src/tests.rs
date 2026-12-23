use eddy_model::{BlockKind, Document, MediaKind, Position, TokenClass, style};

use super::*;

fn doc(html: &str) -> Document {
    html_to_document(
        html,
        &ConvertOptions {
            base_url: Some("https://example.com/post/1"),
            title: Some("Hello World"),
        },
    )
}

fn kinds(d: &Document) -> Vec<&'static str> {
    d.blocks.iter().map(|b| b.kind.tag()).collect()
}

#[test]
fn keeps_semantic_structure_and_drops_unsafe_markup() {
    let d = doc(r#"
        <h1>Hello World</h1>
        <p>Intro <strong>bold</strong> and <em>it</em> <a href="/x">link</a> <a href="javascript:alert(1)">bad</a></p>
        <script>alert(1)</script><style>p{}</style>
        <form><input value="x"></form>
        <h2>Section</h2>
        <hr>
    "#);
    assert_eq!(kinds(&d), ["paragraph", "heading", "rule"]);
    let BlockKind::Paragraph { runs } = &d.blocks[0].kind else {
        panic!()
    };
    let text: String = runs.iter().map(|r| r.text.as_str()).collect();
    assert_eq!(text, "Intro bold and it link bad");
    assert!(
        runs.iter()
            .any(|r| r.text == "bold" && r.style & style::BOLD != 0)
    );
    assert!(
        runs.iter()
            .any(|r| r.text == "link" && r.link.as_deref() == Some("https://example.com/x"))
    );
    assert!(
        runs.iter()
            .all(|r| r.link.as_deref().is_none_or(|l| l.starts_with("https://")))
    );
}

#[test]
fn archive_references_resolve_only_inside_an_archive() {
    let html = r#"<p><a href="/OEBPS/ch2.xhtml#n1">note</a></p><img src="/OEBPS/img/a%20b.png" alt="A">
        <p><a href="epub://other/x.xhtml">elsewhere</a></p>"#;
    let d = html_to_document(
        html,
        &ConvertOptions {
            base_url: Some("epub://abc/OEBPS/ch1.xhtml"),
            title: None,
        },
    );
    let BlockKind::Paragraph { runs } = &d.blocks[0].kind else {
        panic!()
    };
    assert_eq!(
        runs[0].link.as_deref(),
        Some("epub://abc/OEBPS/ch2.xhtml#n1")
    );
    assert!(
        matches!(&d.blocks[1].kind, BlockKind::Image { src, .. } if src == "epub://abc/OEBPS/img/a%20b.png")
    );
    // A web page cannot point into a book.
    let web =
        doc(r#"<p><a href="epub://abc/OEBPS/ch2.xhtml">x</a></p><img src="epub://abc/a.png">"#);
    assert!(
        web.blocks
            .iter()
            .all(|b| !matches!(b.kind, BlockKind::Image { .. }))
    );
    let BlockKind::Paragraph { runs } = &web.blocks[0].kind else {
        panic!()
    };
    assert!(runs.iter().all(|r| r.link.is_none()));
}

#[test]
fn pdf_images_resolve_only_inside_their_pdf() {
    let d = html_to_document(
        r#"<figure><img src="2/7" width="900" height="600"><figcaption>Figure 1</figcaption></figure>"#,
        &ConvertOptions {
            base_url: Some("pdf://abc/"),
            title: None,
        },
    );
    assert!(
        matches!(&d.blocks[0].kind, BlockKind::Image { src, .. } if src == "pdf://abc/2/7"),
        "{:?}",
        d.blocks
    );
    assert_eq!(d.blocks[0].plain_text(), "Figure 1");
    let web = doc(r#"<p>x</p><img src="pdf://abc/2/7">"#);
    assert!(
        web.blocks
            .iter()
            .all(|b| !matches!(b.kind, BlockKind::Image { .. }))
    );
    // Nor can a book reach into a PDF.
    let book = html_to_document(
        r#"<img src="pdf://abc/2/7">"#,
        &ConvertOptions {
            base_url: Some("epub://book/ch1.xhtml"),
            title: None,
        },
    );
    assert!(book.blocks.is_empty());
}

#[test]
fn nested_lists_quotes_and_continuations() {
    let d = doc(
        "<ol start=3><li>one</li><li>two<ul><li>inner</li></ul><p>more</p></li></ol><blockquote><p>q</p><blockquote>qq</blockquote></blockquote>",
    );
    let items: Vec<_> = d
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            BlockKind::ListItem {
                ordered,
                depth,
                index,
                marker,
                ..
            } => Some((*ordered, *depth, *index, *marker, b.plain_text())),
            _ => None,
        })
        .collect();
    assert_eq!(
        items,
        vec![
            (true, 0, 3, true, "one".into()),
            (true, 0, 4, true, "two".into()),
            (false, 1, 1, true, "inner".into()),
            (true, 0, 4, false, "more".into()),
        ]
    );
    let quotes: Vec<_> = d
        .blocks
        .iter()
        .filter(|b| b.quote_depth > 0)
        .map(|b| (b.quote_depth, b.plain_text()))
        .collect();
    assert_eq!(quotes, vec![(1, "q".into()), (2, "qq".into())]);
}

#[test]
fn code_blocks_keep_whitespace_and_get_highlighted() {
    let d = doc(
        "<pre><code class=\"language-rust\">fn main() {\n    // hi\n    let x = \"s\";\n}</code></pre>",
    );
    let BlockKind::Code {
        language,
        text,
        highlights,
    } = &d.blocks[0].kind
    else {
        panic!("{:?}", d.blocks)
    };
    assert_eq!(language.as_deref(), Some("rust"));
    assert!(text.contains("\n    // hi\n"));
    assert!(highlights.iter().any(|h| h.class == TokenClass::Comment));
    assert!(
        highlights
            .iter()
            .any(|h| h.class == TokenClass::Keyword || h.class == TokenClass::Type)
    );
    assert!(highlights.iter().any(|h| h.class == TokenClass::String));
}

#[test]
fn code_blocks_without_a_language_are_highlighted_as_the_one_they_look_like() {
    let d = doc(
        "<pre>import os\n\ndef main():\n    for name in os.listdir('.'):\n        print(name)\n</pre>
         <pre><code class=\"language-bento\">fn main(px: Pixel) -> Color {\n    let corner = px.uv.x * px.uv.y;\n    return { f32x4 { px.uv, glow, 1.0 } };\n}</code></pre>
         <pre>just some words here, nothing more to see</pre>",
    );
    let code = |i: usize| match &d.blocks[i].kind {
        BlockKind::Code {
            language,
            highlights,
            ..
        } => (language.clone(), highlights.len()),
        other => panic!("{other:?}"),
    };
    // Guessed: the guess becomes the block's language.
    let (lang, spans) = code(0);
    assert_eq!(lang.as_deref(), Some("python"));
    assert!(spans > 0);
    // Declared but unknown: the declaration stays, the colors come from the
    // nearest grammar.
    let (lang, spans) = code(1);
    assert_eq!(lang.as_deref(), Some("bento"));
    assert!(spans > 0);
    // Nothing fits: plain.
    assert_eq!(code(2), (None, 0));
}

#[test]
fn formulas_from_katex_mathjax_and_raw_tex() {
    let katex = r#"<p>Energy <span class="katex"><span class="katex-mathml"><math><semantics><mrow><mi>E</mi></mrow><annotation encoding="application/x-tex">E=mc^2</annotation></semantics></math></span><span class="katex-html" aria-hidden="true">E=mc2</span></span> holds.</p>
        <span class="katex-display"><span class="katex"><span class="katex-mathml"><math><annotation encoding="application/x-tex">\int_0^1 f(x)\,dx</annotation></math></span></span></span>
        <p><script type="math/tex">\alpha</script> and <span class="MathJax_Preview">a</span><script type="math/tex; mode=display">\sum_i x_i</script></p>
        <p>Raw $x^2$ inline, costs $5 and $10, and \(\beta\).</p>
        <p>$$L_o = \int L_i \cos\theta$$</p>"#;
    let d = doc(katex);
    let BlockKind::Paragraph { runs } = &d.blocks[0].kind else {
        panic!()
    };
    assert!(runs.iter().any(|r| r.math && r.text == "E=mc^2"));
    assert!(!d.blocks[0].plain_text().contains("E=mc2 "));
    assert!(matches!(&d.blocks[1].kind, BlockKind::Math { tex } if tex == "\\int_0^1 f(x)\\,dx"));
    assert!(
        d.blocks
            .iter()
            .any(|b| matches!(&b.kind, BlockKind::Math { tex } if tex == "\\sum_i x_i"))
    );
    let raw = d
        .blocks
        .iter()
        .find(|b| b.plain_text().starts_with("Raw"))
        .unwrap();
    let BlockKind::Paragraph { runs } = &raw.kind else {
        panic!()
    };
    let math: Vec<_> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(math, ["x^2", "\\beta"]);
    assert!(raw.plain_text().contains("costs $5 and $10"));
    assert!(
        matches!(&d.blocks.last().unwrap().kind, BlockKind::Math { tex } if tex == "L_o = \\int L_i \\cos\\theta")
    );
}

#[test]
fn display_math_inside_text_splits_the_paragraph() {
    let d = doc(
        r"<p>The estimator is \[F_N = \frac{1}{N}\sum f(X_i)\], where N is the count.</p><dl><dd>\[L = \int f\],</dd></dl>",
    );
    let kinds: Vec<_> = d.blocks.iter().map(|b| b.kind.tag()).collect();
    assert_eq!(kinds, ["paragraph", "math", "paragraph", "math"]);
    assert_eq!(d.blocks[0].plain_text(), "The estimator is");
    assert_eq!(d.blocks[2].plain_text(), ", where N is the count.");
    assert!(d.blocks.iter().all(|b| {
        b.kind
            .runs()
            .is_none_or(|r| r.iter().all(|r| r.style < (1 << 15)))
    }));
}

#[test]
fn delayed_images_replace_only_missing_or_placeholder_sources() {
    let d = doc(r#"
        <img data-delayed-url="/image/1">
        <img src="data:image/gif;base64,R0" data-delayed-url="/image/2">
        <img src="/image/3" data-delayed-url="/other">
        <img data-delayed-url="javascript:alert(1)">
    "#);
    let sources: Vec<_> = d
        .blocks
        .iter()
        .map(|block| match &block.kind {
            BlockKind::Image { src, .. } => src.as_str(),
            _ => panic!("expected image"),
        })
        .collect();
    assert_eq!(
        sources,
        [
            "https://example.com/image/1",
            "https://example.com/image/2",
            "https://example.com/image/3",
        ]
    );
}

#[test]
fn wordpress_feed_emojis_stay_in_paragraphs_with_or_without_styles() {
    let src = "https://s.w.org/images/core/emoji/15.0.3/svg/1f602.svg";
    for attrs in [
        r#"class="wp-smiley" style="height: 1em; max-height: 1em;""#,
        "",
    ] {
        let img = format!(r#"<img src="{src}" alt="😂" {attrs} />"#);
        let d = doc(&format!("<p>小众软件{img}推荐</p><p>{img}</p>"));
        assert_eq!(kinds(&d), ["paragraph", "paragraph"]);
        for (block, index, count) in [(&d.blocks[0], 1, 3), (&d.blocks[1], 0, 1)] {
            let BlockKind::Paragraph { runs } = &block.kind else {
                panic!()
            };
            assert_eq!(runs.len(), count);
            assert_eq!(runs[index].image.as_deref(), Some(src));
            assert_eq!(runs[index].text, "😂");
        }
    }
}

#[test]
fn emoji_urls_and_short_emoji_alt_text_work_independently() {
    for src in [
        "https://s.w.org/images/core/emoji/15.0.3/svg/1f602.svg",
        "/wp-includes/images/smilies/icon_smile.gif",
        "/emojis/fire.png",
        "/Twemoji/assets/72x72/1f602.png",
        "https://twemoji.maxcdn.com/v/latest/svg/1f602.svg",
        "https://cdn.jsdelivr.net/gh/twitter/twemoji@14.0.2/assets/svg/1f602.svg",
    ] {
        let d = doc(&format!(r#"<p><img src="{src}"></p>"#));
        assert_eq!(kinds(&d), ["paragraph"], "{src}");
    }
    for alt in ["👍", "😂🎉", "❤️", "👩🏽‍💻", "🏳️‍🌈👍🏻", "🇨🇳🇺🇸"]
    {
        let d = doc(&format!(r#"<p><img src="/x" alt="{alt}" width="96"></p>"#));
        assert_eq!(kinds(&d), ["paragraph"], "{alt}");
    }
}

#[test]
fn small_icons_need_surrounding_text() {
    for attrs in [
        r#"width="48" height="48""#,
        r#"width="36px""#,
        r#"height="24""#,
        r#"width="48" style="height: 24px""#,
        r#"style="height: 1.2em !important""#,
        r#"style="max-height: 36px""#,
    ] {
        let d = doc(&format!(
            r#"
            <p>Click<img src="/icon" {attrs}></p>
            <p><a href="/link"><img src="/icon" {attrs}></a> <strong>Read more</strong></p>
        "#
        ));
        assert_eq!(kinds(&d), ["paragraph", "paragraph"], "{attrs}");
        let BlockKind::Paragraph { runs } = &d.blocks[1].kind else {
            panic!()
        };
        assert_eq!(runs[0].image.as_deref(), Some("https://example.com/icon"));
        assert_eq!(runs[0].link.as_deref(), Some("https://example.com/link"));
    }
    let d = doc(r#"
        <p><img src="/diagram" width="24" height="24"> </p>
        <p><img src="/chart" style="height: 24px"></p>
        <figure><img src="/legend" width="32">Key<figcaption>Legend</figcaption></figure>
        <p>Next paragraph</p>
    "#);
    assert_eq!(
        kinds(&d),
        ["image", "image", "image", "paragraph", "paragraph"]
    );
    assert_eq!(d.blocks[2].plain_text(), "Legend");
}

#[test]
fn ordinary_photos_and_large_images_remain_blocks() {
    for attrs in [
        "",
        r#"alt="图1""#,
        r#"alt="A""#,
        r#"alt="12""#,
        r#"alt="图😂""#,
        r#"alt="😂😂😂""#,
        r#"alt="😂" width="800""#,
        r#"alt="🎉" height="97""#,
        r#"width="49" height="16""#,
        r#"width="100%" height="16""#,
        r#"height="37""#,
        r#"style="line-height: 1em; height: 160px""#,
    ] {
        let d = doc(&format!(
            r#"<p>Before<img src="/photo.jpg?from=/emoji/" {attrs}>after</p>"#
        ));
        assert_eq!(kinds(&d), ["paragraph", "image", "paragraph"], "{attrs}");
    }
}

#[test]
fn images_figures_tables_and_media() {
    let d = doc(r#"
        <figure><img data-src="/a.png" src="data:image/gif;base64,R0" alt="A" width="640"><figcaption>Caption <em>here</em></figcaption></figure>
        <img src="https://t.example/pixel.gif" width="1" height="1">
        <img srcset="/s.png 320w, /l.png 1280w" src="placeholder.png">
        <table><thead><tr><th>k</th><th>v</th></tr></thead><tbody><tr><td>a</td><td colspan="2">b</td></tr></tbody></table>
        <table><tr><td><p>layout only</p></td></tr></table>
        <video poster="/p.jpg"><source src="/v.mp4"></video>
        <iframe src="https://www.youtube.com/embed/xyz" title="yt"></iframe>
    "#);
    let BlockKind::Image {
        src,
        alt,
        width,
        caption,
        ..
    } = &d.blocks[0].kind
    else {
        panic!("{:?}", d.blocks[0])
    };
    assert_eq!(src, "https://example.com/a.png");
    assert_eq!(alt, "A");
    assert_eq!(*width, Some(640));
    assert_eq!(eddy_model::runs_plain_text(caption), "Caption here");
    assert!(
        matches!(&d.blocks[1].kind, BlockKind::Image { src, .. } if src == "https://example.com/l.png")
    );
    let BlockKind::Table { rows } = &d.blocks[2].kind else {
        panic!("{:?}", d.blocks[2])
    };
    assert_eq!(rows.len(), 2);
    assert!(rows[0].cells[0].header);
    assert_eq!(rows[1].cells[1].colspan, 2);
    assert!(matches!(&d.blocks[3].kind, BlockKind::Paragraph { .. }));
    assert!(
        matches!(&d.blocks[4].kind, BlockKind::Media { media: MediaKind::Video, src, poster: Some(_), .. } if src == "https://example.com/v.mp4")
    );
    assert!(matches!(
        &d.blocks[5].kind,
        BlockKind::Media {
            media: MediaKind::Embed,
            ..
        }
    ));
}

/// A comment thread laid out with tables, the way Hacker News does it:
/// each comment is a one-row table whose last cell holds the paragraphs.
/// It reads as paragraphs, one comment after another, not as a grid.
#[test]
fn layout_tables_read_as_their_paragraphs() {
    let d = doc(r#"
        <table class="comment-tree">
          <tr><td>
            <table><tr>
              <td class="ind" indent="0"><img src="s.gif" height="1" width="0"></td>
              <td class="votelinks"><a href="vote?id=1"><div class="votearrow"></div></a></td>
              <td class="default">
                <div class="comhead"><a href="user?id=ann">ann</a> <span>2 hours ago</span></div><br>
                <div class="comment"><span class="commtext"><p>First point.</p><p>Second point.</p></span></div>
              </td>
            </tr></table>
          </td></tr>
          <tr><td>
            <table><tr>
              <td class="ind" indent="1"><img src="s.gif" height="1" width="40"></td>
              <td class="votelinks"></td>
              <td class="default"><div class="comment"><span class="commtext">A reply.</span></div></td>
            </tr></table>
          </td></tr>
        </table>
        <table><tr><td>Left column</td><td>Right column</td></tr></table>
        <table><tr><td>k1</td><td>v1</td></tr><tr><td>k2</td><td>v2</td></tr></table>
    "#);
    let texts: Vec<String> = d
        .blocks
        .iter()
        .map(|b| match &b.kind {
            BlockKind::Paragraph { runs } => eddy_model::runs_plain_text(runs),
            BlockKind::Table { rows } => format!("table {}x{}", rows.len(), rows[0].cells.len()),
            other => panic!("{other:?}"),
        })
        .collect();
    assert_eq!(
        texts,
        [
            "ann 2 hours ago",
            "First point.",
            "Second point.",
            "A reply.",
            // One row: layout, but its cells stay apart.
            "Left column",
            "Right column",
            // A real grid of plain values.
            "table 2x2",
        ]
    );
}

#[test]
fn block_ids_are_stable_across_unrelated_edits() {
    let a = doc("<p>First paragraph.</p><p>Second paragraph.</p><p>Repeated</p><p>Repeated</p>");
    let b = doc(
        "<p>First paragraph, edited.</p><p>Second paragraph.</p><p>Repeated</p><p>Repeated</p>",
    );
    assert_ne!(a.blocks[0].id, b.blocks[0].id);
    assert_eq!(a.blocks[1].id, b.blocks[1].id);
    assert_ne!(a.blocks[2].id, a.blocks[3].id);
    assert!(a.blocks[3].id.ends_with("-2"));
}

#[test]
fn heading_permalinks_are_dropped() {
    let d = doc(
        "<h2>Argument Passing<a class=\"headerlink\" href=\"#arg\">¶</a></h2><h3>Install <a href=\"#install\">#</a></h3><p>See <a href=\"#x\">section 2</a>.</p>",
    );
    assert_eq!(d.blocks[0].plain_text(), "Argument Passing");
    assert_eq!(d.blocks[1].plain_text(), "Install");
    assert_eq!(d.blocks[2].plain_text(), "See section 2.");
}

#[test]
fn bare_text_and_br_become_paragraph_text() {
    let d = doc("Line one<br>line two\n\n  spaced   out");
    assert_eq!(d.blocks.len(), 1);
    assert_eq!(d.blocks[0].plain_text(), "Line one\nline two spaced out");
}

#[test]
fn source_line_breaks_between_chinese_leave_no_space() {
    let d = doc("<p>又是一年\n  过去了。\n而我 也<b>同往年\n</b>一样，use\nRust 写\n代码</p>");
    assert_eq!(
        d.blocks[0].plain_text(),
        "又是一年过去了。而我 也同往年一样，use Rust 写代码"
    );
}

#[test]
fn translation_segments_cover_text_blocks() {
    let d = doc(
        "<h2>Title</h2><p>Body with $x$ math.</p><figure><img src='/i.png'><figcaption>Cap</figcaption></figure><pre>code</pre><p>123</p>",
    );
    let segs = translation_segments(&d);
    assert_eq!(segs.len(), 3);
    assert_eq!(segs[1].text, "Body with $x$ math.");
    assert!(segs[2].id.ends_with("#caption"));
}

#[test]
fn locator_round_trip_and_remap_across_versions() {
    let feed = doc("<p>Short teaser about rendering.</p><p>Read more…</p>");
    let full = doc(
        "<p>Intro added by the full text.</p><p>Short teaser about rendering.</p><p>The path tracer accumulates radiance over many samples per pixel.</p><p>End.</p>",
    );
    let target = &full.blocks[2];
    let loc = locator_at(&full, "full", &target.id, 9).unwrap();
    assert!(loc.quote.exact.starts_with("tracer"));
    assert!(loc.progression > 0.2 && loc.progression < 0.9);

    // Same version: unchanged.
    assert_eq!(remap_locator(&full, "full", &loc), loc);

    // Block missing in another version, but quote present after an edit.
    let edited = doc(
        "<p>Intro.</p><p>Note: The path tracer accumulates radiance over many samples per pixel.</p>",
    );
    let moved = remap_locator(&edited, "edited", &loc);
    let Position::Block { block_id, offset } = &moved.position else {
        panic!()
    };
    assert_eq!(block_id, &edited.blocks[1].id);
    assert_eq!(*offset, 15);

    // Feed version anchor carried into full text by block ID.
    let teaser = locator_at(&feed, "feed", &feed.blocks[0].id, 6).unwrap();
    let carried = remap_locator(&full, "full", &teaser);
    assert!(
        matches!(&carried.position, Position::Block { block_id, offset: 6 } if block_id == &full.blocks[1].id)
    );
}

#[test]
fn offsets_are_utf16_and_inline_math_counts_as_one_unit() {
    let d = doc(
        "<p>𝛼 then <span class=\"katex\"><annotation encoding=\"application/x-tex\">x</annotation></span> then 中文</p>",
    );
    let text = d.blocks[0].layout_text();
    assert_eq!(text, "𝛼 then \u{FFFC} then 中文");
    assert_eq!(eddy_model::utf16_len(&text), 2 + 6 + 1 + 6 + 2);
    let loc = locator_at(&d, "h", &d.blocks[0].id, 9).unwrap();
    assert!(loc.quote.exact.starts_with(" then 中文"));
}

#[test]
fn a_translation_keeps_its_formulas_as_math_runs() {
    let runs = translated_runs(
        "若 $f(x')$ 在区间 $[a,b]$ 上连续，则 $$E[X] = \\mu$$ 成立；花费 $5 或 $10。",
    );
    let maths: Vec<&str> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(maths, vec!["f(x')", "[a,b]", "E[X] = \\mu"]);
    let text: String = runs
        .iter()
        .filter(|r| !r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert!(text.contains("花费 $5 或 $10。"), "{text}");
}

#[test]
fn latexml_figures_svgs_and_equation_tables_convert_cleanly() {
    let html = r#"
        <figure class="ltx_figure">
          <table class="ltx_tabular ltx_guessed_headers">
            <tr><th>Before</th><th>After</th></tr>
            <tr>
              <td><svg width="340" height="185"><foreignObject width="340" height="185"><img src="2611.25265v2/fig/a.png" width="340" height="185" alt="A"></foreignObject></svg><svg class="ltx_picture" width="40" height="12"><foreignObject width="40" height="12"><span>0.24 px</span></foreignObject></svg></td>
              <td><svg width="340" height="185"><foreignObject width="340" height="185"><img src="2611.25265v2/fig/b.png" width="340" height="185" alt="B"></foreignObject></svg></td>
            </tr>
          </table>
          <figcaption>Figure 1: Comparison.</figcaption>
        </figure>
        <figure class="ltx_figure">
          <svg viewBox="0 0 320 180" width="320" height="180">
            <path d="M 0 0 L 100 100"/>
            <foreignObject width="20" height="10" transform="matrix(1 0 0 -1 0 10)">
              <math><semantics><msup><mi>π</mi><mrow><mo>−</mo><mn>1</mn></mrow></msup><annotation encoding="application/x-tex">\pi^{-1}</annotation></semantics></math>
            </foreignObject>
          </svg>
          <figcaption>Figure 2: Diagram.</figcaption>
        </figure>
        <table class="ltx_equation ltx_eqn_table">
          <tr>
            <td class="ltx_eqn_center_padleft"></td>
            <td class="ltx_eqn_cell"><math display="block"><semantics><mi>x</mi><annotation encoding="application/x-tex">\Phi(\bm{u})\coloneqq 1</annotation></semantics></math></td>
            <td class="ltx_eqn_cell ltx_eqn_eqno"><span class="ltx_tag_equation">(1)</span></td>
          </tr>
        </table>
        <table class="ltx_equationgroup ltx_eqn_align ltx_eqn_table">
          <tr>
            <td class="ltx_eqn_center_padleft"></td>
            <td class="ltx_td ltx_eqn_cell"><math display="inline"><semantics><mi>x</mi><annotation encoding="application/x-tex">\displaystyle x_d</annotation></semantics></math></td>
            <td class="ltx_td ltx_eqn_cell"><math display="inline"><semantics><mi>y</mi><annotation encoding="application/x-tex">\displaystyle = a</annotation></semantics></math></td>
            <td class="ltx_eqn_center_padright"></td>
            <td class="ltx_eqn_cell ltx_eqn_eqno">(2)</td>
          </tr>
          <tr>
            <td class="ltx_eqn_center_padleft"></td>
            <td class="ltx_td ltx_eqn_cell"><math display="inline"><semantics><mi>y</mi><annotation encoding="application/x-tex">\displaystyle y_d</annotation></semantics></math></td>
            <td class="ltx_td ltx_eqn_cell"><math display="inline"><semantics><mi>b</mi><annotation encoding="application/x-tex">\displaystyle = b</annotation></semantics></math></td>
            <td class="ltx_eqn_center_padright"></td>
          </tr>
        </table>
        <table>
          <tr><th>Lens</th><th>Aperture</th></tr>
          <tr><td>Sigma</td><td>\(f/4\)</td></tr>
        </table>
    "#;
    let d = html_to_document(
        html,
        &ConvertOptions {
            base_url: Some("https://arxiv.org/html/2611.25265v2"),
            title: None,
        },
    );
    let images: Vec<(&str, String)> = d
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            BlockKind::Image { src, caption, .. } => {
                Some((src.as_str(), eddy_model::runs_plain_text(caption)))
            }
            _ => None,
        })
        .collect();
    assert_eq!(images.len(), 1, "{images:?}");
    assert!(images[0].0.starts_with("data:image/svg+xml;base64,"));
    assert_eq!(images[0].1, "Figure 2: Diagram.");
    // Decoded SVG replaces foreignObject with readable text and drops TeX annotation.
    let raw_svg = base64::Engine::decode(
        &base64::engine::general_purpose::STANDARD,
        images[0]
            .0
            .strip_prefix("data:image/svg+xml;base64,")
            .unwrap(),
    )
    .unwrap();
    let svg_str = String::from_utf8(raw_svg).unwrap();
    assert!(svg_str.contains("π⁻¹"), "{svg_str}");
    assert!(!svg_str.contains("\\pi^{-1}"), "{svg_str}");

    let maths: Vec<&str> = d
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            BlockKind::Math { tex } => Some(tex.as_str()),
            _ => None,
        })
        .collect();
    assert_eq!(
        maths,
        vec![
            r"\Phi(\bm{u})\coloneqq 1\tag*{(1)}",
            r"\begin{aligned} \displaystyle x_d & \displaystyle = a \\ \displaystyle y_d & \displaystyle = b \end{aligned}\tag*{(2)}",
        ]
    );

    // Figure 1's 2x2 comparison grid stays a Table with images and overlay labels.
    let tables: Vec<_> = d
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            BlockKind::Table { rows } => Some(rows),
            _ => None,
        })
        .collect();
    assert_eq!(tables.len(), 2);
    assert_eq!(
        tables[0][1].cells[0].images[0].src,
        "https://arxiv.org/html/2611.25265v2/fig/a.png"
    );
    assert_eq!(
        eddy_model::runs_plain_text(&tables[0][1].cells[0].runs),
        "0.24 px"
    );
    assert_eq!(
        tables[0][1].cells[1].images[0].src,
        "https://arxiv.org/html/2611.25265v2/fig/b.png"
    );
    assert!(
        tables[1][1].cells[1]
            .runs
            .iter()
            .any(|r| r.math && r.text == "f/4"),
        "{:?}",
        tables[1][1].cells[1].runs
    );
}

#[test]
fn comment_sections_and_inline_smilies_preserve_structure() {
    let d = doc(r##"
        <p>Opening post<img class="smile_ac" src="https://img4.nga.cn/ngabbs/post/smile/ac15.png" alt="哭笑">end.<br><br>Second paragraph.</p>
        <section data-eddy-comment="1" data-depth="1" data-author="Alice" data-op="1" data-floor="#1" data-time="12:00" data-score="+3">
            <blockquote><p>Quoted text</p></blockquote>
            <p>Reply body</p>
        </section>
        <section data-eddy-comment="1" data-depth="2" data-author="Bob">
            <p>Nested reply</p>
        </section>
    "##);
    assert_eq!(d.blocks[0].comment_depth, 0);
    assert_eq!(d.blocks[0].plain_text(), "Opening post[哭笑]end.");
    assert_eq!(d.blocks[1].plain_text(), "Second paragraph.");

    let BlockKind::CommentHeader {
        author,
        is_op,
        floor,
        time,
        score,
    } = &d.blocks[2].kind
    else {
        panic!("expected CommentHeader, got {:?}", d.blocks[2].kind);
    };
    assert_eq!(d.blocks[2].comment_depth, 1);
    assert_eq!(author, "Alice");
    assert!(*is_op);
    assert_eq!(floor.as_deref(), Some("#1"));
    assert_eq!(time.as_deref(), Some("12:00"));
    assert_eq!(score.as_deref(), Some("+3"));

    assert_eq!(d.blocks[3].comment_depth, 1);
    assert_eq!(d.blocks[3].quote_depth, 1);
    assert_eq!(d.blocks[4].comment_depth, 1);
    assert_eq!(d.blocks[4].quote_depth, 0);

    assert_eq!(d.blocks[5].comment_depth, 2);
    assert!(matches!(d.blocks[5].kind, BlockKind::CommentHeader { .. }));
    assert_eq!(d.blocks[6].comment_depth, 2);
    assert_eq!(d.blocks[6].plain_text(), "Nested reply");

    // Translation skips CommentHeader blocks.
    let segs = translation_segments(&d);
    assert!(
        !segs
            .iter()
            .any(|s| s.id == d.blocks[2].id || s.id == d.blocks[5].id)
    );
}

#[test]
fn roughness_style_math_with_whitespace_short_expressions_and_unicode_greek() {
    let html = r#"
        <p class="math">
        $
        D(\vec{m})=\frac{\chi^{+}(\vec{n} \cdot \vec{m})\alpha_g^{2}}{\pi(1+(\vec{n} \cdot \vec{m})^{2}(\alpha_g^{2}-1))^{2}}
        $
        </p>
        <p>Where $\vec{n}$ is normal, $\vec{m}$ is micro, $\chi^{+}(x)$ is $1$ for all $x > 0$ and $0$ elsewhere, and $\alpha_g$ is roughness.</p>
        <p>Beckmann $α_b$ and $α_g$ with $α_b = 0$, while prices stay $5 and $10 or ($5) and ($10).</p>
    "#;
    let d = doc(html);
    assert!(
        matches!(&d.blocks[0].kind, BlockKind::Math { tex } if tex == r"D(\vec{m})=\frac{\chi^{+}(\vec{n} \cdot \vec{m})\alpha_g^{2}}{\pi(1+(\vec{n} \cdot \vec{m})^{2}(\alpha_g^{2}-1))^{2}}"),
        "{:?}",
        d.blocks[0]
    );
    let BlockKind::Paragraph { runs } = &d.blocks[1].kind else {
        panic!("{:?}", d.blocks[1]);
    };
    let maths: Vec<&str> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(
        maths,
        vec![
            r"\vec{n}",
            r"\vec{m}",
            r"\chi^{+}(x)",
            "1",
            "x > 0",
            "0",
            r"\alpha_g"
        ]
    );
    let BlockKind::Paragraph { runs } = &d.blocks[2].kind else {
        panic!("{:?}", d.blocks[2]);
    };
    let maths: Vec<&str> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(maths, vec![r"\alpha_b", r"\alpha_g", r"\alpha_b = 0"]);
    assert!(
        d.blocks[2]
            .plain_text()
            .contains("prices stay $5 and $10 or ($5) and ($10)."),
        "{}",
        d.blocks[2].plain_text()
    );
}

#[test]
fn rich_text_parts_splits_inline_and_display_math_for_summaries() {
    let parts = rich_text_parts(
        "当 $\\alpha_g$ 为 1 时，椭球体退化为半球；当 $\\alpha_g$ 为 0 时，呈现镜面反射。$$D(\\vec{m}) = \\frac{1}{\\pi}$$ 结论成立。",
    );
    assert_eq!(parts.len(), 3, "{parts:?}");
    let TextPart::Inline(first) = &parts[0] else {
        panic!("{parts:?}");
    };
    let inline_math: Vec<&str> = first
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(inline_math, vec![r"\alpha_g", r"\alpha_g"]);
    assert_eq!(
        parts[1],
        TextPart::DisplayMath(r"D(\vec{m}) = \frac{1}{\pi}".into())
    );
    let TextPart::Inline(tail) = &parts[2] else {
        panic!("{parts:?}");
    };
    assert_eq!(eddy_model::runs_plain_text(tail), "结论成立。");
}
