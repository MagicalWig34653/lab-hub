/// <reference types="@sveltejs/kit" />
/// <reference no-default-lib="true"/>
/// <reference lib="esnext" />
/// <reference lib="webworker" />
import { version } from '$app/env';
import { assets, immutable } from '$app/manifest';
import { SHELL, cacheNameFor, isOldCache, isUsableAssetResponse, markOffline, precachePaths, strategyFor } from './lib/pwa/core';

const sw = self as unknown as ServiceWorkerGlobalScope;
const CACHE = cacheNameFor(version);
const PRECACHE = precachePaths(immutable.map((entry) => entry.path), assets.map((entry) => entry.path));
const PRECACHED = new Set(PRECACHE);

// No skipWaiting on install: a new version waits until the person asks for it (update notice).
sw.addEventListener('install', (event) => {
	event.waitUntil(
		(async () => {
			const cache = await caches.open(CACHE);
			await Promise.all(
				PRECACHE.map(async (path) => {
					const response = await fetch(path, { cache: 'reload' });
					// a failed install keeps the previous worker and its cache in charge
					if (!isUsableAssetResponse(path, response.ok, response.headers.get('content-type'))) throw new Error(`precache: unusable response for ${path}`);
					await cache.put(path, response);
				})
			);
		})()
	);
});

sw.addEventListener('activate', (event) => {
	event.waitUntil(
		(async () => {
			for (const name of await caches.keys()) if (isOldCache(name, version)) await caches.delete(name);
			await sw.clients.claim();
		})()
	);
});

sw.addEventListener('message', (event) => {
	if (event.data?.type === 'SKIP_WAITING') void sw.skipWaiting();
});

sw.addEventListener('fetch', (event) => {
	const strategy = strategyFor(event.request, sw.location.origin, PRECACHED);
	if (strategy === null) return;
	event.respondWith(
		(async () => {
			const cache = await caches.open(CACHE);
			if (strategy === 'cache') return (await cache.match(new URL(event.request.url).pathname)) ?? fetch(event.request);
			try {
				return await fetch(event.request);
			} catch (error) {
				const shell = await cache.match(SHELL);
				// headers stay (CSP); the added tag changes no script, so the hash still matches
				if (shell) return new Response(markOffline(await shell.text()), { headers: shell.headers });
				throw error;
			}
		})()
	);
});
