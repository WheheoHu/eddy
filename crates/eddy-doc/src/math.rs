use eddy_model::{BlockKind, Run, style};
use scraper::ElementRef;

/// LaTeX source of a rendered formula: KaTeX and MathJax keep it in a MathML
/// `<annotation encoding="application/x-tex">`; plain MathML may carry
/// `alttext`. Falls back to the visible text.
pub fn tex_in(el: ElementRef) -> Option<String> {
    raw_tex_in(el).map(|t| normalize_tex(&t))
}

/// TeX source of a Wikipedia (Parsoid) formula, kept in the `data-mw`
/// attribute as `{"body": {"extsrc": "…"}}`.
pub fn tex_from_data_mw(json: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(json).ok()?;
    let tex = value.get("body")?.get("extsrc")?.as_str()?;
    Some(normalize_tex(tex))
}

/// Unwraps `{\displaystyle …}` (Wikipedia) and trims.
pub fn normalize_tex(tex: &str) -> String {
    let t = tex.trim();
    for wrapper in ["{\\displaystyle", "{\\textstyle"] {
        if let Some(inner) = t.strip_prefix(wrapper).and_then(|r| r.strip_suffix('}')) {
            return inner.trim().to_string();
        }
    }
    t.to_string()
}

fn raw_tex_in(el: ElementRef) -> Option<String> {
    let annotation = el.descendants().filter_map(ElementRef::wrap).find(|e| {
        e.value().name() == "annotation"
            && e.value().attr("encoding").is_some_and(|enc| {
                enc.eq_ignore_ascii_case("application/x-tex") || enc.eq_ignore_ascii_case("tex")
            })
    });
    if let Some(a) = annotation {
        return Some(a.text().collect::<String>().trim().to_string());
    }
    let math = if el.value().name() == "math" {
        Some(el)
    } else {
        el.descendants()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().name() == "math")
    };
    if let Some(alt) = math.and_then(|m| m.value().attr("alttext")) {
        return Some(alt.trim().to_string());
    }
    if let Some(tex) = math
        .and_then(|m| m.value().attr("data-mw"))
        .and_then(tex_from_data_mw)
    {
        return Some(tex);
    }
    let text = math.unwrap_or(el).text().collect::<String>();
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    (!text.is_empty()).then_some(text)
}

enum Piece {
    Text(String),
    Math { tex: String, display: bool },
}

/// Pages that render formulas with client-side JavaScript leave raw TeX
/// delimiters in their HTML. Turns `$$…$$`, `\[…\]`, `\(…\)` and conservative
/// `$…$` into math runs, and a paragraph holding only display math into a
/// math block.
pub fn split_raw_tex(blocks: Vec<(u8, u8, BlockKind)>) -> Vec<(u8, u8, BlockKind)> {
    let mut out = Vec::new();
    for (quote_depth, comment_depth, kind) in blocks {
        match kind {
            BlockKind::Paragraph { runs } => {
                for piece in split_paragraph(runs) {
                    out.push((quote_depth, comment_depth, piece));
                }
            }
            other => out.extend(split_raw_tex_inline(vec![(
                quote_depth,
                comment_depth,
                other,
            )])),
        }
    }
    out
}

