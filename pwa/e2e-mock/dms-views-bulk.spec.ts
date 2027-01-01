import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Locator, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-PA5 against the mock backend (CI): save a view, open it, delete it; select several documents and set type, correspondent
// and a tag for all of them; bulk trash. The same path runs against the real backend in e2e/dms-views-bulk.spec.ts. Synthetic data only.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: Parameters<typeof addVirtualAuthenticator>[0]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('AK-PA5-1/2 mock: saved view and bulk edit', async ({ page, context, request }) => {
	await bootstrap(page, context);
	for (const title of ['Stromrechnung Januar', 'Stromrechnung Februar', 'Mietvertrag Werkstatt']) {
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
	}
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await expect(page.getByTestId('dms-views-empty')).toBeVisible();

	// save the search "Strom" as a view, leave it, open it again
	await page.getByTestId('dms-search').fill('Stromrechnung');
	await page.getByTestId('dms-search-submit').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Strom');
	await page.getByTestId('dms-view-submit').click();
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Strom“ gespeichert.');
	await expect(page.getByTestId('dms-view')).toHaveAttribute('aria-current', 'page');
	await page.getByTestId('dms-filter-reset').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await page.getByTestId('dms-view').filter({ hasText: 'Strom' }).click();
	await expect(page).toHaveURL(/q=Stromrechnung/);
	await expect(page.getByTestId('dms-row')).toHaveCount(2);

	// select both, set type, correspondent and a tag
	await page.getByTestId('dms-select-all').check();
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('2 ausgewählt');
	await expect(page.getByTestId('dms-bulk-apply')).toBeDisabled();
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
	await page.getByTestId('dms-bulk-corr').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('dms-bulk-add-tag').selectOption({ label: 'Steuer' });
	await expectNoSeriousA11y(page);
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente geändert.');
	await expect(page.getByTestId('dms-bulk')).toHaveCount(0);
	for (const row of await page.getByTestId('dms-row').all()) {
		await expect(row.getByTestId('dms-row-sender')).toHaveText('Muster GmbH');
		await expect(row).toContainText('Rechnung');
	}

	// one document to the trash via the bulk bar
	await page.getByTestId('dms-row-select').first().check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Doppelt abgelegt');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('Ein Dokument liegt jetzt im Papierkorb.');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);

	// delete the view
	await page.getByTestId('dms-view-delete').click();
	await page.getByTestId('dms-view-delete-dialog-confirm').click();
	await expect(page.getByTestId('dms-view')).toHaveCount(0);
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Strom“ gelöscht.');
});

// --- Nachforderung Abnahme f-2d5cc633 (Befunde 1 bis 4, Nit 6) ---

async function changeBehindTheBack(page: Page, row: Locator) {
	const id = (await row.locator('a[data-row-link]').getAttribute('href'))!.split('/').pop()!;
	const api = page.context().request;
	const session = (await (await api.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const r = await api.patch(`/api/v1/tenants/${session.memberships[0].tenant_id}/dms/documents/${id}`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { title: 'Parallel geändert' }
	});
	expect(r.status()).toBe(200);
}

test('AK-PA5-2 finding 1: the trash dialog without a reason says so and marks the field instead of a silent click', async ({ page, context, request }) => {
	await bootstrap(page, context);
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 2, title: 'Mahnung' } })).status()).toBe(204);
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-trash-dialog')).toBeVisible();
	await expect(page.getByTestId('dms-bulk-trash-dialog-error')).toHaveText('Bitte einen Grund angeben.');
	await expect(page.getByTestId('dms-bulk-trash-reason')).toHaveAttribute('aria-invalid', 'true');
	await expect(page.getByTestId('dms-bulk-trash-reason')).toBeFocused();
	// typing clears the mark; with a reason the documents go to the trash
	await page.getByTestId('dms-bulk-trash-reason').fill('Doppelt');
	await expect(page.getByTestId('dms-bulk-trash-reason')).not.toHaveAttribute('aria-invalid', 'true');
	await expect(page.getByTestId('dms-bulk-trash-dialog-error')).toHaveCount(0);
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente liegen jetzt im Papierkorb.');
});

test('AK-PA5-2 finding 2: after a partial success the skipped document is named and selection and fields stay for a new attempt', async ({ page, context, request }) => {
	await bootstrap(page, context);
	for (const title of ['Rechnung Alpha', 'Rechnung Beta']) {
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
	}
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
	await changeBehindTheBack(page, page.getByTestId('dms-row').filter({ hasText: 'Rechnung Alpha' }));
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toContainText('1 von 2 geändert. Übersprungen: „Rechnung Alpha“ (inzwischen geändert).');
	await expect(page.getByTestId('dms-bulk-notice')).toContainText('Es bleibt ausgewählt, deine Eingaben bleiben stehen.');
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('1 ausgewählt');
	await expect(page.getByTestId('dms-bulk-type')).toHaveValue(/\S/);
	await expect(page.getByTestId('dms-bulk-type').locator('option:checked')).toHaveText('Rechnung');
	// the second attempt works without choosing everything again
	await expect(page.getByTestId('dms-bulk-apply')).toBeEnabled();
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('Ein Dokument geändert.');
	await expect(page.getByTestId('dms-bulk')).toHaveCount(0);
});

