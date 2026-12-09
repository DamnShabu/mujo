
// Appended to pi-learn's quiz.ts by nixos/apps/pi/pi.nix: the terminal can't
// render LaTeX, so `$6 \div \frac12$` becomes `6 ÷ ½` before display.
// ponytail: covers common inline math only; matrices/align etc. stay raw.
const TEX_SYMBOLS: Record<string, string> = {
	div: "÷", times: "×", cdot: "·", pm: "±", mp: "∓", le: "≤", leq: "≤", ge: "≥", geq: "≥",
	ne: "≠", neq: "≠", approx: "≈", equiv: "≡", infty: "∞", to: "→", rightarrow: "→",
	Rightarrow: "⇒", leftarrow: "←", ldots: "…", dots: "…", cdots: "⋯", degree: "°", circ: "°",
	pi: "π", theta: "θ", alpha: "α", beta: "β", gamma: "γ", delta: "δ", Delta: "Δ", lambda: "λ",
	mu: "μ", sigma: "σ", Sigma: "Σ", omega: "ω", sum: "Σ", prod: "∏", in: "∈", notin: "∉",
	subset: "⊂", cup: "∪", cap: "∩", forall: "∀", exists: "∃", neg: "¬", land: "∧", lor: "∨",
	angle: "∠", perp: "⊥", parallel: "∥", "%": "%", "$": "$", "{": "{", "}": "}",
};
const VULGAR: Record<string, string> = {
	"1/2": "½", "1/3": "⅓", "2/3": "⅔", "1/4": "¼", "3/4": "¾", "1/5": "⅕", "1/6": "⅙", "1/8": "⅛",
};
const SUPERSCRIPT: Record<string, string> = {
	"0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
	"+": "⁺", "-": "⁻", n: "ⁿ", i: "ⁱ",
};

function texMath(m: string): string {
	const group = String.raw`\s*(?:\{([^{}]*)\}|([^\s\\{}]))`;
	const wrap = (x: string) => (/^\w+$/.test(x) ? x : `(${x})`);
	let prev;
	do {
		prev = m;
		m = m
			.replace(/\\(?:text|mathrm|mathbf|mathit|operatorname)\s*\{([^{}]*)\}/g, "$1")
			.replace(new RegExp(String.raw`\\[dt]?frac${group}${group}`, "g"), (_, a1, a2, b1, b2) => {
				const a = (a1 ?? a2).trim(), b = (b1 ?? b2).trim();
				return VULGAR[`${a}/${b}`] ?? `${wrap(a)}/${wrap(b)}`;
			})
			.replace(new RegExp(String.raw`\\sqrt${group}`, "g"), (_, a1, a2) => `√${wrap((a1 ?? a2).trim())}`)
			.replace(new RegExp(String.raw`\^${group}`, "g"), (_, a1, a2) => {
				const e = (a1 ?? a2).trim();
				return [...e].every((c) => c in SUPERSCRIPT) ? [...e].map((c) => SUPERSCRIPT[c]).join("") : `^${wrap(e)}`;
			});
	} while (m !== prev);
	return m
		.replace(/\\left|\\right/g, "")
		.replace(/\\[,;: ]/g, " ")
		.replace(/\\!/g, "")
		.replace(/\\([A-Za-z]+|[%${}])/g, (_, c) => TEX_SYMBOLS[c] ?? c)
		.replace(/[{}]/g, "");
}

function texToUnicode(s: string): string;
function texToUnicode(s: string | undefined): string | undefined;
function texToUnicode(s: string | undefined): string | undefined {
	if (!s) return s;
	// Only spans that look like math: "$5 and $10" stays as written.
	return s
		.replace(/\$\$([^$]+)\$\$|\$([^$\n]+)\$/g, (whole, d, i) => {
			const m = d ?? i;
			return /[\\^_=]|^\s*\w+(?:[.,]\w+)*\s*$/.test(m) ? texMath(m).trim() : whole;
		})
		.replace(/\\\((.+?)\\\)|\\\[(.+?)\\\]/gs, (_, a, b) => texMath(a ?? b).trim());
}

function texParams<T extends { question: string; details?: string; explanation: string; options: Array<{ label: string; value?: string; description?: string }> }>(p: T): T {
	return {
		...p,
		question: texToUnicode(p.question),
		details: texToUnicode(p.details),
		explanation: texToUnicode(p.explanation),
		// value defaults to the raw label so correctAnswer still matches it
		options: p.options.map((o) => ({ ...o, value: o.value ?? o.label, label: texToUnicode(o.label), description: texToUnicode(o.description) })),
	};
}
