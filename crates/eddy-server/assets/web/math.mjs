import { escapeHtml } from "./format.mjs";

const GREEK = {
  alpha: "\u03B1", beta: "\u03B2", gamma: "\u03B3", delta: "\u03B4",
  epsilon: "\u03F5", varepsilon: "\u03B5", zeta: "\u03B6", eta: "\u03B7",
  theta: "\u03B8", vartheta: "\u03D1", iota: "\u03B9", kappa: "\u03BA",
  lambda: "\u03BB", mu: "\u03BC", nu: "\u03BD", xi: "\u03BE",
  pi: "\u03C0", varpi: "\u03D6", rho: "\u03C1", varrho: "\u03F1",
  sigma: "\u03C3", varsigma: "\u03C2", tau: "\u03C4", upsilon: "\u03C5",
  phi: "\u03D5", varphi: "\u03C6", chi: "\u03C7", psi: "\u03C8",
  omega: "\u03C9",
  Gamma: "\u0393", Delta: "\u0394", Theta: "\u0398", Lambda: "\u039B",
  Xi: "\u039E", Pi: "\u03A0", Sigma: "\u03A3", Upsilon: "\u03A5",
  Phi: "\u03A6", Psi: "\u03A8", Omega: "\u03A9",
};

const OPERATORS = {
  pm: "\u00B1", mp: "\u2213", times: "\u00D7", div: "\u00F7",
  cdot: "\u22C5", cdotp: "\u22C5", ast: "\u2217", star: "\u22C6",
  circ: "\u2218", bullet: "\u2022", oplus: "\u2295", otimes: "\u2297",
  odot: "\u2299", cap: "\u2229", cup: "\u222A", sqcap: "\u2293",
  sqcup: "\u2294", vee: "\u2228", wedge: "\u2227", land: "\u2227",
  lor: "\u2228", lnot: "\u00AC", neg: "\u00AC", setminus: "\u2216",
  leq: "\u2264", le: "\u2264", geq: "\u2265", ge: "\u2265",
  neq: "\u2260", ne: "\u2260", approx: "\u2248", equiv: "\u2261",
  sim: "\u223C", simeq: "\u2243", cong: "\u2245", propto: "\u221D",
  ll: "\u226A", gg: "\u226B", mid: "\u2223", parallel: "\u2225",
  perp: "\u22A5", in: "\u2208", notin: "\u2209", ni: "\u220B",
  subset: "\u2282", supset: "\u2283", subseteq: "\u2286", supseteq: "\u2287",
  to: "\u2192", rightarrow: "\u2192", leftarrow: "\u2190", gets: "\u2190",
  leftrightarrow: "\u2194", Rightarrow: "\u21D2", Leftarrow: "\u21D0",
  Leftrightarrow: "\u21D4", iff: "\u27FA", implies: "\u27F9",
  mapsto: "\u21A6", longrightarrow: "\u27F6", longleftarrow: "\u27F5",
  uparrow: "\u2191", downarrow: "\u2193",
  forall: "\u2200", exists: "\u2203", nexists: "\u2204",
  partial: "\u2202", nabla: "\u2207", infty: "\u221E",
  emptyset: "\u2205", varnothing: "\u2205", aleph: "\u2135",
  hbar: "\u210F", ell: "\u2113", Re: "\u211C", Im: "\u2111",
  wp: "\u2118", angle: "\u2220", degree: "\u00B0", prime: "\u2032",
  dots: "\u2026", ldots: "\u2026", cdots: "\u22EF", vdots: "\u22EE",
  ddots: "\u22F1", colon: ":",
  langle: "\u27E8", rangle: "\u27E9", lfloor: "\u230A", rfloor: "\u230B",
  lceil: "\u2308", rceil: "\u2309", lbrace: "{", rbrace: "}",
  vert: "|", Vert: "\u2016", "|": "\u2016", "{": "{", "}": "}",
  "%": "%", "$": "$", "&": "&", "#": "#", "_": "_",
};

