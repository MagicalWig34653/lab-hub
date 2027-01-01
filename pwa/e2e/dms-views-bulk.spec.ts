import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { randomUUID } from 'node:crypto';
import { addVirtualAuthenticator } from './virtual-authenticator';

// WP-PA5 (AK-PA5-3) against the REAL backend (no OCR worker needed, DMS_OCR_ENABLED=false): saved views (save, open, delete) and
// bulk edit with multi-select (type, correspondent, tags, trash). Master data and documents are created through the API with
// synthetic data. Pictures (light/dark, 1280 and 390 px) go to E2E_SCREENSHOT_DIR when set. Run: E2E_PA5=1 E2E_SETUP_TOKEN=… npx playwright test e2e/dms-views-bulk.spec.ts
const setupToken = process.env.E2E_SETUP_TOKEN;
test.skip(!setupToken || !process.env.E2E_PA5, 'E2E_SETUP_TOKEN/E2E_PA5 not set: needs a fresh backend with SETUP_TOKEN');

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (!dir) return;
	const width = page.viewportSize()?.width ?? 0;
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		// colours fade (transition-colors): wait until the theme has settled; scroll to the top so sticky headers sit at the top of the full-page picture
		await page.waitForTimeout(600);
		await page.evaluate(() => window.scrollTo(0, 0));
		// with a dialog open only the viewport is shown: the dimming overlay is fixed and would cover just the first screen of a full-page picture
		const modal = (await page.locator('dialog[open]').count()) > 0;
		await page.screenshot({ path: `${dir}/pa5-${name}-${scheme}-${width}.png`, fullPage: !modal });
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

async function api(context: BrowserContext) {
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const post = async (path: string, data: unknown) => {
		const r = await context.request.post(`/api/v1/tenants/${tenant}/${path}`, { headers, data });
		expect(r.status(), `${path}: ${await r.text()}`).toBe(201);
		return ((await r.json()) as { id: string }).id;
	};
	const create = async (title: string, docDate: string) => {
		const name = encodeURIComponent(`${title}.pdf`);
		const r = await context.request.post(`/api/v1/tenants/${tenant}/dms/uploads?filename=${name}&doc_date=${docDate}`, {
			headers: { ...headers, 'Idempotency-Key': randomUUID(), 'Content-Type': 'application/pdf' },
			data: Buffer.from(`%PDF-1.4\n% synthetic ${title} ${randomUUID()}\n%%EOF\n`)
		});
		expect(r.status(), await r.text()).toBe(201);
		return ((await r.json()) as { id: string }).id;
	};
	const upload = async (title: string, docDate: string) => {
		const id = await create(title, docDate);
		const patch = await context.request.patch(`/api/v1/tenants/${tenant}/dms/documents/${id}`, { headers, data: { title } });
		expect(patch.status()).toBe(200);
		return id;
	};
	return { tenant, post, upload, create };
}

