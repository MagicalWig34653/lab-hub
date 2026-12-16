import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

// Card E233DC79: button variant "destructive" is text-destructive on bg-destructive/10 (light) and /20 (dark) over --background.
type Rgb = [number, number, number];
const css = readFileSync('src/routes/layout.css', 'utf8');

function token(block: ':root' | '.dark', name: string): Rgb {
	const body = css.slice(css.indexOf(`${block} {`)).split('}')[0];
	const m = body.match(new RegExp(`--${name}:\\s*oklch\\(([\\d.]+) ([\\d.]+) ([\\d.]+)\\)`));
	if (!m) throw new Error(`${block} --${name} not found`);
	return oklchToSrgb(+m[1], +m[2], +m[3]);
}
function oklchToSrgb(L: number, C: number, h: number): Rgb {
	const a = C * Math.cos((h * Math.PI) / 180), b = C * Math.sin((h * Math.PI) / 180);
	const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3, m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3, s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
	const lin = [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s];
	return lin.map((v) => { const c = Math.min(1, Math.max(0, v)); return c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055; }) as Rgb; // gamma-encoded sRGB, clamped
}
const toLin = (c: number) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
const lum = ([r, g, b]: Rgb) => 0.2126 * toLin(r) + 0.7152 * toLin(g) + 0.0722 * toLin(b);
const mix = (fg: Rgb, bg: Rgb, a: number): Rgb => fg.map((v, i) => v * a + bg[i] * (1 - a)) as Rgb; // browsers blend in sRGB
function ratio(x: Rgb, y: Rgb) {
	const [hi, lo] = [lum(x), lum(y)].sort((p, q) => q - p);
	return (hi + 0.05) / (lo + 0.05);
}
const measure = (block: ':root' | '.dark', alpha: number) => {
	const fg = token(block, 'destructive');
	const r = ratio(fg, mix(fg, token(block, 'background'), alpha));
	return r;
};

describe('destructive button contrast (E233DC79)', () => {
	it('light: text reaches at least 4.5:1', () => {
		expect(measure(':root', 0.1)).toBeGreaterThanOrEqual(4.5);
	});
	it('dark: not worse than before (5.36:1)', () => {
		expect(measure('.dark', 0.2)).toBeGreaterThanOrEqual(5.3);
	});
});
