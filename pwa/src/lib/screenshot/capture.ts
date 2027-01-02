// A picture of the page as it is on the screen, drawn by the browser from a copy of the page: no permission dialog, no package, nothing leaves the
// device. Works in Safari (also on the iPhone), Firefox and Chrome. Embedded documents (PDF previews) belong to the browser, a page cannot read them:
// they become a labelled box and `missing` says so. This folder uses nothing else of the app, so that other apps can take it over.

export interface Snapshot {
	width: number;
	height: number;
	scale: number;
	/** Something on the page (an embedded document) could not be copied. */
	missing: boolean;
	/** The page as markup, without the fonts. */
	markup: string;
	css: string[];
	background: string;
	root: { className: string; style: string; attributes: [string, string][] };
}

const XHTML = 'http://www.w3.org/1999/xhtml';
/** Safari on the iPhone refuses larger canvases. */
const MAX_PIXELS = 12_000_000;

/** Copies the page now, in one go: what opens afterwards is not on the picture. `missingLabel` stands where a document cannot be copied. */
export function snapshot(missingLabel: string): Snapshot {
	const page = document.documentElement;
	const width = window.innerWidth;
	const height = window.innerHeight;
	const scale = Math.min(window.devicePixelRatio || 1, 2, Math.sqrt(MAX_PIXELS / (width * height)));
	const copy = document.body.cloneNode(true) as HTMLElement;
	const missing = transfer(document.body, copy, missingLabel, scale);
	// The body moves by the scroll position, what is fixed to the window stays where it is.
	copy.style.marginTop = `${-window.scrollY}px`;
	copy.style.marginLeft = `${-window.scrollX}px`;
	copy.style.width = `${document.body.offsetWidth}px`;
	const look = getComputedStyle(page);
	const body = getComputedStyle(document.body).backgroundColor;
	const clear = /^(transparent|rgba\(0, 0, 0, 0\))$/;
	return {
		width,
		height,
		scale,
		missing,
		markup: new XMLSerializer().serializeToString(copy),
		css: [...document.styleSheets].flatMap(rules),
		background: !clear.test(body) ? body : !clear.test(look.backgroundColor) ? look.backgroundColor : look.colorScheme.includes('dark') ? '#000' : '#fff',
		root: {
			className: page.className,
			style: `${page.getAttribute('style') ?? ''};font-size:${look.fontSize};color-scheme:${look.colorScheme}`,
			attributes: [...page.attributes].filter((a) => a.name.startsWith('data-') || a.name === 'lang').map((a) => [a.name, a.value])
		}
	};
}