test('AK-PA5-2 finding 2/nit 6: partial trash says "in den Papierkorb gelegt", keeps the reason and uses singular', async ({ page, context, request }) => {
	await bootstrap(page, context);
	for (const title of ['Vertrag Alpha', 'Vertrag Beta']) {
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
	}
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Aufgeräumt');
	await changeBehindTheBack(page, page.getByTestId('dms-row').filter({ hasText: 'Vertrag Beta' }));
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toContainText('1 von 2 in den Papierkorb gelegt. Übersprungen: „Vertrag Beta“ (inzwischen geändert).');
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('1 ausgewählt');
	await page.getByTestId('dms-bulk-trash').click();
	await expect(page.getByTestId('dms-bulk-trash-reason')).toHaveValue('Aufgeräumt');
});

test('AK-PA5-2 finding 3: on the phone the bulk bar stays reachable in a long list', async ({ page, context, request }) => {
	await page.setViewportSize({ width: 390, height: 844 });
	await bootstrap(page, context);
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 15, title: 'Beleg' } })).status()).toBe(204);
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(15);
	await page.getByTestId('dms-row-select').nth(13).check();
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('1 ausgewählt');
	// far down the list: count and actions are in the viewport without scrolling back up
	await expect(page.getByTestId('dms-bulk-count')).toBeInViewport();
	await expect(page.getByTestId('dms-bulk-apply')).toBeInViewport();
	await expect(page.getByTestId('dms-bulk-trash')).toBeInViewport();
	// the fields are folded away on the phone until asked for
	await expect(page.getByTestId('dms-bulk-type')).toBeHidden();
	await page.getByTestId('dms-bulk-fields-toggle').click();
	await expect(page.getByTestId('dms-bulk-type')).toBeVisible();
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('Ein Dokument geändert.');
	expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
});

// --- Zustände für die Abnahme: läuft immer als Test; mit PA5_SHOTS=<Ordner> entstehen dazu Bilder (hell/dunkel) ---

async function shots(page: Page, state: string, width: number, opts: { keepScroll?: boolean } = {}) {
	const dir = process.env.PA5_SHOTS;
	if (!dir) return;
	const modal = (await page.locator('dialog[open]').count()) > 0;
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		await page.waitForTimeout(600);
		if (!opts.keepScroll) await page.evaluate(() => window.scrollTo(0, 0));
		await page.screenshot({ path: `${dir}/pa5-${state}-${scheme}-${width}.png`, fullPage: !modal && !opts.keepScroll });
	}
}

