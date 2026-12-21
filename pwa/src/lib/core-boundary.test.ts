import { describe, expect, it } from 'vitest';
import { readFileSync, readdirSync } from 'node:fs';
import { join, relative } from 'node:path';

const routes = join(process.cwd(), 'src', 'routes');
const components = join(process.cwd(), 'src', 'lib', 'components');
// Module pages may use their module; the start page assembles module content and is handled separately (card F236E5D7).
const excluded = ['(app)/dms/', '(app)/invoice/', '(app)/dashboard/'];

function sources(dir: string): string[] {
	return readdirSync(dir, { recursive: true, encoding: 'utf8' })
		.filter((name) => /\.(svelte|ts)$/.test(name))
		.map((name) => join(dir, name));
}

describe('core boundary', () => {
	it('core pages except the start page import nothing from modules-impl', () => {
		const files = [...sources(routes).filter((f) => !excluded.some((e) => relative(routes, f).startsWith(e))), ...sources(components)];
		expect(files.length).toBeGreaterThan(20);
		const offenders = files.filter((f) => readFileSync(f, 'utf8').includes('modules-impl')).map((f) => relative(process.cwd(), f));
		expect(offenders).toEqual([]);
	});
});
