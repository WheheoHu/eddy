use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use scraper::{ElementRef, Node};

/// Minimum rendered size (in SVG user units / points) for an inline `<svg>` to
/// be treated as a standalone figure rather than a UI icon or tiny label box.
const MIN_SVG_WIDTH: f64 = 80.0;
const MIN_SVG_HEIGHT: f64 = 60.0;
const MAX_SVG_BYTES: usize = 512 * 1024;

const SHAPE_TAGS: &[&str] = &[
    "path", "circle", "ellipse", "rect", "polygon", "polyline", "line",
];

/// Returns `true` if `el` is a standalone vector diagram/plot `<svg>` worth
/// keeping as an image block (large enough and containing vector shapes).
pub(crate) fn is_figure_svg(el: ElementRef) -> bool {
    let Some((_, _, w, h)) = svg_dimensions(el) else {
        return false;
    };
    if w < MIN_SVG_WIDTH || h < MIN_SVG_HEIGHT {
        return false;
    }
    el.descendants()
        .skip(1)
        .filter_map(ElementRef::wrap)
        .any(|e| SHAPE_TAGS.contains(&e.value().name()))
}

/// Converts a standalone vector `<svg>` element into a safe, self-contained
/// `data:image/svg+xml;base64,…` URI and its pixel dimensions.
///
/// Native SVG renderers (such as Apple's CoreSVG) ignore `<foreignObject>`,
/// which LaTeXML uses to place HTML/MathML axis and diagram labels inside TikZ
/// pictures. Replacing `<foreignObject>` with SVG `<text>` keeps those labels
/// legible, and a white background `<rect>` keeps black-ink diagrams readable
/// in dark mode.
pub(crate) fn svg_to_data_uri(el: ElementRef) -> Option<(String, u32, u32)> {
    let (vx, vy, w, h) = svg_dimensions(el)?;
    if w < MIN_SVG_WIDTH || h < MIN_SVG_HEIGHT {
        return None;
    }
    let mut out = String::with_capacity(4096);
    serialize_svg_element(el, &mut out, Some((vx, vy, w, h)));
    if out.len() > MAX_SVG_BYTES {
        return None;
    }
    let encoded = BASE64.encode(out.as_bytes());
    let uri = format!("data:image/svg+xml;base64,{encoded}");
    Some((uri, w.round() as u32, h.round() as u32))
}

/// Parses `(viewbox_x, viewbox_y, width, height)` from `width`/`height` and
/// `viewBox` attributes on an `<svg>`.
pub(crate) fn svg_dimensions(el: ElementRef) -> Option<(f64, f64, f64, f64)> {
    let v = el.value();
    let vb = v
        .attr("viewBox")
        .or_else(|| v.attr("viewbox"))
        .and_then(parse_viewbox);
    let attr_w = v.attr("width").and_then(parse_length);
    let attr_h = v.attr("height").and_then(parse_length);
    match (vb, attr_w, attr_h) {
        (Some((vx, vy, vw, vh)), w, h) => {
            let w = w.unwrap_or(vw);
            let h = h.unwrap_or(vh);
            (w > 0.0 && h > 0.0).then_some((vx, vy, w, h))
        }
        (None, Some(w), Some(h)) if w > 0.0 && h > 0.0 => Some((0.0, 0.0, w, h)),
        _ => None,
    }
}

fn parse_viewbox(s: &str) -> Option<(f64, f64, f64, f64)> {
    let nums: Vec<f64> = s
        .split(|c: char| c.is_whitespace() || c == ',')
        .filter(|p| !p.is_empty())
        .filter_map(|p| p.parse::<f64>().ok())
        .collect();
    if nums.len() == 4 && nums[2] > 0.0 && nums[3] > 0.0 {
        Some((nums[0], nums[1], nums[2], nums[3]))
    } else {
        None
    }
}

fn parse_length(s: &str) -> Option<f64> {
    let s = s.trim();
    if s.ends_with('%') {
        return None;
    }
    let (num, scale) = if let Some(n) = s.strip_suffix("pt") {
        (n, 4.0 / 3.0)
    } else if let Some(n) = s.strip_suffix("px") {
        (n, 1.0)
    } else {
        (s, 1.0)
    };
    num.trim()
        .parse::<f64>()
        .ok()
        .filter(|v| v.is_finite() && *v > 0.0)
        .map(|v| v * scale)
}