const BIG_OPS = {
  sum: "\u2211",
  prod: "\u220F",
  coprod: "\u2210",
  bigcup: "\u22C3",
  bigcap: "\u22C2",
  bigoplus: "\u2A01",
  bigotimes: "\u2A02",
  int: "\u222B",
  iint: "\u222C",
  iiint: "\u222D",
  oint: "\u222E",
};

const NAMED_FUNCS = new Set([
  "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
  "sinh", "cosh", "tanh", "coth", "exp", "log", "ln", "lg", "det", "dim",
  "gcd", "hom", "ker", "Pr", "arg", "deg", "min", "max", "inf", "sup",
  "lim", "limsup", "liminf", "argmin", "argmax", "mod",
]);

const UNDEROVER_FUNCS = new Set([
  "sum", "prod", "coprod", "bigcup", "bigcap", "bigoplus", "bigotimes",
  "lim", "limsup", "liminf", "min", "max", "inf", "sup", "argmin", "argmax",
]);

const ACCENTS = {
  hat: "^", widehat: "^", bar: "\u00AF", overline: "\u00AF",
  vec: "\u2192", tilde: "~", widetilde: "~", dot: "\u02D9", ddot: "\u00A8",
  check: "\u02C7", acute: "\u00B4", grave: "`", breve: "\u02D8",
};

const SPACES = {
  ",": "0.17em", ":": "0.22em", ";": "0.28em", "!": "-0.17em",
  quad: "1em", qquad: "2em", " ": "0.25em", enspace: "0.5em",
  thinspace: "0.17em", medspace: "0.22em", thickspace: "0.28em",
};

const FONT_VARIANTS = {
  mathrm: "normal",
  textrm: "normal",
  mathbf: "bold",
  textbf: "bold",
  boldsymbol: "bold-italic",
  bm: "bold-italic",
  mathit: "italic",
  textit: "italic",
  mathsf: "sans-serif",
  mathtt: "monospace",
  texttt: "monospace",
  mathbb: "double-struck",
  mathcal: "script",
  mathscr: "script",
  mathfrak: "fraktur",
};

const ENV_DELIMS = {
  matrix: ["", ""],
  smallmatrix: ["", ""],
  pmatrix: ["(", ")"],
  bmatrix: ["[", "]"],
  Bmatrix: ["{", "}"],
  vmatrix: ["|", "|"],
  Vmatrix: ["\u2016", "\u2016"],
  cases: ["{", ""],
  aligned: ["", ""],
  align: ["", ""],
  "align*": ["", ""],
  gather: ["", ""],
  "gather*": ["", ""],
  array: ["", ""],
};

function tokenize(src) {
  const tokens = [];
  let i = 0;
  const n = src.length;
  while (i < n) {
    const ch = src[i];
    if (/\s/.test(ch)) {
      i++;
      continue;
    }
    if (ch === "%") {
      while (i < n && src[i] !== "\n") i++;
      continue;
    }
    if (ch === "\\") {
      i++;
      if (i >= n) break;
      if (src[i] === "\\") {
        tokens.push({ type: "cmd", value: "\\\\" });
        i++;
      } else if (/[A-Za-z]/.test(src[i])) {
        const start = i;
        while (i < n && /[A-Za-z]/.test(src[i])) i++;
        if (i < n && src[i] === "*") i++;
        tokens.push({ type: "cmd", value: src.slice(start, i) });
      } else {
        tokens.push({ type: "cmd", value: src[i] });
        i++;
      }
      continue;
    }
    if (ch === "{" || ch === "}" || ch === "^" || ch === "_" || ch === "&") {
      tokens.push({ type: ch, value: ch });
      i++;
      continue;
    }
    if (/[0-9]/.test(ch)) {
      const start = i;
      while (i < n && /[0-9.]/.test(src[i])) i++;
      tokens.push({ type: "num", value: src.slice(start, i) });
      continue;
    }
    if (/[A-Za-z]/.test(ch)) {
      tokens.push({ type: "ident", value: ch });
      i++;
      continue;
    }
    tokens.push({ type: "op", value: ch });
    i++;
  }
  return tokens;
}

