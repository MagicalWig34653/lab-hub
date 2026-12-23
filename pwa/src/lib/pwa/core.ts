// Pure helpers of the service worker (WP-F3, docs/FRONTEND.md section 7): no DOM, no `$app` imports, so they are unit-testable.
// Only build output and static files are ever stored. Server routes are never touched and nothing is cached at runtime,
// so no response with user data or documents can end up in Cache Storage.

export const SHELL = '/index.html';
/** Present in the shell when the worker served it because the server was unreachable. */
export const OFFLINE_MARKER = 'meta[name="lh-offline"]';
export const markOffline = (shell: string) => shell.replace('<head>', '<head><meta name="lh-offline" content="">');
const PREFIX = 'lh-';
const SERVER_PATH = /^\/(api|mcp|oauth|\.well-known|health|ready)(\/|$)/;

export const cacheNameFor = (version: string) => PREFIX + version;

export const isOldCache = (name: string, version: string) => name.startsWith(PREFIX) && name !== cacheNameFor(version);

/** Manifest paths come without a leading slash (the app is served from the origin root). */
export function precachePaths(immutable: string[], assets: string[]): string[] {
	return [...new Set([...immutable, ...assets, SHELL].map((path) => '/' + path.replace(/^\/+/, '')))];
}

/** `shell`: network first, cached shell when unreachable. `cache`: precached file. `null`: the worker stays out. */
export function strategyFor(
	request: { url: string; method: string; mode: string },
	origin: string,
	precached: ReadonlySet<string>
): 'shell' | 'cache' | null {
	const url = new URL(request.url);
	if (request.method !== 'GET' || url.origin !== origin || SERVER_PATH.test(url.pathname)) return null;
	if (request.mode === 'navigate') return 'shell';
	return precached.has(url.pathname) ? 'cache' : null;
}

/** During a rolling update another instance may answer a missing file with the HTML shell or an error. */
export function isUsableAssetResponse(path: string, ok: boolean, contentType: string | null): boolean {
	return ok && (path === SHELL || !contentType?.toLowerCase().includes('text/html'));
}

/** What identifies a build, as written to `/version.json` and compiled into the page. */
export interface BuildStamp {
	revision: string;
	buildDate: string;
}

/**
 * A waiting worker alone does not mean the page is old: navigations come from the network, so a page opened
 * after a deployment is already the new one. Announce only if the server has another build than the page runs.
 * Without a revision (image built without BUILD_REVISION) the build date tells the builds apart.
 */
export function shouldAnnounceUpdate(running: BuildStamp, deployed: Partial<BuildStamp> | undefined): boolean {
	if (!deployed?.revision) return true; // cannot rule out an update
	if (running.revision !== 'unknown' && deployed.revision !== 'unknown') return running.revision.toLowerCase() !== deployed.revision.toLowerCase();
	return running.buildDate !== deployed.buildDate;
}
