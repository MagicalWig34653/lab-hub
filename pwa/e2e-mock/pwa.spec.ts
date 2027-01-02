import { readFileSync, writeFileSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-F3 (docs/FRONTEND.md section 7): the PWA run with an active service worker. The other mock specs block it.
test.use({ serviceWorkers: 'allow' });

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root Person');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

/** Resolves once the worker controls the page, i.e. the first visit has filled the cache. */
async function controlled(page: Page) {
	await page.waitForFunction(() => !!navigator.serviceWorker.controller);
}

/** Path and text of everything in Cache Storage. */
function cacheContents(page: Page) {
	return page.evaluate(async () => {
		const entries: { path: string; body: string }[] = [];
		for (const name of await caches.keys()) {
			const cache = await caches.open(name);
			for (const request of await cache.keys()) entries.push({ path: new URL(request.url).pathname, body: await (await cache.match(request))!.text() });
		}
		return entries;
	});
}

test('AK-F3 the app is installable: manifest, name and icons', async ({ page, context }) => {
	await page.goto('/login');
	await controlled(page);
	await expect(page.locator('link[rel="manifest"]')).toHaveAttribute('href', '/manifest.webmanifest');
	await expect(page.locator('link[rel="apple-touch-icon"]')).toHaveCount(1);
	const manifest = await (await page.request.get('/manifest.webmanifest')).json();
	expect(manifest).toMatchObject({ name: 'LAB hub', short_name: 'LAB hub', display: 'standalone', start_url: '/', scope: '/' });
	for (const icon of manifest.icons) {
		const response = await page.request.get(icon.src);
		expect(response.headers()['content-type'], icon.src).toBe('image/png');
	}
	const cdp = await context.newCDPSession(page);
	const { installabilityErrors } = await cdp.send('Page.getInstallabilityErrors');
	// Playwright contexts are private windows; that is the only reason Chromium may give.
	expect(installabilityErrors.filter((e) => e.errorId !== 'in-incognito')).toEqual([]);
});

test('AK-F3 the first visit caches the shell; offline the app says so and shows no data', async ({ page, context }) => {
	await bootstrap(page, context);
	await controlled(page);
	const paths = (await cacheContents(page)).map((e) => e.path);
	expect(paths).toContain('/index.html');
	expect(paths.some((p) => p.startsWith('/_app/immutable/'))).toBe(true);

	await context.setOffline(true);
	for (const path of ['/dashboard', '/dms', '/login']) {
		await page.goto(path);
		await expect(page.getByRole('heading', { name: 'Keine Verbindung' })).toBeVisible();
		await expect(page.getByRole('button', { name: 'Erneut versuchen' })).toBeVisible();
		await expect(page.locator('body')).not.toContainText('Root Person');
	}

	await expect(page).toHaveURL(/\/login$/);

	// Back online the page comes back by itself.
	await page.goto('/dashboard');
	await context.setOffline(false);
	await expect(page.getByTestId('nav-dms').or(page.getByRole('link', { name: 'Start' })).first()).toBeVisible({ timeout: 10_000 });
	await expect(page.getByRole('heading', { name: 'Keine Verbindung' })).toHaveCount(0);
});

test('AK-F3 after signing out the cache holds no private data', async ({ page, context }) => {
	await bootstrap(page, context);
	await controlled(page);
	await page.goto('/settings');
	await page.getByRole('button', { name: 'Abmelden', exact: true }).first().click();
	await expect(page).toHaveURL(/\/login/);
	const entries = await cacheContents(page);
	expect(entries.length).toBeGreaterThan(5);
	for (const { path, body } of entries) {
		expect(path).not.toMatch(/^\/(api|mcp|oauth|\.well-known|health|ready)(\/|$)/);
		expect(body, path).not.toContain('Root Person');
	}
});

/** Deploys a changed worker and, with `revision`, a build the running page does not have. */
async function deploy(run: (ship: (worker: string, revision?: string) => void) => Promise<void>) {
	const workerFile = new URL('../build/service-worker.js', import.meta.url);
	const versionFile = new URL('../build/version.json', import.meta.url);
	const [worker, version] = [readFileSync(workerFile, 'utf8'), readFileSync(versionFile, 'utf8')];
	try {
		await run((comment, revision) => {
			writeFileSync(workerFile, `${worker}\n// ${comment}\n`);
			if (revision) writeFileSync(versionFile, JSON.stringify({ ...JSON.parse(version), revision, buildDate: revision }));
		});
	} finally {
		writeFileSync(workerFile, worker);
		writeFileSync(versionFile, version);
	}
}

// same trigger as a user returning to the tab
const returnToTab = (page: Page) => page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));

test('AK-F3 opening the app after an update shows the new page and no notice', async ({ page }) => {
	await page.goto('/login');
	await controlled(page);
	await deploy(async (ship) => {
		// the page loaded next already has the revision the server reports
		ship('next version');
		await page.goto('/login');
		await returnToTab(page);
		await page.waitForFunction(async () => !!(await navigator.serviceWorker.getRegistration())?.waiting);
		await returnToTab(page);
		await page.waitForTimeout(1000); // nothing to wait for: the notice must stay away
		await expect(page.getByTestId('update-notice')).toHaveCount(0);
	});
});

test('AK-F3 an open old page announces the new version; it reloads only on request', async ({ page }) => {
	await page.goto('/login');
	await controlled(page);
	const notice = page.getByTestId('update-notice');
	await expect(notice).toHaveCount(0);
	await page.evaluate(() => ((window as { marker?: boolean }).marker = true));

	await deploy(async (ship) => {
		ship('next version', 'next');
		await returnToTab(page);
		await expect(notice).toContainText('Neue Version');
		expect(await page.evaluate(() => (window as { marker?: boolean }).marker)).toBe(true);

		// "later" hides it until the next version arrives
		await notice.getByRole('button', { name: 'Später' }).click();
		await expect(notice).toHaveCount(0);
		await returnToTab(page);
		await page.waitForTimeout(500);
		await expect(notice).toHaveCount(0);
		ship('version after next', 'after-next');
		await returnToTab(page);
		await expect(notice).toBeVisible();

		await notice.getByRole('button', { name: 'Neu laden' }).click();
		await page.waitForFunction(() => !(window as { marker?: boolean }).marker);
	});
	await controlled(page);
	// nobody has an account yet, so the sign-in page has led to the setup page
	await expect(page.getByRole('heading', { name: 'Ersteinrichtung' })).toBeVisible();
	await expect(notice).toHaveCount(0);
});