class Parser {
  constructor(tokens, displayMode) {
    this.tokens = tokens;
    this.pos = 0;
    this.displayMode = displayMode;
    this.depth = 0;
  }

  peek() {
    return this.tokens[this.pos] || null;
  }

  next() {
    return this.tokens[this.pos++] || null;
  }

  parseSeq(stopSet) {
    if (++this.depth > 64) {
      throw new Error("Math nesting too deep");
    }
    const items = [];
    while (this.pos < this.tokens.length) {
      const tok = this.peek();
      if (stopSet && stopSet(tok)) break;
      items.push(this.parseAtomWithScripts());
    }
    this.depth--;
    return items.length === 1 ? items[0] : `<mrow>${items.join("")}</mrow>`;
  }

  parseGroupOrAtom() {
    const tok = this.peek();
    if (!tok) return "<mrow></mrow>";
    if (tok.type === "{") {
      this.next();
      const inner = this.parseSeq((t) => t.type === "}");
      if (this.peek()?.type === "}") this.next();
      return inner;
    }
    return this.parseAtom();
  }

  parseOptionalBracket() {
    const tok = this.peek();
    if (!tok || tok.type !== "op" || tok.value !== "[") return null;
    this.next();
    const inner = this.parseSeq((t) => t.type === "op" && t.value === "]");
    if (this.peek()?.type === "op" && this.peek().value === "]") this.next();
    return inner;
  }

  parsePlainTextArg() {
    const tok = this.peek();
    if (!tok) return "";
    if (tok.type !== "{") {
      this.next();
      return tok.value;
    }
    this.next();
    let depth = 1;
    let out = "";
    while (this.pos < this.tokens.length && depth > 0) {
      const t = this.next();
      if (t.type === "{") {
        depth++;
        out += "{";
      } else if (t.type === "}") {
        depth--;
        if (depth > 0) out += "}";
      } else if (t.type === "cmd") {
        if (t.value in OPERATORS) out += OPERATORS[t.value];
        else if (t.value in GREEK) out += GREEK[t.value];
        else if (t.value === " ") out += " ";
        else out += t.value;
      } else {
        out += t.value;
      }
    }
    return out;
  }

  parseAtomWithScripts() {
    const startTok = this.peek();
    const isUnderOver =
      this.displayMode &&
      startTok?.type === "cmd" &&
      UNDEROVER_FUNCS.has(startTok.value);
    let base = this.parseAtom();
    let sub = null;
    let sup = null;
    let primes = 0;

    while (this.pos < this.tokens.length) {
      const t = this.peek();
      if (t.type === "op" && t.value === "'") {
        this.next();
        primes++;
      } else if (t.type === "_" && sub === null) {
        this.next();
        sub = this.parseGroupOrAtom();
      } else if (t.type === "^" && sup === null) {
        this.next();
        sup = this.parseGroupOrAtom();
      } else {
        break;
      }
    }

    if (primes > 0) {
      const primeXml = `<mo>${"\u2032".repeat(primes)}</mo>`;
      sup = sup ? `<mrow>${primeXml}${sup}</mrow>` : primeXml;
    }

    if (sub !== null && sup !== null) {
      return isUnderOver
        ? `<munderover>${base}${sub}${sup}</munderover>`
        : `<msubsup>${base}${sub}${sup}</msubsup>`;
    }
    if (sub !== null) {
      return isUnderOver
        ? `<munder>${base}${sub}</munder>`
        : `<msub>${base}${sub}</msub>`;
    }
    if (sup !== null) {
      return isUnderOver
        ? `<mover>${base}${sup}</mover>`
        : `<msup>${base}${sup}</msup>`;
    }
    return base;
  }

  parseDelimiter() {
    const tok = this.next();
    if (!tok) return "";
    if (tok.type === "op" && tok.value === ".") return "";
    if (tok.type === "cmd") {
      return OPERATORS[tok.value] || tok.value;
    }
    return tok.value;
  }