/** Draws the copy. Fails when the browser does not allow it; the caller then offers to choose a picture. */
export async function draw(shot: Snapshot): Promise<HTMLCanvasElement> {
	const css = (await Promise.all(shot.css.map(withFonts))).join('\n');
	const svg = document.implementation.createDocument('http://www.w3.org/2000/svg', 'svg');
	const root = svg.documentElement;
	root.setAttribute('width', String(shot.width));
	root.setAttribute('height', String(shot.height));
	root.setAttribute('class', shot.root.className);
	root.setAttribute('style', shot.root.style);
	for (const [name, value] of shot.root.attributes) root.setAttribute(name, value);
	// Safari draws shadows at the wrong place in such a picture (WebKit 26), so they stay out there. All browsers of the iPhone are WebKit.
	const webkit = /AppleWebKit/.test(navigator.userAgent) && !/Chrome|Chromium/.test(navigator.userAgent);
	const still = (webkit ? '*,*::before,*::after{box-shadow:none!important}' : '') + '*,*::before,*::after{animation:none!important;transition:none!important;caret-color:transparent!important;scrollbar-width:none!important}';
	const frame = `<foreignObject x="0" y="0" width="${shot.width}" height="${shot.height}"><div xmlns="${XHTML}" style="position:relative;width:${shot.width}px;height:${shot.height}px;overflow:hidden;transform:translate(0)"><style>${escapeText(css)}\n${still}</style>${shot.markup}</div></foreignObject>`;
	// Characters XML does not know would make the whole picture fail.
	// eslint-disable-next-line no-control-regex
	const text = new XMLSerializer().serializeToString(root).replace(/\/>$/, `>${frame}</svg>`).replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g, '');
	const image = new Image();
	image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(text)}`;
	await image.decode();
	const canvas = document.createElement('canvas');
	canvas.width = Math.round(shot.width * shot.scale);
	canvas.height = Math.round(shot.height * shot.scale);
	const pen = canvas.getContext('2d');
	if (!pen) throw new Error('no canvas');
	const paint = () => {
		pen.fillStyle = shot.background;
		pen.fillRect(0, 0, canvas.width, canvas.height);
		pen.drawImage(image, 0, 0, canvas.width, canvas.height);
	};
	paint();
	// Safari has the fonts and pictures inside ready only some moments after the first drawing.
	for (const wait of [60, 180]) {
		await new Promise((later) => setTimeout(later, wait));
		paint();
	}
	// One colour only, or not readable: no picture.
	const sample = pen.getImageData(0, 0, canvas.width, canvas.height).data;
	const first = sample.slice(0, 3).join();
	let empty = true;
	for (let i = 0; empty && i < sample.length; i += 4 * 97) empty = sample.slice(i, i + 3).join() === first;
	if (empty) throw new Error('empty picture');
	return canvas;
}

function escapeText(text: string) {
	return text.replace(/&/g, '&amp;').replace(/</g, '&lt;');
}

function rules(sheet: CSSStyleSheet): string[] {
	try {
		// Addresses in a sheet are relative to the sheet, not to the page.
		return [...sheet.cssRules].map((rule) =>
			rule.cssText.startsWith('@font-face') ? rule.cssText.replace(/url\(["']?([^"')]+)["']?\)/g, (_, url) => `url("${new URL(url, sheet.href ?? document.baseURI)}")`) : rule.cssText
		);
	} catch {
		return []; // a sheet of another server
	}
}

/** A font rule with the font in it, or nothing when the page does not use that font now. */
async function withFonts(rule: string): Promise<string> {
	if (!rule.startsWith('@font-face')) return rule;
	const family = /font-family:\s*["']?([^;"']+)/.exec(rule)?.[1]?.trim();
	const range = /unicode-range:\s*([^;}]+)/.exec(rule)?.[1]?.replace(/\s/g, '').toUpperCase();
	const used = [...document.fonts].some(
		(f) => f.status === 'loaded' && f.family.replace(/["']/g, '') === family && (!range || f.unicodeRange.replace(/\s/g, '').toUpperCase() === range)
	);
	const url = /url\(["']?([^"')]+)["']?\)/.exec(rule)?.[1];
	if (!used || !url) return '';
	if (url.startsWith('data:')) return rule;
	try {
		const answer = await fetch(url);
		if (!answer.ok) return '';
		const bytes = new Uint8Array(await answer.arrayBuffer());
		let text = '';
		for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
		return rule.replace(/src:[^;}]+/, `src: url("data:font/woff2;base64,${btoa(text)}") format("woff2")`);
	} catch {
		return ''; // the font of the device stands in
	}
}

/** Takes over what a copy of the markup lacks: typed values, pictures, scroll positions. Returns whether something had to stay out. */
function transfer(from: Element, to: Element, missingLabel: string, scale: number): boolean {
	let missing = false;
	// From the end, because the lists of both change only where a node was already dealt with.
	const pairs: [Element, Element][] = [];
	const walk = (a: Element, b: Element) => {
		pairs.push([a, b]);
		for (let i = 0; i < a.children.length; i++) walk(a.children[i], b.children[i]);
	};
	walk(from, to);
	for (const [a, b] of pairs.reverse()) {
		const tag = a.localName;
		if (tag === 'script' || tag === 'noscript' || tag === 'template' || tag === 'link') {
			b.remove();
			continue;
		}
		if (a instanceof HTMLIFrameElement || tag === 'embed' || tag === 'object' || tag === 'video') {
			if (a.getClientRects().length > 0) missing = true;
			b.replaceWith(box(a, missingLabel));
			continue;
		}
		if (a instanceof HTMLImageElement) {
			b.removeAttribute('srcset');
			b.removeAttribute('loading');
			b.setAttribute('src', pixels(a, a.naturalWidth, a.naturalHeight, scale));
		} else if (a instanceof HTMLCanvasElement) {
			const image = document.createElement('img');
			image.className = a.className;
			image.style.cssText = a.style.cssText;
			image.style.width = `${a.clientWidth}px`;
			image.style.height = `${a.clientHeight}px`;
			image.src = pixels(a, a.width, a.height, scale);
			b.replaceWith(image);
		} else if (a instanceof HTMLInputElement) {
			if (a.type === 'password') b.setAttribute('value', '•'.repeat(a.value.length));
			else if (a.type !== 'file') b.setAttribute('value', a.value);
			b.toggleAttribute('checked', a.checked);
		} else if (a instanceof HTMLTextAreaElement) {
			b.textContent = a.value;
		} else if (a instanceof HTMLOptionElement) {
			b.toggleAttribute('selected', a.selected);
		}
		if (!(a instanceof HTMLElement) || !(b instanceof HTMLElement)) continue;
		if (a !== document.body && (a.scrollTop || a.scrollLeft)) {
			for (const child of b.children) if (child instanceof HTMLElement || child instanceof SVGElement) child.style.translate = `${-a.scrollLeft}px ${-a.scrollTop}px`;
		}
		if (getComputedStyle(a).position === 'sticky') {
			const stuck = a.getBoundingClientRect();
			const before = a.style.cssText;
			a.style.setProperty('position', 'static', 'important');
			const natural = a.getBoundingClientRect();
			a.style.cssText = before;
			b.style.position = 'relative';
			b.style.inset = `${stuck.top - natural.top}px auto auto ${stuck.left - natural.left}px`;
		}
	}
	return missing;
}

/** What an image or canvas shows, not larger than it stands on the page. */
function pixels(source: HTMLImageElement | HTMLCanvasElement, width: number, height: number, scale: number): string {
	const shown = source.getBoundingClientRect();
	const canvas = document.createElement('canvas');
	const fit = Math.min(1, Math.max((shown.width * scale) / (width || 1), (shown.height * scale) / (height || 1)));
	canvas.width = Math.max(1, Math.round((width || shown.width * scale) * fit));
	canvas.height = Math.max(1, Math.round((height || shown.height * scale) * fit));
	try {
		canvas.getContext('2d')?.drawImage(source, 0, 0, canvas.width, canvas.height);
		return canvas.toDataURL('image/png');
	} catch {
		return 'data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw=='; // a picture of another server stays out
	}
}

function box(of: Element, label: string): HTMLElement {
	const shown = of.getBoundingClientRect();
	const element = document.createElement('div');
	element.textContent = label;
	element.style.cssText = `display:${shown.width ? 'flex' : 'none'};box-sizing:border-box;width:${shown.width}px;height:${shown.height}px;align-items:center;justify-content:center;padding:1rem;text-align:center;border:2px dashed #888;border-radius:8px;background:#eee;color:#333;font-size:14px`;
	return element;
}