fn serialize_svg_element(el: ElementRef, out: &mut String, root_box: Option<(f64, f64, f64, f64)>) {
    let name = el.value().name();
    if name.eq_ignore_ascii_case("script") {
        return;
    }
    if name.eq_ignore_ascii_case("foreignobject") {
        serialize_foreign_object(el, out);
        return;
    }
    out.push('<');
    out.push_str(name);
    let mut has_xmlns = false;
    for (k, v) in el.value().attrs() {
        // Strip inline event handlers from untrusted SVGs.
        if k.len() >= 2 && k[..2].eq_ignore_ascii_case("on") {
            continue;
        }
        if k == "xmlns" {
            has_xmlns = true;
        }
        out.push(' ');
        out.push_str(k);
        out.push_str("=\"");
        push_xml_escaped(out, v);
        out.push('"');
    }
    if root_box.is_some() && !has_xmlns {
        out.push_str(" xmlns=\"http://www.w3.org/2000/svg\"");
    }
    out.push('>');
    if let Some((vx, vy, vw, vh)) = root_box {
        // White backing so black-ink scientific diagrams stay readable in dark mode.
        out.push_str(&format!(
            "<rect x=\"{vx}\" y=\"{vy}\" width=\"{vw}\" height=\"{vh}\" fill=\"#ffffff\" stroke=\"none\"/>"
        ));
    }
    for child in el.children() {
        match child.value() {
            Node::Text(t) => push_xml_escaped(out, t),
            Node::Element(_) => {
                if let Some(child_el) = ElementRef::wrap(child) {
                    serialize_svg_element(child_el, out, None);
                }
            }
            _ => {}
        }
    }
    out.push_str("</");
    out.push_str(name);
    out.push('>');
}

fn serialize_foreign_object(el: ElementRef, out: &mut String) {
    let mut text = String::new();
    collect_label_text(el, &mut text);
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if text.is_empty() {
        return;
    }
    let h = el
        .value()
        .attr("height")
        .and_then(|s| s.trim().parse::<f64>().ok())
        .unwrap_or(10.0);
    let font_size = el
        .value()
        .attr("style")
        .and_then(extract_font_size)
        .unwrap_or_else(|| "8.5pt".to_string());
    out.push_str(&format!(
        "<text x=\"0\" y=\"{:.2}\" font-family=\"serif\" font-size=\"{font_size}\" stroke=\"none\" fill=\"#000000\"",
        h * 0.85
    ));
    if let Some(tr) = el.value().attr("transform") {
        out.push_str(" transform=\"");
        push_xml_escaped(out, tr);
        out.push('"');
    }
    out.push('>');
    push_xml_escaped(out, &text);
    out.push_str("</text>");
}

fn extract_font_size(style: &str) -> Option<String> {
    for decl in style.split(';') {
        let Some((k, v)) = decl.split_once(':') else {
            continue;
        };
        if k.trim().eq_ignore_ascii_case("font-size") {
            let v = v.trim();
            if !v.is_empty()
                && v.chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '%'))
            {
                return Some(v.to_string());
            }
        }
    }
    None
}

/// Extracts readable label text from a small non-figure `<svg>` (such as
/// LaTeXML sub-figure annotations, axis titles, and row/column labels inside
/// `<foreignObject>`).
pub(crate) fn svg_label_text(el: ElementRef) -> Option<String> {
    let mut out = String::new();
    for node in el.descendants().skip(1).filter_map(ElementRef::wrap) {
        if node.value().name().eq_ignore_ascii_case("foreignobject") {
            let mut piece = String::new();
            collect_label_text(node, &mut piece);
            let piece = piece.split_whitespace().collect::<Vec<_>>().join(" ");
            if !piece.is_empty() {
                if !out.is_empty() {
                    out.push(' ');
                }
                out.push_str(&piece);
            }
        }
    }
    (!out.is_empty()).then_some(out)
}

