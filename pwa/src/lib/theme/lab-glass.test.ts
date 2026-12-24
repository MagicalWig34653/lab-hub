import { describe, expect, it } from 'vitest';
import { ACCENT_PRESETS, DEFAULT_ACCENT, accentTokens, contrastRatio } from './accent';

// Card 703A0C3B: without an own colour the hub shows the LAB orange of the laboratory glass catalogue, unchanged.
describe('laboratory glass default accent', () => {
	it('is the LAB orange and the first preset, so the appearance page shows it as chosen', () => {
		expect(DEFAULT_ACCENT).toBe('#f4822f');
		expect(ACCENT_PRESETS[0]).toEqual({ id: 'lab', hex: DEFAULT_ACCENT });
	});

	it('keeps the catalogue fill with dark text, light and dark', () => {
		expect(accentTokens(DEFAULT_ACCENT, false)).toMatchObject({ primary: '#f4822f', foreground: '#241003', ink: '#a03f00' });
		expect(accentTokens(DEFAULT_ACCENT, true)).toMatchObject({ primary: '#ff9a4f', foreground: '#241003', ink: '#ffb07a' });
		for (const dark of [false, true]) {
			const tokens = accentTokens(DEFAULT_ACCENT, dark)!;
			expect(contrastRatio(tokens.foreground, tokens.primary)).toBeGreaterThanOrEqual(4.5);
			expect(contrastRatio(tokens.foreground, tokens.hover)).toBeGreaterThanOrEqual(4.5);
			for (const surface of tokens.checkedSurfaces) expect(contrastRatio(tokens.ink, surface)).toBeGreaterThanOrEqual(4.5);
		}
	});
});