/// Splits a paragraph around display formulas: text before, a math block,
/// text after. Pieces holding only punctuation (", " after an equation) go.
fn split_paragraph(runs: Vec<Run>) -> Vec<BlockKind> {
    let runs = match split_runs(runs) {
        Split::Display(tex) => return vec![BlockKind::Math { tex }],
        Split::Runs(runs) => runs,
    };
    // A paragraph holding nothing but one formula is a displayed equation
    // (e.g. Wikipedia indents them in <dd> as inline math).
    let maths: Vec<&Run> = runs.iter().filter(|r| r.math).collect();
    let has_inline_image = runs.iter().any(|r| r.image.is_some());
    let only_punctuation = !has_inline_image
        && runs
            .iter()
            .filter(|r| !r.math)
            .all(|r| !r.text.chars().any(|c| c.is_alphanumeric()));
    if maths.len() == 1 && only_punctuation {
        return vec![BlockKind::Math {
            tex: maths[0].text.clone(),
        }];
    }
    let mut out = Vec::new();
    let mut current: Vec<Run> = Vec::new();
    let flush = |current: &mut Vec<Run>, out: &mut Vec<BlockKind>| {
        let text: String = current
            .iter()
            .filter(|r| !r.math && r.image.is_none())
            .map(|r| r.text.as_str())
            .collect();
        let meaningful = current.iter().any(|r| r.math || r.image.is_some())
            || text.chars().any(|c| c.is_alphanumeric());
        if meaningful {
            let mut runs = std::mem::take(current);
            if let Some(first) = runs.iter_mut().find(|r| !r.math && r.image.is_none()) {
                first.text = first.text.trim_start().to_string();
            }
            if let Some(last) = runs.iter_mut().rev().find(|r| !r.math && r.image.is_none()) {
                last.text = last.text.trim_end().to_string();
            }
            runs.retain(|r| r.math || r.image.is_some() || !r.text.is_empty());
            out.push(BlockKind::Paragraph { runs });
        } else {
            current.clear();
        }
    };
    for run in runs {
        if run.math && run.style & DISPLAY_MARK != 0 {
            flush(&mut current, &mut out);
            out.push(BlockKind::Math { tex: run.text });
        } else {
            current.push(run);
        }
    }
    flush(&mut current, &mut out);
    out
}

/// Temporary marker on math runs that came from display delimiters.
const DISPLAY_MARK: u16 = 1 << 15;

fn split_raw_tex_inline(blocks: Vec<(u8, u8, BlockKind)>) -> Vec<(u8, u8, BlockKind)> {
    blocks
        .into_iter()
        .map(|(quote_depth, comment_depth, kind)| match kind {
            BlockKind::ListItem {
                ordered,
                depth: d,
                index,
                marker,
                runs,
            } => (
                quote_depth,
                comment_depth,
                BlockKind::ListItem {
                    ordered,
                    depth: d,
                    index,
                    marker,
                    runs: inline_only(runs),
                },
            ),
            BlockKind::Heading { level, runs } => (
                quote_depth,
                comment_depth,
                BlockKind::Heading {
                    level,
                    runs: inline_only(runs),
                },
            ),
            BlockKind::Image {
                src,
                alt,
                width,
                height,
                caption,
            } => (
                quote_depth,
                comment_depth,
                BlockKind::Image {
                    src,
                    alt,
                    width,
                    height,
                    caption: inline_only(caption),
                },
            ),
            BlockKind::Table { rows } => (
                quote_depth,
                comment_depth,
                BlockKind::Table {
                    rows: rows
                        .into_iter()
                        .map(|mut row| {
                            for cell in &mut row.cells {
                                cell.runs = inline_only(std::mem::take(&mut cell.runs));
                            }
                            row
                        })
                        .collect(),
                },
            ),
            other => (quote_depth, comment_depth, other),
        })
        .collect()
}

/// Inside list items and headings display formulas stay inline.
fn inline_only(runs: Vec<Run>) -> Vec<Run> {
    let mut runs = match split_runs(runs) {
        Split::Display(tex) => vec![Run::math(tex)],
        Split::Runs(runs) => runs,
    };
    for r in &mut runs {
        r.style &= !DISPLAY_MARK;
    }
    runs
}

enum Split {
    Display(String),
    Runs(Vec<Run>),
}

fn split_runs(runs: Vec<Run>) -> Split {
    if !runs.iter().any(|r| {
        !r.math && r.image.is_none() && r.style & style::CODE == 0 && r.text.contains(['$', '\\'])
    }) {
        return Split::Runs(runs);
    }
    let mut out = Vec::new();
    let mut displays = Vec::new();
    for run in runs {
        if run.math || run.image.is_some() || run.style & style::CODE != 0 {
            out.push(run);
            continue;
        }
        for piece in split_text(&run.text) {
            match piece {
                Piece::Text(text) => out.push(Run {
                    text,
                    ..run.clone()
                }),
                Piece::Math { tex, display } => {
                    if display {
                        displays.push(out.len());
                    }
                    out.push(Run {
                        text: tex,
                        style: if display { DISPLAY_MARK } else { 0 },
                        link: run.link.clone(),
                        math: true,
                        image: None,
                    });
                }
            }
        }
    }
    let only_display = displays.len() == 1
        && out.iter().enumerate().all(|(i, r)| {
            i == displays[0]
                || (!r.math && r.image.is_none() && !r.text.chars().any(|c| c.is_alphanumeric()))
        });
    if only_display {
        return Split::Display(out.swap_remove(displays[0]).text);
    }
    out.retain(|r| r.math || r.image.is_some() || !r.text.is_empty());
    Split::Runs(out)
}

