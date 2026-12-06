use eddy_model::{BlockKind, Run, style};
use scraper::{ElementRef, Html, Node};

/// LaTeX source of a rendered formula: KaTeX and MathJax keep it in a MathML
/// `<annotation encoding="application/x-tex">`; plain MathML may carry
/// `alttext` or Presentation MathML structure. Falls back to the visible text.
pub fn tex_in(el: ElementRef) -> Option<String> {
    raw_tex_in(el).map(|t| normalize_tex(&t))
}

/// Converts a `<math>…</math>` HTML fragment into LaTeX using its annotation,
/// `alttext`, `data-mw`, or Presentation MathML structure.
pub fn mathml_fragment_to_tex(html: &str) -> Option<String> {
    let parsed = Html::parse_fragment(html);
    let math = parsed
        .root_element()
        .descendants()
        .filter_map(ElementRef::wrap)
        .find(|e| e.value().name() == "math")?;
    tex_in(math)
}

/// TeX source of a Wikipedia (Parsoid) formula, kept in the `data-mw`
/// attribute as `{"body": {"extsrc": "…"}}`.
pub fn tex_from_data_mw(json: &str) -> Option<String> {
    let value: serde_json::Value = serde_json::from_str(json).ok()?;
    let tex = value.get("body")?.get("extsrc")?.as_str()?;
    Some(normalize_tex(tex))
}

/// Unwraps `{\displaystyle …}` (Wikipedia), normalizes Unicode Greek letters
/// and common math symbols into LaTeX commands, and trims.
pub fn normalize_tex(tex: &str) -> String {
    let mut t = tex.trim();
    for wrapper in ["{\\displaystyle", "{\\textstyle"] {
        if let Some(inner) = t.strip_prefix(wrapper).and_then(|r| r.strip_suffix('}')) {
            t = inner.trim();
            break;
        }
    }
    unicode_math_to_tex(t)
}

/// Replaces Unicode Greek letters and common math symbols with LaTeX commands
/// so math renderers that only accept ASCII TeX (like SwiftMath) draw them
/// cleanly. Leaves text inside `\text{…}` untouched.
fn unicode_math_to_tex(s: &str) -> String {
    if s.is_ascii() {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len() + 16);
    let mut chars = s.chars().peekable();
    let mut text_brace_depth: Option<u32> = None;
    let mut recent = String::new();
    while let Some(ch) = chars.next() {
        if let Some(depth) = text_brace_depth.as_mut() {
            out.push(ch);
            if ch == '\\' {
                if let Some(escaped) = chars.next() {
                    out.push(escaped);
                }
            } else if ch == '{' {
                *depth += 1;
            } else if ch == '}' {
                *depth -= 1;
                if *depth == 0 {
                    text_brace_depth = None;
                }
            }
            continue;
        }
        if ch == '{'
            && (recent.ends_with("\\text")
                || recent.ends_with("\\textrm")
                || recent.ends_with("\\mbox"))
        {
            text_brace_depth = Some(1);
            out.push(ch);
            recent.clear();
            continue;
        }
        if let Some(cmd) = unicode_symbol_to_tex(ch) {
            if !out.is_empty() && cmd.starts_with('\\') && out.ends_with('\\') {
                out.push(' ');
            }
            out.push_str(cmd);
            if cmd.starts_with('\\')
                && cmd.chars().last().is_some_and(|c| c.is_ascii_alphabetic())
                && chars.peek().is_some_and(|c| c.is_ascii_alphabetic())
            {
                out.push(' ');
            }
            recent.clear();
            continue;
        }
        out.push(ch);
        if ch == '\\' || ch.is_ascii_alphabetic() {
            if ch == '\\' {
                recent.clear();
            }
            recent.push(ch);
        } else if !ch.is_whitespace() {
            recent.clear();
        }
    }
    out
}

