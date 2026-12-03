import { readFileSync } from 'node:fs';
import { beforeEach, describe, expect, it, vi } from 'vitest';

// static/theme-init.js runs in <head> before the app bundle (WP-ST4). It must pick the right scheme and paint the browser
// chrome (meta theme-color) before the first frame, otherwise dark devices flash white.
const source = readFileSync('static/theme-init.js', 'utf8'); // vitest runs in pwa/

function run(systemDark: boolean) {
	vi.stubGlobal('matchMedia', (query: string) => ({ matches: query === '(prefers-color-scheme: dark)' && systemDark }));
	new Function(source)();
}

const themeColor = () => document.querySelector('meta[name="theme-color"]')?.getAttribute('content');
const isDark = () => document.documentElement.classList.contains('dark');

describe('theme-init.js', () => {
	beforeEach(() => {
		vi.unstubAllGlobals();
		localStorage.clear();
		document.documentElement.className = '';
		document.head.innerHTML = '<meta name="theme-color" content="#ffffff" />';
	});

	it('AK-ST4-1/2 follows a dark system before the app starts, browser chrome included', () => {
		run(true);
		expect(isDark()).toBe(true);
		expect(themeColor()).toBe('#09090b');
	});

	it('AK-ST4-1/2 follows a light system', () => {
		run(false);
		expect(isDark()).toBe(false);
		expect(themeColor()).toBe('#ffffff');
	});

	it('AK-ST4-1 a stored choice wins over the system, both ways', () => {
		localStorage.setItem('lh.theme', 'light');
		run(true);
		expect(isDark()).toBe(false);
		expect(themeColor()).toBe('#ffffff');

		localStorage.setItem('lh.theme', 'dark');
		run(false);
		expect(isDark()).toBe(true);
		expect(themeColor()).toBe('#09090b');
	});

	it('follows the system when storage is blocked', () => {
		vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
			throw new Error('blocked');
		});
		run(true);
		expect(isDark()).toBe(true);
		vi.restoreAllMocks();
	});
});
