import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { boxOf, counts, moveCorner } from './markup';

describe('picture marking (card E0C68776)', () => {
	it('a frame drawn in any direction stays inside the picture', () => {
		expect(boxOf({ x: 90, y: 80 }, { x: -20, y: 10 }, 100, 100)).toEqual({ x: 0, y: 10, width: 90, height: 70 });
	});

	it('a corner moves only its two sides and never turns the area over', () => {
		const crop = { x: 10, y: 10, width: 50, height: 50 };
		expect(moveCorner(crop, 'se', { x: 90, y: 80 }, 100, 100)).toEqual({ x: 10, y: 10, width: 80, height: 70 });
		const pushed = moveCorner(crop, 'nw', { x: 99, y: 99 }, 100, 100);
		expect(pushed.width).toBeGreaterThan(0);
		expect(pushed.x + pushed.width).toBe(60);
		expect(pushed.y + pushed.height).toBe(60);
	});

	it('a mere click is no mark', () => {
		const at = { x: 5, y: 5 };
		expect(counts({ kind: 'frame', from: at, to: at })).toBe(false);
		expect(counts({ kind: 'line', points: [at] })).toBe(false);
	});

	// other applications take both parts over as they are
	it('marking and taking the picture use nothing of the app around them', () => {
		for (const folder of ['image-markup', 'screenshot']) {
			const dir = join(process.cwd(), 'src/lib', folder);
			for (const file of readdirSync(dir).filter((name) => !name.endsWith('.test.ts'))) {
				const imports = [...readFileSync(join(dir, file), 'utf8').matchAll(/from ['"]([^'"]+)['"]/g)].map((m) => m[1]);
				expect(imports.filter((name) => !name.startsWith('./')), `${folder}/${file}`).toEqual([]);
			}
		}
	});
});