fn unicode_symbol_to_tex(ch: char) -> Option<&'static str> {
    Some(match ch {
        // Lowercase Greek (standard + Mathematical Italic block)
        'α' | '𝛼' => "\\alpha",
        'β' | '𝛽' => "\\beta",
        'γ' | '𝛾' => "\\gamma",
        'δ' | '𝛿' => "\\delta",
        'ε' | '𝜀' => "\\varepsilon",
        'ϵ' | '𝜖' => "\\epsilon",
        'ζ' | '𝜁' => "\\zeta",
        'η' | '𝜂' => "\\eta",
        'θ' | '𝜃' => "\\theta",
        'ϑ' | '𝜗' => "\\vartheta",
        'ι' | '𝜄' => "\\iota",
        'κ' | '𝜅' => "\\kappa",
        'λ' | '𝜆' => "\\lambda",
        'μ' | '𝜇' => "\\mu",
        'ν' | '𝜈' => "\\nu",
        'ξ' | '𝜉' => "\\xi",
        'π' | '𝜋' => "\\pi",
        'ϖ' | '𝜛' => "\\varpi",
        'ρ' | '𝜌' => "\\rho",
        'ϱ' | '𝜚' => "\\varrho",
        'σ' | '𝜎' => "\\sigma",
        'ς' | '𝜍' => "\\varsigma",
        'τ' | '𝜏' => "\\tau",
        'υ' | '𝜐' => "\\upsilon",
        'φ' | '𝜑' => "\\varphi",
        'ϕ' | '𝜙' => "\\phi",
        'χ' | '𝜒' => "\\chi",
        'ψ' | '𝜓' => "\\psi",
        'ω' | '𝜔' => "\\omega",
        // Uppercase Greek
        'Γ' | '𝛤' => "\\Gamma",
        'Δ' | '𝛥' => "\\Delta",
        'Θ' | '𝛩' => "\\Theta",
        'Λ' | '𝛬' => "\\Lambda",
        'Ξ' | '𝛯' => "\\Xi",
        'Π' | '𝛱' => "\\Pi",
        'Σ' | '𝛴' => "\\Sigma",
        'Υ' | '𝛶' => "\\Upsilon",
        'Φ' | '𝛷' => "\\Phi",
        'Ψ' | '𝛹' => "\\Psi",
        'Ω' | '𝛺' => "\\Omega",
        // Common math operators, relations, symbols
        '−' => "-",
        '×' => "\\times",
        '÷' => "\\div",
        '·' | '⋅' => "\\cdot",
        '±' => "\\pm",
        '∓' => "\\mp",
        '≤' | '⩽' => "\\leq",
        '≥' | '⩾' => "\\geq",
        '≠' => "\\neq",
        '≈' => "\\approx",
        '≡' => "\\equiv",
        '∼' => "\\sim",
        '≃' => "\\simeq",
        '≅' => "\\cong",
        '∝' => "\\propto",
        '∈' => "\\in",
        '∉' => "\\notin",
        '⊂' => "\\subset",
        '⊃' => "\\supset",
        '⊆' => "\\subseteq",
        '⊇' => "\\supseteq",
        '∪' => "\\cup",
        '∩' => "\\cap",
        '∅' => "\\emptyset",
        '∞' => "\\infty",
        '∂' => "\\partial",
        '∇' => "\\nabla",
        '∀' => "\\forall",
        '∃' => "\\exists",
        '¬' => "\\neg",
        '∧' => "\\wedge",
        '∨' => "\\vee",
        '→' => "\\rightarrow",
        '←' => "\\leftarrow",
        '↔' => "\\leftrightarrow",
        '⇒' => "\\Rightarrow",
        '⇐' => "\\Leftarrow",
        '⇔' => "\\Leftrightarrow",
        '↦' => "\\mapsto",
        '∑' => "\\sum",
        '∏' => "\\prod",
        '∫' => "\\int",
        '∮' => "\\oint",
        '⋯' => "\\cdots",
        '…' => "\\ldots",
        '⟨' | '〈' => "\\langle",
        '⟩' | '〉' => "\\rangle",
        '‖' => "\\Vert",
        '′' => "'",
        '″' => "''",
        '°' => "^\\circ",
        'ℏ' => "\\hbar",
        'ℓ' => "\\ell",
        'ℝ' => "\\mathbb{R}",
        'ℤ' => "\\mathbb{Z}",
        'ℕ' => "\\mathbb{N}",
        'ℚ' => "\\mathbb{Q}",
        'ℂ' => "\\mathbb{C}",
        _ => return None,
    })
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
    if let Some(math_el) = math
        && let Some(tex) = mathml_to_tex(math_el)
    {
        return Some(tex);
    }
    let text = math.unwrap_or(el).text().collect::<String>();
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    (!text.is_empty()).then_some(text)
}