/// Runs of a translation that came back with the formulas it was sent:
/// `$…$` is a formula wherever it closes on the same line, since the text
/// was written with that convention (a model keeps the dollars it was given).
pub fn translated_runs(text: &str) -> Vec<Run> {
    split_text_with(text, true)
        .into_iter()
        .map(|piece| match piece {
            Piece::Text(text) => Run::text(text),
            Piece::Math { tex, .. } => Run::math(tex),
        })
        .collect()
}

fn split_text(text: &str) -> Vec<Piece> {
    split_text_with(text, false)
}

fn split_text_with(text: &str, lenient: bool) -> Vec<Piece> {
    let mut pieces = Vec::new();
    let mut plain = String::new();
    let mut rest = text;
    while !rest.is_empty() {
        let matched = match_math(rest).or_else(|| lenient.then(|| match_dollar(rest)).flatten());
        if let Some((tex, display, consumed)) = matched {
            if !plain.is_empty() {
                pieces.push(Piece::Text(std::mem::take(&mut plain)));
            }
            pieces.push(Piece::Math { tex, display });
            rest = &rest[consumed..];
            continue;
        }
        let ch = rest.chars().next().unwrap();
        plain.push(ch);
        rest = &rest[ch.len_utf8()..];
        // An escaped dollar is literal text.
        if ch == '\\' && rest.starts_with('$') {
            plain.pop();
            plain.push('$');
            rest = &rest[1..];
        }
    }
    if !plain.is_empty() {
        pieces.push(Piece::Text(plain));
    }
    pieces
}

fn match_math(s: &str) -> Option<(String, bool, usize)> {
    for (open, close, display) in [
        ("$$", "$$", true),
        ("\\[", "\\]", true),
        ("\\(", "\\)", false),
    ] {
        if let Some(body) = s.strip_prefix(open) {
            let end = body.find(close)?;
            let tex = normalize_tex(&body[..end]);
            if tex.is_empty() {
                return None;
            }
            return Some((tex, display, open.len() + end + close.len()));
        }
    }
    let body = s.strip_prefix('$')?;
    let end = body.find('$')?;
    let tex = &body[..end];
    let after = body[end + 1..].chars().next();
    let plausible = !tex.is_empty()
        && tex.len() <= 300
        && !tex.contains('\n')
        && !tex.starts_with(char::is_whitespace)
        && !tex.ends_with(char::is_whitespace)
        && !after.is_some_and(|c| c.is_ascii_digit())
        && (tex.contains(['\\', '^', '_', '{', '}', '='])
            || (tex.chars().count() <= 3
                && tex.chars().all(|c| c.is_ascii_alphanumeric())
                && tex.chars().next().unwrap().is_ascii_alphabetic()));
    plausible.then(|| (tex.to_string(), false, 1 + end + 1))
}

/// `$…$` taken as a formula on looser terms: anything short that closes on
/// the same line and doesn't look like a price.
fn match_dollar(s: &str) -> Option<(String, bool, usize)> {
    let body = s.strip_prefix('$')?;
    let end = body.find('$')?;
    let tex = body[..end].trim();
    let after = body[end + 1..].chars().next();
    let plausible = !tex.is_empty()
        && tex.len() <= 300
        && !tex.contains('\n')
        && !body[..end].starts_with(char::is_whitespace)
        && !after.is_some_and(|c| c.is_ascii_digit())
        && !tex
            .chars()
            .all(|c| c.is_ascii_digit() || matches!(c, '.' | ','));
    plausible.then(|| (tex.to_string(), false, 1 + end + 1))
}