  parseAtom() {
    const tok = this.next();
    if (!tok) return "<mrow></mrow>";
    if (tok.type === "{") {
      const inner = this.parseSeq((t) => t.type === "}");
      if (this.peek()?.type === "}") this.next();
      return inner;
    }
    if (tok.type === "num") {
      return `<mn>${escapeHtml(tok.value)}</mn>`;
    }
    if (tok.type === "ident") {
      return `<mi>${escapeHtml(tok.value)}</mi>`;
    }
    if (tok.type === "op") {
      return `<mo>${escapeHtml(tok.value)}</mo>`;
    }
    if (tok.type === "}" || tok.type === "&" || tok.type === "^" || tok.type === "_") {
      return `<mo>${escapeHtml(tok.value)}</mo>`;
    }
    if (tok.type === "cmd") {
      return this.parseCommand(tok.value);
    }
    return "";
  }

  parseCommand(cmd) {
    if (cmd === "frac" || cmd === "dfrac" || cmd === "tfrac") {
      const num = this.parseGroupOrAtom();
      const den = this.parseGroupOrAtom();
      return `<mfrac>${num}${den}</mfrac>`;
    }
    if (cmd === "binom" || cmd === "dbinom" || cmd === "tbinom") {
      const num = this.parseGroupOrAtom();
      const den = this.parseGroupOrAtom();
      return `<mrow><mo>(</mo><mfrac linethickness="0">${num}${den}</mfrac><mo>)</mo></mrow>`;
    }
    if (cmd === "sqrt") {
      const root = this.parseOptionalBracket();
      const body = this.parseGroupOrAtom();
      return root ? `<mroot>${body}${root}</mroot>` : `<msqrt>${body}</msqrt>`;
    }
    if (cmd === "left") {
      const open = this.parseDelimiter();
      const body = this.parseSeq((t) => t.type === "cmd" && t.value === "right");
      let close = "";
      if (this.peek()?.type === "cmd" && this.peek().value === "right") {
        this.next();
        close = this.parseDelimiter();
      }
      const openEl = open ? `<mo stretchy="true">${escapeHtml(open)}</mo>` : "";
      const closeEl = close ? `<mo stretchy="true">${escapeHtml(close)}</mo>` : "";
      return `<mrow>${openEl}${body}${closeEl}</mrow>`;
    }
    if (cmd === "big" || cmd === "Big" || cmd === "bigg" || cmd === "Bigg" ||
        cmd === "bigl" || cmd === "bigr" || cmd === "Bigl" || cmd === "Bigr" ||
        cmd === "biggl" || cmd === "biggr" || cmd === "Biggl" || cmd === "Biggr") {
      const d = this.parseDelimiter();
      return d ? `<mo stretchy="true">${escapeHtml(d)}</mo>` : "";
    }
    if (cmd === "begin") {
      const env = this.parsePlainTextArg().trim();
      if (env === "array") {
        // Consume column alignment spec like {cc}
        this.parsePlainTextArg();
      }
      return this.parseEnvironment(env);
    }
    if (cmd === "text" || cmd === "mbox" || cmd === "hbox") {
      const txt = this.parsePlainTextArg();
      return `<mtext>${escapeHtml(txt)}</mtext>`;
    }
    if (cmd === "operatorname" || cmd === "operatorname*") {
      const txt = this.parsePlainTextArg();
      return `<mi mathvariant="normal">${escapeHtml(txt)}</mi>`;
    }
    if (cmd in FONT_VARIANTS) {
      const variant = FONT_VARIANTS[cmd];
      const txt = this.parsePlainTextArg();
      return `<mi mathvariant="${variant}">${escapeHtml(txt)}</mi>`;
    }
    if (cmd in ACCENTS) {
      const base = this.parseGroupOrAtom();
      return `<mover accent="true">${base}<mo>${escapeHtml(ACCENTS[cmd])}</mo></mover>`;
    }
    if (cmd === "underline") {
      const base = this.parseGroupOrAtom();
      return `<munder>${base}<mo>_</mo></munder>`;
    }
    if (cmd === "underbrace") {
      const base = this.parseGroupOrAtom();
      return `<munder>${base}<mo stretchy="true">\u23DF</mo></munder>`;
    }
    if (cmd === "overbrace") {
      const base = this.parseGroupOrAtom();
      return `<mover>${base}<mo stretchy="true">\u23DE</mo></mover>`;
    }
    if (cmd === "not") {
      const next = this.peek();
      if (next?.type === "cmd" && next.value === "in") {
        this.next();
        return "<mo>\u2209</mo>";
      }
      if (next?.type === "op" && next.value === "=") {
        this.next();
        return "<mo>\u2260</mo>";
      }
      return "<mo>\u0338</mo>";
    }
    if (cmd === "displaystyle" || cmd === "textstyle" || cmd === "scriptstyle" || cmd === "limits" || cmd === "nolimits" || cmd === "notag" || cmd === "nonumber") {
      return "";
    }
    if (cmd in SPACES) {
      return `<mspace width="${SPACES[cmd]}"/>`;
    }
    if (cmd in BIG_OPS) {
      return `<mo largeop="true" movablelimits="true">${BIG_OPS[cmd]}</mo>`;
    }
    if (cmd in GREEK) {
      return `<mi>${GREEK[cmd]}</mi>`;
    }
    if (cmd in OPERATORS) {
      return `<mo>${escapeHtml(OPERATORS[cmd])}</mo>`;
    }
    if (NAMED_FUNCS.has(cmd)) {
      return `<mi mathvariant="normal">${escapeHtml(cmd)}</mi>`;
    }
    if (cmd === "\\\\") {
      return "<mspace linebreak=\"newline\"/>";
    }
    return `<mi mathvariant="normal">${escapeHtml("\\" + cmd)}</mi>`;
  }