/// Converts Presentation MathML (as produced by MathJax v3/v4 assistive MathML
/// or native `<math>` without TeX annotations) into LaTeX.
fn mathml_to_tex(el: ElementRef) -> Option<String> {
    let mut out = String::new();
    render_mathml(el, &mut out);
    let trimmed = out.trim().to_string();
    (!trimmed.is_empty()).then_some(trimmed)
}

fn element_children(el: ElementRef) -> Vec<ElementRef> {
    el.children().filter_map(ElementRef::wrap).collect()
}

fn push_tex_piece(out: &mut String, piece: &str) {
    if piece.is_empty() {
        return;
    }
    if ends_with_tex_command(out)
        && piece
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphabetic())
    {
        out.push(' ');
    }
    out.push_str(piece);
}

fn ends_with_tex_command(s: &str) -> bool {
    let bytes = s.as_bytes();
    let mut i = bytes.len();
    while i > 0 && bytes[i - 1].is_ascii_alphabetic() {
        i -= 1;
    }
    i < bytes.len() && i > 0 && bytes[i - 1] == b'\\'
}

fn child_tex(el: ElementRef) -> String {
    let mut s = String::new();
    render_mathml(el, &mut s);
    s.trim().to_string()
}

fn is_large_op(tex: &str) -> bool {
    matches!(
        tex,
        "\\sum"
            | "\\prod"
            | "\\int"
            | "\\oint"
            | "\\bigcup"
            | "\\bigcap"
            | "\\lim"
            | "\\sup"
            | "\\inf"
            | "\\min"
            | "\\max"
            | "∑"
            | "∏"
            | "∫"
    )
}

