import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { ACCENT_PRESETS, DEFAULT_ACCENT, SURFACES, accentTokens, contrastRatio } from './accent';

// Card 703A0C3B: without an own colour the hub shows the LAB orange of the laboratory glass catalogue.
describe('laboratory glass default accent', () => {
	it('is the LAB orange and the first preset, so the appearance page shows it as chosen', () => {
		expect(DEFAULT_ACCENT).toBe('#f4822f');
		expect(ACCENT_PRESETS[0]).toEqual({ id: 'lab', hex: DEFAULT_ACCENT });
	});

	// Card 805C373A: buttons are a darker orange with white words; lines, marks and tints keep the catalogue orange.
	it('fills buttons with #cf4400 and white text, light and dark, and keeps the accent', () => {
		expect(accentTokens(DEFAULT_ACCENT, false)).toMatchObject({ primary: '#cf4400', foreground: '#ffffff', accent: '#f4822f', ink: '#a03f00' });
		expect(accentTokens(DEFAULT_ACCENT, true)).toMatchObject({ primary: '#cf4400', foreground: '#ffffff', accent: '#ff9a4f', ink: '#ffb07a' });
		for (const dark of [false, true]) {
			const tokens = accentTokens(DEFAULT_ACCENT, dark)!;
			expect(contrastRatio(tokens.foreground, tokens.primary)).toBeGreaterThanOrEqual(4.5);
			expect(contrastRatio(tokens.foreground, tokens.hover)).toBeGreaterThanOrEqual(4.5);
			expect(contrastRatio(tokens.primary, dark ? SURFACES.dark.background : SURFACES.light.background)).toBeGreaterThanOrEqual(3);
			for (const surface of tokens.checkedSurfaces) expect(contrastRatio(tokens.ink, surface)).toBeGreaterThanOrEqual(4.5);
		}
	});

	it('starts with the same button colours before the account colour is loaded', () => {
		const css = readFileSync('src/routes/layout.css', 'utf8');
		const tokens = accentTokens(DEFAULT_ACCENT, false)!;
		expect(css).toContain(`--primary: ${tokens.primary};`);
		expect(css).toContain(`--primary-foreground: ${tokens.foreground};`);
		expect(css).toContain(`--primary-hover: ${tokens.hover};`);
	});
});
