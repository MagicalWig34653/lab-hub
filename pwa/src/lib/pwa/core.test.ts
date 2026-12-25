import { describe, expect, it } from 'vitest';
import { OFFLINE_MARKER, cacheNameFor, isOldCache, isUsableAssetResponse, markOffline, precachePaths, shouldAnnounceUpdate, strategyFor } from './core';

const origin = 'https://hub.example.org';
const precached = new Set(precachePaths(['_app/immutable/entry/app.1.js'], ['theme-init.js', '/manifest.webmanifest']));
const at = (path: string, mode = 'cors', method = 'GET', base = origin) => strategyFor({ url: base + path, mode, method }, origin, precached);

describe('AK-F3 service worker strategy', () => {
	it('precaches build files, static files and the shell, as absolute paths', () => {
		expect([...precached].sort()).toEqual(['/_app/immutable/entry/app.1.js', '/index.html', '/manifest.webmanifest', '/theme-init.js']);
	});

	it('answers navigations with the network and the cached shell as fallback', () => {
		expect(at('/dashboard', 'navigate')).toBe('shell');
		expect(at('/dms/abc?x=1', 'navigate')).toBe('shell');
	});

	it('answers precached files from the cache', () => {
		expect(at('/_app/immutable/entry/app.1.js')).toBe('cache');
		expect(at('/theme-init.js')).toBe('cache');
	});

	it('never touches server routes, other origins, writes or unknown files', () => {
		for (const path of ['/api', '/api/v1/auth/session', '/mcp', '/oauth/token', '/.well-known/oauth-authorization-server', '/health', '/ready']) {
			expect(at(path), path).toBeNull();
			expect(at(path, 'navigate'), path).toBeNull();
		}
		expect(at('/dashboard', 'navigate', 'POST')).toBeNull();
		expect(at('/theme-init.js', 'cors', 'GET', 'https://other.example.org')).toBeNull();
		expect(at('/version.json')).toBeNull();
		expect(at('/oauth-consent', 'navigate')).toBe('shell');
	});

	it('refuses HTML or errors as an asset (mixed versions during a rolling update)', () => {
		expect(isUsableAssetResponse('/_app/immutable/entry/app.1.js', true, 'text/html; charset=utf-8')).toBe(false);
		expect(isUsableAssetResponse('/theme-init.js', false, 'text/javascript')).toBe(false);
		expect(isUsableAssetResponse('/theme-init.js', true, 'text/javascript')).toBe(true);
		expect(isUsableAssetResponse('/index.html', true, 'text/html')).toBe(true);
	});

	it('marks the cached shell, leaving the inline start script (CSP hash) untouched', () => {
		const html = '<html><head><title>t</title></head><body><script>start();</script></body></html>';
		const marked = new DOMParser().parseFromString(markOffline(html), 'text/html');
		expect(marked.querySelector(OFFLINE_MARKER)).not.toBeNull();
		expect(markOffline(html)).toContain('<script>start();</script>');
		expect(new DOMParser().parseFromString(html, 'text/html').querySelector(OFFLINE_MARKER)).toBeNull();
	});

	it('removes only its own older caches', () => {
		expect(isOldCache(cacheNameFor('1'), '2')).toBe(true);
		expect(isOldCache(cacheNameFor('2'), '2')).toBe(false);
		expect(isOldCache('something-else', '2')).toBe(false);
	});
});

describe('AK-F3 update notice rule', () => {
	const running = { revision: 'abc123', buildDate: '2026-01-01T00:00:00.000Z' };
	const later = '2026-02-01T00:00:00.000Z';

	it('stays quiet when the page already runs the deployed revision', () => {
		expect(shouldAnnounceUpdate(running, running)).toBe(false);
		expect(shouldAnnounceUpdate(running, { revision: 'ABC123', buildDate: later })).toBe(false);
	});

	it('announces when the server has another revision than the running page', () => {
		expect(shouldAnnounceUpdate(running, { ...running, revision: 'def456' })).toBe(true);
	});

	it('tells builds without a revision apart by their build date', () => {
		const unnamed = { ...running, revision: 'unknown' };
		expect(shouldAnnounceUpdate(unnamed, unnamed)).toBe(false);
		expect(shouldAnnounceUpdate(unnamed, { ...unnamed, buildDate: later })).toBe(true);
	});

	it('announces when the server version cannot be read, since that cannot rule out an update', () => {
		expect(shouldAnnounceUpdate(running, undefined)).toBe(true);
		expect(shouldAnnounceUpdate(running, {})).toBe(true);
	});
});