fn render_mathml(el: ElementRef, out: &mut String) {
    match el.value().name() {
        "annotation" | "annotation-xml" => {}
        "math" | "mrow" | "mstyle" | "mpadded" | "semantics" => {
            for child in el.children() {
                match child.value() {
                    Node::Element(_) => {
                        if let Some(ce) = ElementRef::wrap(child) {
                            render_mathml(ce, out);
                        }
                    }
                    Node::Text(t) => {
                        let s = t.trim();
                        if !s.is_empty() {
                            push_tex_piece(out, s);
                        }
                    }
                    _ => {}
                }
            }
        }
        "mphantom" => {
            let mut inner = String::new();
            for ce in element_children(el) {
                render_mathml(ce, &mut inner);
            }
            if !inner.trim().is_empty() {
                push_tex_piece(out, &format!("\\phantom{{{}}}", inner.trim()));
            }
        }
        "mi" => {
            let text = el.text().collect::<String>();
            let t = text.trim();
            if t.is_empty() {
                return;
            }
            let variant = el.value().attr("mathvariant");
            let piece = if t.chars().count() > 1 && t.chars().all(|c| c.is_ascii_alphabetic()) {
                match t {
                    "sin" | "cos" | "tan" | "cot" | "sec" | "csc" | "arcsin" | "arccos"
                    | "arctan" | "sinh" | "cosh" | "tanh" | "log" | "ln" | "exp" | "lim"
                    | "min" | "max" | "sup" | "inf" | "det" | "dim" | "ker" | "arg" | "deg"
                    | "gcd" | "hom" | "Pr" => format!("\\{t}"),
                    _ => format!("\\mathrm{{{t}}}"),
                }
            } else if variant == Some("bold") {
                format!("\\mathbf{{{t}}}")
            } else if variant == Some("double-struck") {
                format!("\\mathbb{{{t}}}")
            } else if variant == Some("script") {
                format!("\\mathcal{{{t}}}")
            } else {
                t.to_string()
            };
            push_tex_piece(out, &piece);
        }
        "mn" => {
            let text = el.text().collect::<String>();
            let t = text.trim();
            if !t.is_empty() {
                push_tex_piece(out, t);
            }
        }
        "mo" => {
            let raw: String = el
                .text()
                .flat_map(str::chars)
                // MathML invisible function application / times / separator / plus
                .filter(|c| !matches!(*c, '\u{2061}'..='\u{2064}'))
                .collect();
            let t = raw.trim();
            if t.is_empty() {
                return;
            }
            let piece = match t {
                "{" => "\\{",
                "}" => "\\}",
                "%" => "\\%",
                "#" => "\\#",
                _ => t,
            };
            push_tex_piece(out, piece);
        }
        "mtext" => {
            let text = el.text().collect::<String>();
            let collapsed = text.split_whitespace().collect::<Vec<_>>().join(" ");
            if !collapsed.is_empty() {
                push_tex_piece(out, &format!("\\text{{{collapsed}}}"));
            }
        }
        "mspace" => {
            push_tex_piece(out, "\\,");
        }
        "mfrac" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                push_tex_piece(
                    out,
                    &format!("\\frac{{{}}}{{{}}}", child_tex(kids[0]), child_tex(kids[1])),
                );
            }
        }
        "msqrt" => {
            let mut inner = String::new();
            for ce in element_children(el) {
                render_mathml(ce, &mut inner);
            }
            push_tex_piece(out, &format!("\\sqrt{{{}}}", inner.trim()));
        }
        "mroot" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                push_tex_piece(
                    out,
                    &format!("\\sqrt[{}]{{{}}}", child_tex(kids[1]), child_tex(kids[0])),
                );
            }
        }
        "msup" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                let base = child_tex(kids[0]);
                let sup = child_tex(kids[1]);
                push_tex_piece(out, &format!("{{{base}}}^{{{sup}}}"));
            }
        }
        "msub" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                let base = child_tex(kids[0]);
                let sub = child_tex(kids[1]);
                push_tex_piece(out, &format!("{{{base}}}_{{{sub}}}"));
            }
        }
        "msubsup" => {
            let kids = element_children(el);
            if kids.len() >= 3 {
                let base = child_tex(kids[0]);
                let sub = child_tex(kids[1]);
                let sup = child_tex(kids[2]);
                push_tex_piece(out, &format!("{{{base}}}_{{{sub}}}^{{{sup}}}"));
            }
        }
        "mover" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                let base = child_tex(kids[0]);
                let raw_over = kids[1].text().collect::<String>();
                let over_trim = raw_over.trim();
                let piece = match over_trim {
                    "→" | "\u{20D7}" => format!("\\vec{{{base}}}"),
                    "^" | "ˆ" | "\u{0302}" => format!("\\hat{{{base}}}"),
                    "~" | "˜" | "\u{0303}" => format!("\\tilde{{{base}}}"),
                    "¯" | "‾" | "−" | "-" | "\u{0304}" => {
                        if base.chars().count() <= 2 {
                            format!("\\bar{{{base}}}")
                        } else {
                            format!("\\overline{{{base}}}")
                        }
                    }
                    "˙" | "." | "\u{0307}" => format!("\\dot{{{base}}}"),
                    "¨" | "\u{0308}" => format!("\\ddot{{{base}}}"),
                    "⏞" => format!("\\overbrace{{{base}}}"),
                    _ => {
                        let over = child_tex(kids[1]);
                        if is_large_op(&base) {
                            format!("{{{base}}}^{{{over}}}")
                        } else {
                            format!("\\overset{{{over}}}{{{base}}}")
                        }
                    }
                };
                push_tex_piece(out, &piece);
            }
        }
        "munder" => {
            let kids = element_children(el);
            if kids.len() >= 2 {
                let base = child_tex(kids[0]);
                let raw_under = kids[1].text().collect::<String>();
                let piece = match raw_under.trim() {
                    "⏟" => format!("\\underbrace{{{base}}}"),
                    "_" | "̲" => format!("\\underline{{{base}}}"),
                    _ => {
                        let under = child_tex(kids[1]);
                        if is_large_op(&base) {
                            format!("{{{base}}}_{{{under}}}")
                        } else {
                            format!("\\underset{{{under}}}{{{base}}}")
                        }
                    }
                };
                push_tex_piece(out, &piece);
            }
        }
        "munderover" => {
            let kids = element_children(el);
            if kids.len() >= 3 {
                let base = child_tex(kids[0]);
                let under = child_tex(kids[1]);
                let over = child_tex(kids[2]);
                push_tex_piece(out, &format!("{{{base}}}_{{{under}}}^{{{over}}}"));
            }
        }
        "mfenced" => {
            let open = el.value().attr("open").unwrap_or("(");
            let close = el.value().attr("close").unwrap_or(")");
            let sep = el.value().attr("separators").unwrap_or(",");
            let kids = element_children(el);
            let delim = |d: &str| match d {
                "" => ".".to_string(),
                "{" => "\\{".to_string(),
                "}" => "\\}".to_string(),
                other => other.to_string(),
            };
            let sep_chars: Vec<char> = sep.chars().filter(|c| !c.is_whitespace()).collect();
            let mut inner = String::new();
            for (i, kid) in kids.iter().enumerate() {
                if i > 0 && !sep_chars.is_empty() {
                    let s = sep_chars[(i - 1).min(sep_chars.len() - 1)];
                    inner.push(s);
                    inner.push(' ');
                }
                inner.push_str(&child_tex(*kid));
            }
            push_tex_piece(
                out,
                &format!("\\left{} {} \\right{}", delim(open), inner, delim(close)),
            );
        }
        "mtable" => {
            let mut rows = Vec::new();
            for tr in element_children(el) {
                if tr.value().name() == "mtr" || tr.value().name() == "mlabeledtr" {
                    let cells: Vec<String> = element_children(tr)
                        .into_iter()
                        .filter(|c| c.value().name() == "mtd")
                        .map(child_tex)
                        .collect();
                    if !cells.is_empty() {
                        rows.push(cells.join(" & "));
                    }
                }
            }
            if !rows.is_empty() {
                push_tex_piece(
                    out,
                    &format!("\\begin{{matrix}} {} \\end{{matrix}}", rows.join(" \\\\ ")),
                );
            }
        }
        _ => {
            for ce in element_children(el) {
                render_mathml(ce, out);
            }
        }
    }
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