/// Extracts readable label text from a `<foreignObject>`, skipping MathML
/// `<annotation>` TeX sources and formatting simple superscripts/accents with
/// Unicode so diagram labels stay compact and clear.
fn collect_label_text(el: ElementRef, out: &mut String) {
    for child in el.children() {
        match child.value() {
            Node::Text(t) => out.push_str(t),
            Node::Element(e) => {
                let Some(child_el) = ElementRef::wrap(child) else {
                    continue;
                };
                match e.name() {
                    "annotation" | "annotation-xml" | "script" | "style" => {}
                    "msup" => {
                        let kids: Vec<ElementRef> =
                            child_el.children().filter_map(ElementRef::wrap).collect();
                        if kids.len() == 2 {
                            collect_label_text(kids[0], out);
                            let mut sup = String::new();
                            collect_label_text(kids[1], &mut sup);
                            push_superscript(out, sup.trim());
                        } else {
                            collect_label_text(child_el, out);
                        }
                    }
                    "msub" => {
                        let kids: Vec<ElementRef> =
                            child_el.children().filter_map(ElementRef::wrap).collect();
                        if kids.len() == 2 {
                            collect_label_text(kids[0], out);
                            let mut sub = String::new();
                            collect_label_text(kids[1], &mut sub);
                            push_subscript(out, sub.trim());
                        } else {
                            collect_label_text(child_el, out);
                        }
                    }
                    "mover" => {
                        let kids: Vec<ElementRef> =
                            child_el.children().filter_map(ElementRef::wrap).collect();
                        if kids.len() == 2 {
                            collect_label_text(kids[0], out);
                            let mut over = String::new();
                            collect_label_text(kids[1], &mut over);
                            match over.trim() {
                                "^" | "ˆ" => out.push('\u{0302}'),
                                "¯" | "−" | "-" => out.push('\u{0304}'),
                                "~" | "˜" => out.push('\u{0303}'),
                                "→" => out.push('\u{20D7}'),
                                _ => {}
                            }
                        } else {
                            collect_label_text(child_el, out);
                        }
                    }
                    _ => collect_label_text(child_el, out),
                }
            }
            _ => {}
        }
    }
}

fn push_superscript(out: &mut String, s: &str) {
    let mapped: Option<String> = s
        .chars()
        .map(|c| match c {
            '0' => Some('⁰'),
            '1' => Some('¹'),
            '2' => Some('²'),
            '3' => Some('³'),
            '4' => Some('⁴'),
            '5' => Some('⁵'),
            '6' => Some('⁶'),
            '7' => Some('⁷'),
            '8' => Some('⁸'),
            '9' => Some('⁹'),
            '+' => Some('⁺'),
            '-' | '−' => Some('⁻'),
            '(' => Some('⁽'),
            ')' => Some('⁾'),
            'n' => Some('ⁿ'),
            'i' => Some('ⁱ'),
            '′' | '\'' => Some('′'),
            _ => None,
        })
        .collect();
    match mapped {
        Some(sup) => out.push_str(&sup),
        None => {
            out.push('^');
            out.push_str(s);
        }
    }
}

fn push_subscript(out: &mut String, s: &str) {
    let mapped: Option<String> = s
        .chars()
        .map(|c| match c {
            '0' => Some('₀'),
            '1' => Some('₁'),
            '2' => Some('₂'),
            '3' => Some('₃'),
            '4' => Some('₄'),
            '5' => Some('₅'),
            '6' => Some('₆'),
            '7' => Some('₇'),
            '8' => Some('₈'),
            '9' => Some('₉'),
            '+' => Some('₊'),
            '-' | '−' => Some('₋'),
            'a' => Some('ₐ'),
            'e' => Some('ₑ'),
            'i' => Some('ᵢ'),
            'o' => Some('ₒ'),
            'x' => Some('ₓ'),
            _ => None,
        })
        .collect();
    match mapped {
        Some(sub) => out.push_str(&sub),
        None => out.push_str(s),
    }
}

fn push_xml_escaped(out: &mut String, s: &str) {
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            _ => out.push(ch),
        }
    }
}
