import Foundation
import SwiftMath

enum MathSource {
    /// Applies TeX Rules 5 & 6 across `.space` and `.style` atoms. SwiftMath's
    /// `MTMathList.finalized` resets `prevNode` on explicit spaces (`\;`, `\quad`),
    /// leaving unary `+`/`-` as `.binaryOperator` and tripping an assertion in
    /// `MTTypesetter.getInterElementSpace` when typesetter skips `.space` atoms.
    static func sanitize(_ list: MTMathList) {
        for atom in list.atoms {
            if let sub = atom.subScript { sanitize(sub) }
            if let sup = atom.superScript { sanitize(sup) }
            if let frac = atom as? MTFraction {
                if let num = frac.numerator { sanitize(num) }
                if let den = frac.denominator { sanitize(den) }
            } else if let rad = atom as? MTRadical {
                if let radicand = rad.radicand { sanitize(radicand) }
                if let degree = rad.degree { sanitize(degree) }
            } else if let inner = atom as? MTInner {
                if let sub = inner.innerList { sanitize(sub) }
            } else if let over = atom as? MTOverLine {
                if let sub = over.innerList { sanitize(sub) }
            } else if let under = atom as? MTUnderLine {
                if let sub = under.innerList { sanitize(sub) }
            } else if let accent = atom as? MTAccent {
                if let sub = accent.innerList { sanitize(sub) }
            } else if let color = atom as? MTMathColor {
                if let sub = color.innerList { sanitize(sub) }
            } else if let textColor = atom as? MTMathTextColor {
                if let sub = textColor.innerList { sanitize(sub) }
            } else if let box = atom as? MTMathColorbox {
                if let sub = box.innerList { sanitize(sub) }
            } else if let table = atom as? MTMathTable {
                for row in table.cells {
                    for cell in row { sanitize(cell) }
                }
            }
        }

        let visible = list.atoms.indices.filter {
            let t = list.atoms[$0].type
            return t != .space && t != .style
        }
        for (offset, idx) in visible.enumerated() where list.atoms[idx].type == .binaryOperator {
            if offset == 0 {
                list.atoms[idx].type = .unaryOperator
            } else {
                let prev = list.atoms[visible[offset - 1]].type
                if prev == .binaryOperator || prev == .relation || prev == .open || prev == .punctuation || prev == .largeOperator {
                    list.atoms[idx].type = .unaryOperator
                }
            }
        }
        for (offset, idx) in visible.enumerated().reversed() where list.atoms[idx].type == .binaryOperator {
            if offset == visible.count - 1 {
                list.atoms[idx].type = .unaryOperator
            } else {
                let next = list.atoms[visible[offset + 1]].type
                if next == .binaryOperator || next == .relation || next == .punctuation || next == .close {
                    list.atoms[idx].type = .unaryOperator
                }
            }
        }
    }