/// A piece of rich prose (such as an AI summary) split into inline runs and
/// standalone display formulas (`$$…$$`, `\[…\]`).
#[derive(Clone, Debug, PartialEq)]
pub enum TextPart {
    Inline(Vec<Run>),
    DisplayMath(String),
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

/// Splits prose containing LaTeX delimiters (such as an AI summary) into
/// inline run sequences and standalone display formulas (`$$…$$`, `\[…\]`).
pub fn rich_text_parts(text: &str) -> Vec<TextPart> {
    let mut parts = Vec::new();
    let mut current: Vec<Run> = Vec::new();
    let flush = |current: &mut Vec<Run>, parts: &mut Vec<TextPart>, trim_end: bool| {
        if let Some(first) = current.iter_mut().find(|r| !r.math)
            && !parts.is_empty()
        {
            first.text = first.text.trim_start().to_string();
        }
        if trim_end && let Some(last) = current.iter_mut().rev().find(|r| !r.math) {
            last.text = last.text.trim_end().to_string();
        }
        current.retain(|r| r.math || !r.text.is_empty());
        if !current.is_empty() {
            parts.push(TextPart::Inline(std::mem::take(current)));
        }
    };
    for piece in split_text_with(text, true) {
        match piece {
            Piece::Text(t) => current.push(Run::text(t)),
            Piece::Math { tex, display: true } => {
                flush(&mut current, &mut parts, true);
                parts.push(TextPart::DisplayMath(tex));
            }
            Piece::Math {
                tex,
                display: false,
            } => current.push(Run::math(tex)),
        }
    }
    flush(&mut current, &mut parts, false);
    parts
}

fn split_text(text: &str) -> Vec<Piece> {
    split_text_with(text, false)
}

fn split_text_with(text: &str, lenient: bool) -> Vec<Piece> {
    let mut pieces = Vec::new();
    let mut plain = String::new();
    let mut rest = text;
    let mut prev: Option<char> = None;
    while !rest.is_empty() {
        let matched =
            match_math(rest, prev).or_else(|| lenient.then(|| match_dollar(rest)).flatten());
        if let Some((tex, display, consumed)) = matched {
            if !plain.is_empty() {
                pieces.push(Piece::Text(std::mem::take(&mut plain)));
            }
            pieces.push(Piece::Math { tex, display });
            prev = rest[..consumed].chars().next_back();
            rest = &rest[consumed..];
            continue;
        }
        let ch = rest.chars().next().unwrap();
        plain.push(ch);
        rest = &rest[ch.len_utf8()..];
        prev = Some(ch);
        // An escaped dollar is literal text.
        if ch == '\\' && rest.starts_with('$') {
            plain.pop();
            plain.push('$');
            rest = &rest[1..];
            prev = Some('$');
        }
    }
    if !plain.is_empty() {
        pieces.push(Piece::Text(plain));
    }
    pieces
}

fn find_unescaped_dollar(s: &str) -> Option<usize> {
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\\' {
            i += 2;
            continue;
        }
        if bytes[i] == b'$' {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn has_tex_command(s: &str) -> bool {
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' && chars.peek().is_some_and(|n| n.is_ascii_alphabetic()) {
            return true;
        }
    }
    false
}