  parseEnvironment(env) {
    const rows = [];
    let cells = [];
    while (this.pos < this.tokens.length) {
      const tok = this.peek();
      if (tok.type === "cmd" && tok.value === "end") {
        this.next();
        this.parsePlainTextArg();
        break;
      }
      const cell = this.parseSeq(
        (t) =>
          t.type === "&" ||
          (t.type === "cmd" && (t.value === "\\\\" || t.value === "end"))
      );
      cells.push(`<mtd>${cell}</mtd>`);
      const sep = this.peek();
      if (sep?.type === "&") {
        this.next();
      } else if (sep?.type === "cmd" && sep.value === "\\\\") {
        this.next();
        // Skip optional spacing like \\[4pt]
        this.parseOptionalBracket();
        rows.push(`<mtr>${cells.join("")}</mtr>`);
        cells = [];
      } else if (sep?.type === "cmd" && sep.value === "end") {
        this.next();
        this.parsePlainTextArg();
        break;
      } else {
        break;
      }
    }
    if (cells.length > 0) {
      rows.push(`<mtr>${cells.join("")}</mtr>`);
    }
    const table = `<mtable>${rows.join("")}</mtable>`;
    const [open, close] = ENV_DELIMS[env] || ["", ""];
    if (!open && !close) return table;
    const openEl = open ? `<mo stretchy="true">${escapeHtml(open)}</mo>` : "";
    const closeEl = close ? `<mo stretchy="true">${escapeHtml(close)}</mo>` : "";
    return `<mrow>${openEl}${table}${closeEl}</mrow>`;
  }
}

export function renderMathToHtml(tex, displayMode = false) {
  const raw = String(tex ?? "").trim();
  if (!raw) return "";
  try {
    const tokens = tokenize(raw);
    const parser = new Parser(tokens, displayMode);
    const body = parser.parseSeq(null);
    const mode = displayMode ? "block" : "inline";
    return `<math xmlns="http://www.w3.org/1998/Math/MathML" display="${mode}"><semantics>${body}<annotation encoding="application/x-tex">${escapeHtml(raw)}</annotation></semantics></math>`;
  } catch (_) {
    return `<code class="math-fallback">${escapeHtml(raw)}</code>`;
  }
}
