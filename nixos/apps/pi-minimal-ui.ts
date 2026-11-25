/**
 * minimal-ui: tool rows without the full-width colored background box.
 *
 * Every tool row (built-in and extension tools alike) is drawn as plain text
 * behind a thin status bar in the gutter:
 *
 *   │ bash ls -la
 *   │ file-a  file-b
 *
 * The bar is accent while the tool runs, dim when it succeeds and red when it
 * fails. It patches pi's ToolExecutionComponent prototype, so it applies to
 * all tools without re-registering them, including renderShell: "self" ones
 * (the built-in edit), whose own Box background is flattened.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { ToolExecutionComponent } from "@earendil-works/pi-coding-agent";

const PATCH = Symbol.for("minimal-ui.tool-patch");
const BAR = "│";

type Theme = { fg(color: string, text: string): string };
type Line = string;
type Comp = { render(width: number): Line[]; handleMouse?: (e: any) => any };

type ToolRow = {
	children: Comp[];
	contentBox: Comp & { setBgFn(fn: (t: string) => string): void; setPaddingX(n: number): void; paddingY: number };
	contentText: { setCustomBgFn(fn: (t: string) => string): void; setPaddingX(n: number): void; paddingY: number };
	contentTextRegion: Comp;
	selfRenderContainer: Comp & { children: any[] };
	isPartial: boolean;
	result?: { isError?: boolean };
	outputPad: number;
	argsPending: boolean;
	hideComponent: boolean;
	hasRendererDefinition(): boolean;
	getRenderShell(): string;
	updateDisplay(): void;
};

const plain = (text: string) => text;

export default function (pi: ExtensionAPI) {
	let theme: Theme | undefined;

	pi.on("session_start", (_event, ctx) => {
		theme = ctx.ui.theme as unknown as Theme;
	});

	const proto = ToolExecutionComponent.prototype as unknown as ToolRow & Record<PropertyKey, any>;
	proto[PATCH]?.restore();

	const origUpdate = proto.updateDisplay;
	const origRender = (proto as any).render;
	const origMouse = (proto as any).handleMouse;

	const isContent = (row: ToolRow, child: Comp) =>
		child === row.contentBox || child === row.contentTextRegion || child === row.selfRenderContainer;

	/**
	 * Self-shell tools (the built-in edit) paint their own Box background and
	 * padding. Flatten those too, so every tool row looks the same.
	 */
	const flatten = (node: any, depth = 0) => {
		if (!node || depth > 3) return;
		if (node.child) return flatten(node.child, depth); // MouseRegion
		if (typeof node.setBgFn === "function") {
			node.setBgFn(plain);
			node.paddingY = 0;
		}
		if (typeof node.setPaddingX === "function") node.setPaddingX(0);
		for (const c of node.children ?? []) flatten(c, depth + 1);
	};
	const gutterWidth = (row: ToolRow) => row.outputPad + 2;

	proto.updateDisplay = function (this: ToolRow) {
		origUpdate.call(this);
		// Strip the colored background and the blank rows above/below.
		this.contentBox.setBgFn(plain);
		this.contentBox.setPaddingX(0);
		this.contentBox.paddingY = 0;
		this.contentText.setCustomBgFn(plain);
		this.contentText.setPaddingX(0);
		this.contentText.paddingY = 0;
		for (const child of this.selfRenderContainer.children) flatten(child);
	};

	(proto as any).render = function (this: ToolRow, width: number): Line[] {
		if (!theme) return origRender.call(this, width);
		if (this.argsPending) this.updateDisplay();
		if (this.hideComponent) return [];

		const color = this.isPartial ? "accent" : this.result?.isError ? "error" : "borderMuted";
		const prefix = `${" ".repeat(this.outputPad)}${theme.fg(color, BAR)} `;
		const inner = Math.max(1, width - gutterWidth(this));

		const lines: Line[] = [];
		let content = 0;
		for (const child of this.children) {
			if (isContent(this, child)) {
				const rendered = child.render(inner);
				content += rendered.length;
				for (const line of rendered) lines.push(prefix + line);
			} else {
				lines.push(...child.render(width));
			}
		}
		// A self-shell tool that rendered nothing (and has no images) stays hidden.
		return content === 0 && lines.every((l) => l === "") ? [] : lines;
	};

	(proto as any).handleMouse = function (this: ToolRow, event: any) {
		if (!theme) return origMouse.call(this, event);
		// Children are laid out at the inner width, shifted right by the gutter.
		const g = gutterWidth(this);
		let y = 0;
		for (const child of this.children) {
			const content = isContent(this, child);
			const w = content ? Math.max(1, event.width - g) : event.width;
			const h = child.render(w).length;
			if (event.y >= y && event.y < y + h) {
				if (!child.handleMouse) return undefined;
				return child.handleMouse({
					...event,
					x: content ? event.x - g : event.x,
					y: event.y - y,
					width: w,
					height: h,
				});
			}
			y += h;
		}
		return undefined;
	};

	proto[PATCH] = {
		restore() {
			proto.updateDisplay = origUpdate;
			(proto as any).render = origRender;
			(proto as any).handleMouse = origMouse;
			delete proto[PATCH];
		},
	};
}