fn is_greek(c: char) -> bool {
    matches!(c, '\u{0370}'..='\u{03FF}' | '\u{1D6A8}'..='\u{1D7CB}')
}

fn is_short_number(s: &str) -> bool {
    let body = s.strip_prefix(['-', '+']).unwrap_or(s);
    if body.is_empty() || body.len() > 8 {
        return false;
    }
    let mut parts = body.split('.');
    let whole = parts.next().unwrap_or("");
    let frac = parts.next();
    if parts.next().is_some() {
        return false;
    }
    !whole.is_empty()
        && whole.len() <= 4
        && whole.chars().all(|c| c.is_ascii_digit())
        && frac
            .is_none_or(|f| !f.is_empty() && f.len() <= 4 && f.chars().all(|c| c.is_ascii_digit()))
}

fn is_math_func_word(w: &str) -> bool {
    matches!(
        w,
        "sin"
            | "cos"
            | "tan"
            | "cot"
            | "sec"
            | "csc"
            | "arcsin"
            | "arccos"
            | "arctan"
            | "atan"
            | "atan2"
            | "sinh"
            | "cosh"
            | "tanh"
            | "log"
            | "ln"
            | "exp"
            | "lim"
            | "min"
            | "max"
            | "sup"
            | "inf"
            | "mod"
            | "det"
            | "dim"
            | "ker"
            | "arg"
            | "deg"
            | "gcd"
            | "lcm"
            | "sgn"
            | "abs"
            | "var"
            | "Var"
            | "Cov"
            | "Pr"
            | "sqrt"
    )
}