    /// Rewrites what SwiftMath cannot parse (Unicode Greek/math symbols,
    /// equation tags, manual delimiter sizes, AMS/mathtools spellings, TeX
    /// spacing and layout wrappers) into what it can, so formulas render
    /// instead of falling back to their source.
    static func normalized(_ tex: String) -> String {
        var s = normalizeUnicodeMath(tex)
        var tag: String?
        if let range = s.range(of: #"\\tag(\*?)\{([^{}]*)\}"#, options: .regularExpression) {
            let match = s[range]
            let number = match.drop { $0 != "{" }.dropFirst().dropLast()
            tag = match.hasPrefix(#"\tag*"#) ? String(number) : "(\(number))"
            s.removeSubrange(range)
        }
        // Standard LaTeX differential thin space `\mathop{}\!` before `d`.
        s = s.replacingOccurrences(of: #"\\mathop\{\}\\!"#, with: #"\\,"#, options: .regularExpression)
        // Balanced-brace rewrites for commands SwiftMath lacks.
        for name in ["label", "hspace", "vspace", "phantom", "hphantom", "vphantom"] {
            s = rewriteOneArg(s, command: name, mode: .drop)
        }
        for name in ["cancel", "bcancel", "xcancel", "smash", "mathrlap", "mathllap", "mathclap", "boxed",
                     "mathop", "mathrel", "mathbin", "mathord", "mathopen", "mathclose", "mathpunct", "mathinner"] {
            s = rewriteOneArg(s, command: name, mode: .unwrap)
        }
        s = rewriteOneArg(s, command: "underbrace", mode: .rename("underline"))
        s = rewriteOneArg(s, command: "overbrace", mode: .rename("overline"))
        s = rewriteTwoArg(s, command: "underset") { a, b in "{\(b)}_{\(a)}" }
        s = rewriteTwoArg(s, command: "overset") { a, b in "{\(b)}^{\(a)}" }
        s = rewriteTwoArg(s, command: "stackrel") { a, b in "{\(b)}^{\(a)}" }
        s = rewriteArrayEnv(s)
        for (pattern, replacement) in replacements {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        if let tag { s += #"\qquad \text{"# + tag + "}" }
        return s
    }

    private enum OneArgMode {
        case drop
        case unwrap
        case rename(String)
    }

    /// Rewrites `\command*?([opt]){arg}` while respecting nested braces.
    private static func rewriteOneArg(_ input: String, command: String, mode: OneArgMode) -> String {
        let needle = "\\" + command
        guard input.contains(needle) else { return input }
        var out = ""
        var i = input.startIndex
        while i < input.endIndex {
            guard let range = input.range(of: needle, range: i..<input.endIndex) else {
                out.append(contentsOf: input[i...])
                break
            }
            out.append(contentsOf: input[i..<range.lowerBound])
            var cursor = range.upperBound
            if cursor < input.endIndex, input[cursor].isLetter {
                out.append(contentsOf: input[range])
                i = cursor
                continue
            }
            if cursor < input.endIndex, input[cursor] == "*" {
                cursor = input.index(after: cursor)
            }
            cursor = skipSpaces(in: input, from: cursor)
            if cursor < input.endIndex, input[cursor] == "[",
               let closeBracket = matchingDelimiter(in: input, open: cursor, openChar: "[", closeChar: "]") {
                cursor = skipSpaces(in: input, from: input.index(after: closeBracket))
            }
            if cursor < input.endIndex, input[cursor] == "{",
               let closeBrace = matchingDelimiter(in: input, open: cursor, openChar: "{", closeChar: "}") {
                let inner = String(input[input.index(after: cursor)..<closeBrace])
                switch mode {
                case .drop: break
                case .unwrap: out.append("{\(inner)}")
                case let .rename(newName): out.append("\\\(newName){\(inner)}")
                }
                i = input.index(after: closeBrace)
            } else {
                switch mode {
                case .drop, .unwrap: break
                case let .rename(newName): out.append("\\\(newName)")
                }
                i = cursor
            }
        }
        return out
    }

    /// Rewrites `\command{first}{second}` with nested-brace awareness.
    private static func rewriteTwoArg(_ input: String, command: String, combine: (String, String) -> String) -> String {
        let needle = "\\" + command
        guard input.contains(needle) else { return input }
        var out = ""
        var i = input.startIndex
        while i < input.endIndex {
            guard let range = input.range(of: needle, range: i..<input.endIndex) else {
                out.append(contentsOf: input[i...])
                break
            }
            out.append(contentsOf: input[i..<range.lowerBound])
            var cursor = range.upperBound
            if cursor < input.endIndex, input[cursor].isLetter {
                out.append(contentsOf: input[range])
                i = cursor
                continue
            }
            cursor = skipSpaces(in: input, from: cursor)
            guard cursor < input.endIndex, input[cursor] == "{",
                  let end1 = matchingDelimiter(in: input, open: cursor, openChar: "{", closeChar: "}")
            else {
                out.append(contentsOf: input[range])
                i = range.upperBound
                continue
            }
            let first = String(input[input.index(after: cursor)..<end1])
            let start2 = skipSpaces(in: input, from: input.index(after: end1))
            guard start2 < input.endIndex, input[start2] == "{",
                  let end2 = matchingDelimiter(in: input, open: start2, openChar: "{", closeChar: "}")
            else {
                out.append(contentsOf: input[range])
                i = range.upperBound
                continue
            }
            let second = String(input[input.index(after: start2)..<end2])
            out.append(combine(first, second))
            i = input.index(after: end2)
        }
        return out
    }

    /// Converts `\begin{array}{colspec}...\end{array}` into `\begin{matrix}...\end{matrix}`.
    private static func rewriteArrayEnv(_ input: String) -> String {
        let needle = #"\begin{array}"#
        guard input.contains(needle) else { return input }
        var out = ""
        var i = input.startIndex
        while i < input.endIndex {
            guard let range = input.range(of: needle, range: i..<input.endIndex) else {
                out.append(contentsOf: input[i...])
                break
            }
            out.append(contentsOf: input[i..<range.lowerBound])
            out.append(#"\begin{matrix}"#)
            var cursor = skipSpaces(in: input, from: range.upperBound)
            if cursor < input.endIndex, input[cursor] == "[",
               let endOpt = matchingDelimiter(in: input, open: cursor, openChar: "[", closeChar: "]") {
                cursor = skipSpaces(in: input, from: input.index(after: endOpt))
            }
            if cursor < input.endIndex, input[cursor] == "{",
               let endSpec = matchingDelimiter(in: input, open: cursor, openChar: "{", closeChar: "}") {
                cursor = input.index(after: endSpec)
            }
            i = cursor
        }
        return out.replacingOccurrences(of: #"\end{array}"#, with: #"\end{matrix}"#)
    }

    private static func skipSpaces(in s: String, from index: String.Index) -> String.Index {
        var i = index
        while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
        return i
    }

    private static func matchingDelimiter(in s: String, open: String.Index, openChar: Character, closeChar: Character) -> String.Index? {
        var depth = 0
        var i = open
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\\" {
                i = s.index(after: i)
                if i < s.endIndex { i = s.index(after: i) }
                continue
            }
            if ch == openChar { depth += 1 }
            else if ch == closeChar {
                depth -= 1
                if depth == 0 { return i }
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static let unicodeSymbols: [Character: String] = [
        // Lowercase Greek (standard + Mathematical Italic block)
        "α": #"\alpha"#, "𝛼": #"\alpha"#,
        "β": #"\beta"#, "𝛽": #"\beta"#,
        "γ": #"\gamma"#, "𝛾": #"\gamma"#,
        "δ": #"\delta"#, "𝛿": #"\delta"#,
        "ε": #"\varepsilon"#, "𝜀": #"\varepsilon"#,
        "ϵ": #"\epsilon"#, "𝜖": #"\epsilon"#,
        "ζ": #"\zeta"#, "𝜁": #"\zeta"#,
        "η": #"\eta"#, "𝜂": #"\eta"#,
        "θ": #"\theta"#, "𝜃": #"\theta"#,
        "ϑ": #"\vartheta"#, "𝜗": #"\vartheta"#,
        "ι": #"\iota"#, "𝜄": #"\iota"#,
        "κ": #"\kappa"#, "𝜅": #"\kappa"#,
        "λ": #"\lambda"#, "𝜆": #"\lambda"#,
        "μ": #"\mu"#, "𝜇": #"\mu"#,
        "ν": #"\nu"#, "𝜈": #"\nu"#,
        "ξ": #"\xi"#, "𝜉": #"\xi"#,
        "π": #"\pi"#, "𝜋": #"\pi"#,
        "ϖ": #"\varpi"#, "𝜛": #"\varpi"#,
        "ρ": #"\rho"#, "𝜌": #"\rho"#,
        "ϱ": #"\varrho"#, "𝜚": #"\varrho"#,
        "σ": #"\sigma"#, "𝜎": #"\sigma"#,
        "ς": #"\varsigma"#, "𝜍": #"\varsigma"#,
        "τ": #"\tau"#, "𝜏": #"\tau"#,
        "υ": #"\upsilon"#, "𝜐": #"\upsilon"#,
        "φ": #"\varphi"#, "𝜑": #"\varphi"#,
        "ϕ": #"\phi"#, "𝜙": #"\phi"#,
        "χ": #"\chi"#, "𝜒": #"\chi"#,
        "ψ": #"\psi"#, "𝜓": #"\psi"#,
        "ω": #"\omega"#, "𝜔": #"\omega"#,
        // Uppercase Greek
        "Γ": #"\Gamma"#, "𝛤": #"\Gamma"#,
        "Δ": #"\Delta"#, "𝛥": #"\Delta"#,
        "Θ": #"\Theta"#, "𝛩": #"\Theta"#,
        "Λ": #"\Lambda"#, "𝛬": #"\Lambda"#,
        "Ξ": #"\Xi"#, "𝛯": #"\Xi"#,
        "Π": #"\Pi"#, "𝛱": #"\Pi"#,
        "Σ": #"\Sigma"#, "𝛴": #"\Sigma"#,
        "Υ": #"\Upsilon"#, "𝛶": #"\Upsilon"#,
        "Φ": #"\Phi"#, "𝛷": #"\Phi"#,
        "Ψ": #"\Psi"#, "𝛹": #"\Psi"#,
        "Ω": #"\Omega"#, "𝛺": #"\Omega"#,
        // Common math operators & relations
        "−": "-",
        "×": #"\times"#,
        "÷": #"\div"#,
        "·": #"\cdot"#, "⋅": #"\cdot"#,
        "±": #"\pm"#,
        "∓": #"\mp"#,
        "≤": #"\leq"#, "⩽": #"\leq"#,
        "≥": #"\geq"#, "⩾": #"\geq"#,
        "≠": #"\neq"#,
        "≈": #"\approx"#,
        "≡": #"\equiv"#,
        "∼": #"\sim"#,
        "≃": #"\simeq"#,
        "≅": #"\cong"#,
        "∝": #"\propto"#,
        "∈": #"\in"#,
        "∉": #"\notin"#,
        "⊂": #"\subset"#,
        "⊃": #"\supset"#,
        "⊆": #"\subseteq"#,
        "⊇": #"\supseteq"#,
        "∪": #"\cup"#,
        "∩": #"\cap"#,
        "∅": #"\emptyset"#,
        "∞": #"\infty"#,
        "∂": #"\partial"#,
        "∇": #"\nabla"#,
        "∀": #"\forall"#,
        "∃": #"\exists"#,
        "¬": #"\neg"#,
        "∧": #"\wedge"#,
        "∨": #"\vee"#,
        "→": #"\rightarrow"#,
        "←": #"\leftarrow"#,
        "↔": #"\leftrightarrow"#,
        "⇒": #"\Rightarrow"#,
        "⇐": #"\Leftarrow"#,
        "⇔": #"\Leftrightarrow"#,
        "↦": #"\mapsto"#,
        "∑": #"\sum"#,
        "∏": #"\prod"#,
        "∫": #"\int"#,
        "∮": #"\oint"#,
        "⋯": #"\cdots"#,
        "…": #"\ldots"#,
        "⟨": #"\langle"#, "〈": #"\langle"#,
        "⟩": #"\rangle"#, "〉": #"\rangle"#,
        "‖": #"\Vert"#,
        "′": "'",
        "″": "''",
        "°": #"^\circ"#,
        "ℏ": #"\hbar"#,
        "ℓ": #"\ell"#,
        "ℝ": #"\mathbb{R}"#,
        "ℤ": #"\mathbb{Z}"#,
        "ℕ": #"\mathbb{N}"#,
        "ℚ": #"\mathbb{Q}"#,
        "ℂ": #"\mathbb{C}"#,
    ]

    /// Replaces Unicode Greek letters and math operators with LaTeX commands
    /// outside `\text{…}` so SwiftMath (which drops non-ASCII Greek) renders them.
    private static func normalizeUnicodeMath(_ input: String) -> String {
        guard !input.utf8.allSatisfy({ $0 < 0x80 }) else { return input }
        var out = ""
        out.reserveCapacity(input.count + 16)
        let chars = Array(input)
        var textBraceDepth: Int?
        var recent = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if let depth = textBraceDepth {
                out.append(ch)
                if ch == "\\", i + 1 < chars.count {
                    i += 1
                    out.append(chars[i])
                } else if ch == "{" {
                    textBraceDepth = depth + 1
                } else if ch == "}" {
                    textBraceDepth = depth > 1 ? depth - 1 : nil
                }
                i += 1
                continue
            }
            if ch == "{", recent.hasSuffix(#"\text"#) || recent.hasSuffix(#"\textrm"#) || recent.hasSuffix(#"\mbox"#) {
                textBraceDepth = 1
                out.append(ch)
                recent = ""
                i += 1
                continue
            }
            if let cmd = unicodeSymbols[ch] {
                if cmd.hasPrefix("\\"), out.hasSuffix("\\") { out.append(" ") }
                out.append(cmd)
                if cmd.hasPrefix("\\"),
                   cmd.last?.isASCII == true, cmd.last?.isLetter == true,
                   i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isLetter {
                    out.append(" ")
                }
                recent = ""
                i += 1
                continue
            }
            out.append(ch)
            if ch == "\\" {
                recent = "\\"
            } else if ch.isASCII, ch.isLetter {
                recent.append(ch)
            } else if !ch.isWhitespace {
                recent = ""
            }
            i += 1
        }
        return out
    }

    private static let replacements: [(String, String)] = [
        // Manual delimiter sizes and spacing/layout glue.
        (#"\\[Bb]igg?[lmr]?(?![a-zA-Z])"#, ""),
        (#"\\middle(?![a-zA-Z])"#, ""),
        (#"\\(hskip|vskip|kern|mkern|mskip)\s*[+-]?(?:\d+\.?\d*|\.\d+)\s*(?:pt|em|ex|mu|mm|cm|in|pc|bp|dd|cc|sp)\s*"#, ""),
        (#"\\\\\*?\s*\[[^\]]*\]"#, #"\\\\"#),
        (#"\\(notag|nonumber|allowbreak|strut|mathstrut)(?![a-zA-Z])"#, ""),
        // Font size switches mean nothing to a one-size renderer.
        (#"\\(tiny|scriptsize|footnotesize|small|normalsize|large|Large|LARGE|huge|Huge)(?![a-zA-Z])\s?"#, ""),
        // Font and operator aliases.
        (#"\\operatorname\*?(?![a-zA-Z])"#, #"\\mathrm"#),
        (#"\\(boldsymbol|pmb)(?![a-zA-Z])"#, #"\\bm"#),
        (#"\\mathscr(?![a-zA-Z])"#, #"\\mathcal"#),
        (#"\\(mathbbm|mathds)(?![a-zA-Z])"#, #"\\mathbb"#),
        (#"\\(mbox|hbox|textup|textnormal)(?![a-zA-Z])"#, #"\\text"#),
        (#"\\emph(?![a-zA-Z])"#, #"\\textit"#),
        // Common arXiv author macros left unexpanded by LaTeXML (`\calOmega`, `\calL`, …).
        (#"\\cal(Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Upsilon|Phi|Psi|Omega)(?![a-zA-Z])"#, #"\\$1"#),
        (#"\\cal([A-Z])(?![a-zA-Z])"#, #"\\mathcal{$1}"#),
        // AMS / mathtools symbols missing in SwiftMath.
        (#"\\(coloneqq|defeq)(?![a-zA-Z])"#, ":="),
        (#"\\eqqcolon(?![a-zA-Z])"#, "=:"),
        (#"\\Coloneqq(?![a-zA-Z])"#, "::="),
        (#"\\Eqqcolon(?![a-zA-Z])"#, "=::"),
        (#"\\triangleq(?![a-zA-Z])"#, #"\\doteq"#),
        (#"\\implies(?![a-zA-Z])"#, #"\\Longrightarrow"#),
        (#"\\impliedby(?![a-zA-Z])"#, #"\\Longleftarrow"#),
        (#"\\dots[bmi](?![a-zA-Z])"#, #"\\cdots"#),
        (#"\\dots[co]?(?![a-zA-Z])"#, #"\\ldots"#),
        (#"\\[dt]frac(?![a-zA-Z])"#, #"\\frac"#),
        (#"\\[dt]binom(?![a-zA-Z])"#, #"\\binom"#),
        (#"\\widehat(?![a-zA-Z])"#, #"\\hat"#),
        (#"\\widetilde(?![a-zA-Z])"#, #"\\tilde"#),
        (#"\\dddot(?![a-zA-Z])"#, #"\\ddot"#),
        (#"\\overrightarrow(?![a-zA-Z])"#, #"\\vec"#),
        (#"\\overleftarrow(?![a-zA-Z])"#, #"\\bar"#),
        (#"\\[lr]Vert(?![a-zA-Z])"#, #"\\Vert"#),
        (#"\\[lr]vert(?![a-zA-Z])"#, #"\\vert"#),
        (#"\\varnothing(?![a-zA-Z])"#, #"\\emptyset"#),
        (#"\\(leqslant|lesssim|preceq)(?![a-zA-Z])"#, #"\\leq"#),
        (#"\\(geqslant|gtrsim|succeq)(?![a-zA-Z])"#, #"\\geq"#),
        (#"\\smallsetminus(?![a-zA-Z])"#, #"\\setminus"#),
        (#"\\subsetneq(?![a-zA-Z])"#, #"\\subset"#),
        (#"\\supsetneq(?![a-zA-Z])"#, #"\\supset"#),
        (#"\\(hookrightarrow|rightharpoonup|rightharpoondown|leadsto|twoheadrightarrow)(?![a-zA-Z])"#, #"\\rightarrow"#),
        (#"\\(hookleftarrow|leftharpoonup|leftharpoondown)(?![a-zA-Z])"#, #"\\leftarrow"#),
        (#"\\not\s*\\in(?![a-zA-Z])"#, #"\\notin"#),
        (#"\\not\s*="#, #"\\neq"#),
        (#"\\iint(?![a-zA-Z])"#, #"\\int\\!\\!\\int"#),
        (#"\\iiint(?![a-zA-Z])"#, #"\\int\\!\\!\\int\\!\\!\\int"#),
        (#"\\argmin(?![a-zA-Z])"#, #"\\mathrm{argmin}"#),
        (#"\\argmax(?![a-zA-Z])"#, #"\\mathrm{argmax}"#),
        (#"\\:"#, #"\\>"#),
        (#"\\thinspace(?![a-zA-Z])"#, #"\\,"#),
        (#"\\medspace(?![a-zA-Z])"#, #"\\>"#),
        (#"\\(thickspace|enspace)(?![a-zA-Z])"#, #"\\;"#),
        (#"\\negthinspace(?![a-zA-Z])"#, #"\\!"#),
        // Environments SwiftMath knows under unstarred / canonical names.
        (#"\\(?:begin|end)\{equation\*?\}"#, ""),
        (#"\\(begin|end)\{(?:align\*?|aligned\*|eqnarray\*)\}"#, #"\\$1{aligned}"#),
        (#"\\(begin|end)\{(?:gather\*|multline\*?)\}"#, #"\\$1{gather}"#),
        (#"\\(begin|end)\{[dr]cases\}"#, #"\\$1{cases}"#),
        (#"\\(begin|end)\{smallmatrix\}"#, #"\\$1{matrix}"#),
        (#"\\(begin|end)\{psmallmatrix\}"#, #"\\$1{pmatrix}"#),
        (#"\\(begin|end)\{bsmallmatrix\}"#, #"\\$1{bmatrix}"#),
        // SwiftMath's `textcolor` force-unwraps `MTCTLineDisplay`; `color` renders safely.
        (#"\\textcolor(?![a-zA-Z])"#, #"\\color"#),
    ]
}