test('AK-PA5-3 real: save, open and delete a view; bulk edit type, correspondent, tags; bulk trash', async ({ browser }) => {
	test.setTimeout(540_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 860 } });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Owner Test');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	// synthetic master data and documents
	const a = await api(context);
	await a.post('dms/types', { name: 'Rechnung' });
	await a.post('dms/types', { name: 'Vertrag' });
	await a.post('dms/tags', { name: 'Steuer 2026' });
	await a.post('dms/tags', { name: 'Ungeprüft' });
	await a.post('contacts', { kind: 'organization', display_name: 'Stadtwerke Beispielstadt' });
	await a.post('contacts', { kind: 'organization', display_name: 'Muster Versicherung AG' });
	for (const [title, date] of [
		['Stromrechnung Januar 2026', '2026-01-31'],
		['Stromrechnung Februar 2026', '2026-02-28'],
		['Stromrechnung März 2026', '2026-03-31'],
		['Mietvertrag Werkstatt', '2026-01-02'],
		['Kfz-Versicherung 2026', '2026-01-15']
	]) {
		await a.upload(title, date);
	}

	// 1. empty state, then a search saved as a view
	await page.getByTestId('nav-dms').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(5);
	await expect(page.getByTestId('dms-views-empty')).toBeVisible();
	await page.getByTestId('dms-search').fill('Stromrechnung');
	await page.getByTestId('dms-search-submit').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Stromrechnungen');
	await shots(page, 'ansicht-speichern');
	await page.getByTestId('dms-view-submit').click();
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Stromrechnungen“ gespeichert.');
	// a second view: everything sorted by document date
	await page.getByTestId('dms-filter-reset').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(5);
	await page.goto('/dms?sort=date&order=asc');
	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Nach Belegdatum');
	await page.getByTestId('dms-view-submit').click();
	await expect(page.getByTestId('dms-view')).toHaveText(['Nach Belegdatum', 'Stromrechnungen']);

	// 2. open the view after a reload (comes from the server, not from the page)
	await page.goto('/dms');
	await page.getByTestId('dms-view').filter({ hasText: 'Stromrechnungen' }).click();
	await expect(page).toHaveURL(/q=Stromrechnung/);
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await expect(page.getByTestId('dms-view').filter({ hasText: 'Stromrechnungen' })).toHaveAttribute('aria-current', 'page');
	await expectNoSeriousA11y(page);
	await shots(page, 'ansicht-offen');

	// 3. multi-select: all three, type + correspondent + tag
	await page.getByTestId('dms-select-all').check();
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('3 ausgewählt');
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
	await page.getByTestId('dms-bulk-corr').selectOption({ label: 'Stadtwerke Beispielstadt' });
	await page.getByTestId('dms-bulk-add-tag').selectOption({ label: 'Steuer 2026' });
	await expectNoSeriousA11y(page);
	await shots(page, 'mehrfachauswahl');
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('3 Dokumente geändert.', { timeout: 20_000 });
	for (const row of await page.getByTestId('dms-row').all()) {
		await expect(row.getByTestId('dms-row-sender')).toHaveText('Stadtwerke Beispielstadt');
		await expect(row).toContainText('Rechnung');
	}
	// the tag is set on the server: the tag facet counts all three
	await expect(page.getByTestId('dms-facet-tag').filter({ hasText: 'Steuer 2026' })).toHaveText('Steuer 2026 (3)');
	await shots(page, 'mehrfachauswahl-ergebnis');

	// 4. conflict: another tab changes one document, the bulk edit skips it and keeps it selected
	await page.getByTestId('dms-row-select').nth(0).check();
	await page.getByTestId('dms-row-select').nth(1).check();
	const firstLink = page.getByTestId('dms-row').nth(0).locator('a[data-row-link]');
	const firstId = (await firstLink.getAttribute('href'))!.split('/').pop()!;
	// the order of equally ranked search hits is not fixed, so take the title of whichever row is first
	const firstTitle = (await firstLink.innerText()).trim();
	const changed = await context.request.patch(`/api/v1/tenants/${a.tenant}/dms/documents/${firstId}`, {
		headers: { 'X-CSRF-Token': ((await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string }).csrf_token },
		data: { title: 'Stromrechnung Januar 2026 (korrigiert)' }
	});
	expect(changed.status()).toBe(200);
	await page.getByTestId('dms-bulk-remove-tag').selectOption({ label: 'Steuer 2026' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toContainText(`1 von 2 geändert. Übersprungen: „${firstTitle}“ (inzwischen geändert)`, { timeout: 20_000 });
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('1 ausgewählt');
	await shots(page, 'mehrfachauswahl-konflikt');
	await page.getByTestId('dms-bulk-clear').click();

	// 5. bulk trash of the two remaining non-electricity documents
	await page.goto('/dms');
	await page.getByTestId('dms-row').filter({ hasText: 'Mietvertrag Werkstatt' }).getByTestId('dms-row-select').check();
	await page.getByTestId('dms-row').filter({ hasText: 'Kfz-Versicherung 2026' }).getByTestId('dms-row-select').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Testablage aufgeräumt');
	await shots(page, 'papierkorb-dialog');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente liegen jetzt im Papierkorb.', { timeout: 20_000 });
	await expect(page.getByTestId('dms-row')).toHaveCount(3);

	// 6. phone (390 px): the same view and the bulk bar, no horizontal scroll
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms');
	// After the bulk trash the unfiltered list has three rows too, so the row count cannot tell it from the view's result. A row ticked on
	// the old list can end up being the very row ticked again once the result has replaced it in another order. Hold the search back to
	// prove the old list stays marked as loading, then tick only after it has been replaced.
	const list = page.locator('section[aria-labelledby="dms-list-title"]');
	const viewSearch = /\/dms\/search\?.*q=Stromrechnung/;
	let release!: () => void;
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(viewSearch, async (route) => {
		await held;
		await route.continue();
	});
	const requested = page.waitForRequest(viewSearch);
	await page.getByTestId('dms-view').filter({ hasText: 'Stromrechnungen' }).click();
	await requested;
	await expect(list).toHaveAttribute('aria-busy', 'true');
	release();
	await expect(list).toHaveAttribute('aria-busy', 'false');
	await page.unroute(viewSearch);
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
	await shots(page, 'ansicht-offen');
	await page.getByTestId('dms-row-select').nth(0).check();
	await page.getByTestId('dms-row-select').nth(2).check();
	await page.getByTestId('dms-bulk-fields-toggle').click(); // below sm the fields are collapsed
	await page.getByTestId('dms-bulk-add-tag').selectOption({ label: 'Ungeprüft' });
	expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
	await shots(page, 'mehrfachauswahl');
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente geändert.', { timeout: 20_000 });
	await shots(page, 'mehrfachauswahl-ergebnis');

	// 7. delete a view (confirmation), it is gone after a reload
	await page.getByTestId('dms-view-delete').click();
	await expect(page.getByTestId('dms-view-delete-dialog')).toContainText('Ansicht „Stromrechnungen“ löschen?');
	await shots(page, 'ansicht-loeschen');
	await page.getByTestId('dms-view-delete-dialog-confirm').click();
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Stromrechnungen“ gelöscht.');
	await page.reload();
	await expect(page.getByTestId('dms-view')).toHaveText(['Nach Belegdatum']);

	// 8. card E48E431C: 2,000 documents as one selection: tag on, tag off, trash
	await page.setViewportSize({ width: 1280, height: 860 });
	const before = Number(((await (await context.request.get(`/api/v1/tenants/${a.tenant}/dms/search?count=true&limit=1`)).json()) as { total: number }).total);
	const LONG = Number(process.env.E2E_LONG_LIST ?? 2000);
	let started = 0;
	await Promise.all(
		Array.from({ length: 8 }, async () => {
			while (started < LONG) {
				const n = ++started;
				await a.create(`Beleg ${String(n).padStart(4, '0')}`, `2026-${String((n % 12) + 1).padStart(2, '0')}-10`);
			}
		})
	);
	const all = new Intl.NumberFormat('de').format(before + LONG);
	await page.goto('/dms');
	await expect(page.getByTestId('dms-count')).toHaveText(`25 von ${all} Dokumenten angezeigt`);
	for (const field of ['dms-bulk-add-tag', 'dms-bulk-remove-tag']) {
		await page.getByTestId('dms-select-all').check();
		await expect(page.getByTestId('dms-bulk-count')).toHaveText(`${all} ausgewählt`);
		await page.getByTestId(field).selectOption({ label: 'Ungeprüft' });
		await shots(page, field === 'dms-bulk-add-tag' ? 'alle-ausgewaehlt' : 'alle-tag-entfernen');
		await page.getByTestId('dms-bulk-apply').click();
		await expect(page.getByTestId('dms-bulk').getByTestId('dms-bulk-progress')).toContainText(`von ${all} bearbeitet`);
		await expect(page.getByTestId('dms-bulk-notice')).toHaveText(`${all} Dokumente geändert.`, { timeout: 120_000 });
	}
	await shots(page, 'alle-geaendert');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Probelauf');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText(`${all} Dokumente liegen jetzt im Papierkorb.`, { timeout: 120_000 });
	await expect(page.getByTestId('dms-empty')).toBeVisible();
	await shots(page, 'alle-im-papierkorb');
	await context.close();
});