fn looks_like_inline_math_expr(s: &str) -> bool {
    let mut has_op = false;
    let mut parens = 0i32;
    let mut brackets = 0i32;
    let mut word = String::new();
    let flush_word = |w: &mut String| -> bool {
        if w.is_empty() {
            return true;
        }
        let ok = w.len() <= 2 || is_math_func_word(w);
        w.clear();
        ok
    };
    for c in s.chars() {
        if c.is_ascii_alphabetic() {
            word.push(c);
            continue;
        }
        if !flush_word(&mut word) {
            return false;
        }
        if c.is_alphabetic() && !is_greek(c) {
            return false;
        }
        match c {
            '(' => {
                parens += 1;
                has_op = true;
            }
            ')' => {
                parens -= 1;
                if parens < 0 {
                    return false;
                }
            }
            '[' => {
                brackets += 1;
                has_op = true;
            }
            ']' => {
                brackets -= 1;
                if brackets < 0 {
                    return false;
                }
            }
            '=' | '<' | '>' | '+' | '-' | '*' | '/' | '|' | '≤' | '≥' | '≠' | '≈' | '∈' | '∉'
            | '⊂' | '⊃' | '⊆' | '⊇' | '×' | '·' | '⋅' | '±' | '→' | '−' | '∞' | '∼' | '≡' =>
            {
                has_op = true;
            }
            _ => {}
        }
    }
    if !flush_word(&mut word) || parens != 0 || brackets != 0 || !has_op {
        return false;
    }
    !s.ends_with(['+', '-', '*', '/', '=', '<', '>', ',', ';', ':'])
}

fn match_math(s: &str, prev: Option<char>) -> Option<(String, bool, usize)> {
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
    let end = find_unescaped_dollar(body)?;
    let raw = &body[..end];
    let after = body[end + 1..].chars().next();
    if raw.is_empty() || after.is_some_and(|c| c.is_ascii_digit()) {
        return None;
    }
    // Single-dollar formulas written with surrounding whitespace or line breaks
    // (common in MathJax-enabled HTML like `<p class="math">\n$\n...\n$\n</p>`)
    // are accepted when they carry unambiguous TeX commands (`\frac`, `\vec`, …).
    if raw.starts_with(char::is_whitespace) || raw.ends_with(char::is_whitespace) {
        let trimmed = raw.trim();
        let plausible = !trimmed.is_empty() && trimmed.len() <= 600 && has_tex_command(trimmed);
        return plausible.then(|| (normalize_tex(trimmed), false, 1 + end + 1));
    }
    if raw.len() > 300 || raw.contains('\n') {
        return None;
    }
    let single_var = (raw.chars().count() <= 3
        && raw.chars().all(|c| c.is_ascii_alphanumeric())
        && raw.chars().next().unwrap().is_ascii_alphabetic())
        || (raw.chars().count() <= 2
            && raw.chars().next().is_some_and(is_greek)
            && raw
                .chars()
                .all(|c| is_greek(c) || c.is_ascii_alphanumeric() || c == '\''));
    let bare_number = !prev.is_some_and(|c| c.is_ascii_alphanumeric())
        && !after.is_some_and(|c| c.is_ascii_alphanumeric())
        && is_short_number(raw);
    let plausible = raw.contains(['\\', '^', '_', '{', '}'])
        || (raw.contains('=')
            && !raw
                .chars()
                .any(|c| c.is_alphabetic() && !c.is_ascii_alphabetic() && !is_greek(c)))
        || single_var
        || bare_number
        || looks_like_inline_math_expr(raw);
    plausible.then(|| (normalize_tex(raw), false, 1 + end + 1))
}

/// `$…$` taken as a formula on looser terms: anything short that closes on
/// the same line and doesn't look like a price.
fn match_dollar(s: &str) -> Option<(String, bool, usize)> {
    let body = s.strip_prefix('$')?;
    let end = find_unescaped_dollar(body)?;
    let raw = &body[..end];
    let tex = raw.trim();
    let after = body[end + 1..].chars().next();
    let plausible = !tex.is_empty()
        && tex.len() <= 300
        && !tex.contains('\n')
        && !raw.starts_with(char::is_whitespace)
        && !raw.ends_with(char::is_whitespace)
        && !after.is_some_and(|c| c.is_ascii_digit())
        && !tex
            .chars()
            .all(|c| c.is_ascii_digit() || matches!(c, '.' | ','));
    plausible.then(|| (normalize_tex(tex), false, 1 + end + 1))
}