for (const width of [1280, 390]) {
	test.describe(`AK-PA5 Zustände bei ${width} px`, () => {
		test.use({ viewport: { width, height: width > 500 ? 800 : 844 } });

		test('save a view: form, confirmation, duplicate name', async ({ page, context, request }) => {
			await bootstrap(page, context);
			for (const title of ['Stromrechnung Januar', 'Stromrechnung Februar', 'Mietvertrag Werkstatt']) {
				expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
			}
			await page.goto('/dms?q=Stromrechnung');
			await expect(page.getByTestId('dms-row')).toHaveCount(2);
			await expect(page.getByTestId('dms-view-save')).toBeVisible();
			await shots(page, 'ansicht-knopf', width);
			await page.getByTestId('dms-view-save').click();
			await page.getByTestId('dms-view-name').fill('Stromrechnungen');
			await shots(page, 'ansicht-formular', width);
			await page.getByTestId('dms-view-submit').click();
			await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Stromrechnungen“ gespeichert.');
			await shots(page, 'ansicht-bestaetigung', width);
			// another filter under the same name
			await page.goto('/dms?q=Mietvertrag');
			await page.getByTestId('dms-view-save').click();
			await page.getByTestId('dms-view-name').fill('Stromrechnungen');
			await page.getByTestId('dms-view-submit').click();
			await expect(page.getByTestId('dms-views').getByTestId('error-banner')).toBeVisible();
			await expect(page.getByTestId('dms-view-form')).toBeVisible();
			await shots(page, 'ansicht-doppelt', width);
		});

		test('trash: missing reason, then the result', async ({ page, context, request }) => {
			await bootstrap(page, context);
			for (const title of ['Mahnung Alpha', 'Mahnung Beta']) {
				expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
			}
			await page.goto('/dms');
			await page.getByTestId('dms-select-all').check();
			await page.getByTestId('dms-bulk-trash').click();
			await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
			await expect(page.getByTestId('dms-bulk-trash-dialog-error')).toBeVisible();
			await shots(page, 'papierkorb-grund-fehlt', width);
			await page.getByTestId('dms-bulk-trash-reason').fill('Doppelt abgelegt');
			await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
			await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente liegen jetzt im Papierkorb.');
			await shots(page, 'papierkorb-ergebnis', width);
		});

		test('conflict: skipped document named, selection and fields kept', async ({ page, context, request }) => {
			await bootstrap(page, context);
			for (const title of ['Beleg Alpha', 'Beleg Beta']) {
				expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
			}
			await page.goto('/dms');
			await page.getByTestId('dms-select-all').check();
			if (width < 500) await page.getByTestId('dms-bulk-fields-toggle').click();
			await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
			await changeBehindTheBack(page, page.getByTestId('dms-row').filter({ hasText: 'Beleg Alpha' }));
			await page.getByTestId('dms-bulk-apply').click();
			await expect(page.getByTestId('dms-bulk-notice')).toContainText('Übersprungen: „Beleg Alpha“');
			await shots(page, 'konflikt', width, { keepScroll: width < 500 });
		});

		test('a role without change right sees the list without bulk and save controls', async ({ page, context, browser, request }) => {
			await bootstrap(page, context);
			for (const title of ['Vertrag Alpha', 'Vertrag Beta']) {
				expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
			}
			await page.goto('/settings/members');
			await page.locator('#invite-role').selectOption('customer_viewer');
			await page.getByTestId('invite-create').click();
			const link = (await page.getByTestId('invite-link').innerText()).trim();
			const path = link.startsWith('http') ? new URL(link).pathname : link;
			const viewerContext = await browser.newContext({ baseURL: page.url().split('/settings')[0], locale: 'de-DE', viewport: { width, height: width > 500 ? 800 : 844 } });
			const viewer = await viewerContext.newPage();
			await addVirtualAuthenticator(viewerContext, viewer);
			await viewer.goto(path);
			await viewer.getByLabel('Kennung').fill('lesen');
			await viewer.getByLabel('Anzeigename').fill('Leser');
			await viewer.getByRole('button', { name: 'Passkey anlegen' }).click();
			await expect(viewer).toHaveURL(/\/dashboard$/);
			await viewer.goto('/dms');
			await expect(viewer.getByTestId('dms-row')).toHaveCount(2);
			await expect(viewer.getByTestId('dms-select-all')).toHaveCount(0);
			await expect(viewer.getByTestId('dms-row-select')).toHaveCount(0);
			await expect(viewer.getByTestId('dms-bulk')).toHaveCount(0);
			await expect(viewer.getByTestId('dms-view-save')).toHaveCount(0);
			await shots(viewer, 'rolle-lesen', width);
			await viewerContext.close();
		});
	});
}

test.describe('AK-PA5 Zustand Handy: lange Liste', () => {
	test.use({ viewport: { width: 390, height: 844 } });
	test('the bulk bar stays at the bottom edge far down a long list', async ({ page, context, request }) => {
		await bootstrap(page, context);
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 20, title: 'Beleg' } })).status()).toBe(204);
		await page.goto('/dms');
		await expect(page.getByTestId('dms-row')).toHaveCount(20);
		await page.getByTestId('dms-row-select').nth(15).check();
		await page.getByTestId('dms-row-select').nth(16).check();
		await expect(page.getByTestId('dms-bulk-count')).toBeInViewport();
		await shots(page, 'lange-liste', 390, { keepScroll: true });
	});
});

test.describe('AK-PA5 Befund 9: Mehr laden bleibt mit Auswahl erreichbar (Handy)', () => {
	test.use({ viewport: { width: 390, height: 844 } });
	test('with a selection the "Mehr laden" button is not covered by the bulk bar', async ({ page, context, request }) => {
		await bootstrap(page, context);
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 30, title: 'Beleg' } })).status()).toBe(204);
		await page.goto('/dms');
		await expect(page.getByTestId('dms-row')).toHaveCount(25);
		await page.getByTestId('dms-row-select').nth(20).check();
		await page.getByTestId('dms-more').scrollIntoViewIfNeeded();
		await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
		await expect(page.getByTestId('dms-more')).toBeInViewport({ ratio: 1 });
		await shots(page, 'lange-liste-mehr-laden', 390, { keepScroll: true });
		// a real tap works: nothing covers the button
		await page.getByTestId('dms-more').click();
		await expect(page.getByTestId('dms-row')).toHaveCount(30);
		await expect(page.getByTestId('dms-bulk-count')).toHaveText('1 ausgewählt');
	});
});
