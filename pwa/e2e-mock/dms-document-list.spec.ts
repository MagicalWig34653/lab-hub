import { expect, test } from '../e2e/systemprotokolle';
import type { APIRequestContext, BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card E48E431C against the mock backend: a long document list (2,000 invented documents) can be selected, edited and trashed as a whole.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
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

const seed = async (request: APIRequestContext, data: Record<string, unknown>) =>
	expect((await request.post('/api/__mock/dms/seed', { data: { created_days_ago: 9, status: 'archived', ...data } })).status()).toBe(204);

const invoice = { kind: 'invoice', amount: '12345.67', extracted_date: '2026-11-02', due_date: '2026-12-31', reference: 'RE-2026-000123456789-ABCDEFGHIJ' };

test('E48-1/2: select all 2,000 matches, remove a tag, trash them', async ({ page, context, request }) => {
	test.setTimeout(120_000);
	await bootstrap(page, context);
	await seed(request, { count: 2000, tag_name: 'Steuer', source: 'import' });
	const blocks: number[] = [];
	page.on('request', (r) => {
		if (/\/documents\/bulk(-trash)?$/.test(r.url())) blocks.push(r.postDataJSON().documents.length);
	});
	await page.goto('/dms');
	await expect(page.getByTestId('dms-count')).toHaveText('25 von 2.000 Dokumenten angezeigt');
	await expect(page.getByTestId('dms-select-all')).toHaveAccessibleName('Alle 2.000 auswählen');
	await page.getByTestId('dms-select-all').check();
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('2.000 ausgewählt');
	await page.getByTestId('dms-bulk-remove-tag').selectOption({ label: 'Steuer' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk').getByTestId('dms-bulk-progress')).toContainText('von 2.000 bearbeitet');
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2.000 Dokumente geändert.', { timeout: 60_000 });
	expect(blocks).toEqual(Array(20).fill(100));

	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Probelauf');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-trash-dialog').getByTestId('dms-bulk-progress')).toBeVisible();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2.000 Dokumente liegen jetzt im Papierkorb.', { timeout: 60_000 });
	await expect(page.getByTestId('dms-empty')).toBeVisible();
});

test('E48-2: selecting and trashing a long loaded list starts no animation per row', async ({ page, context, request }) => {
	test.setTimeout(120_000);
	await bootstrap(page, context);
	await seed(request, { count: 500 });
	await page.route('**/dms/search?*', (r) => r.continue({ url: r.request().url().replace('limit=25', 'limit=100') }));
	await page.goto('/dms');
	for (let n = 100; n < 500; n += 100) {
		await expect(page.getByTestId('dms-row')).toHaveCount(n);
		await page.getByTestId('dms-more').click();
	}
	await expect(page.getByTestId('dms-row')).toHaveCount(500);
	const animations = await page.evaluate(async () => {
		(document.querySelector('[data-testid=dms-select-all]') as HTMLInputElement).click();
		await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
		return document.getAnimations().length;
	});
	expect(animations).toBeLessThan(50);
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('500 ausgewählt');

	// the rows that leave the list after the trash must not fly out one by one either
	await page.evaluate(() => {
		const w = window as unknown as { peak: number };
		w.peak = 0;
		const sample = () => ((w.peak = Math.max(w.peak, document.getAnimations().length)), requestAnimationFrame(sample));
		sample();
	});
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Probelauf');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-empty')).toBeVisible();
	expect(await page.evaluate(() => (window as unknown as { peak: number }).peak)).toBeLessThan(50);
});

test('E48-1: a run that breaks off says how far it came, why, and keeps the rest selected', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 250, tag_name: 'Steuer' });
	let calls = 0;
	await page.route('**/documents/bulk', async (r) => {
		if (++calls !== 2) return r.continue();
		await r.fulfill({ status: 422, contentType: 'application/problem+json', json: { type: 'about:blank', title: 'x', status: 422, code: 'validation_failed', request_id: 'r', errors: [{ field: 'documents', code: 'too_many', max: 200 }] } });
	});
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-remove-tag').selectOption({ label: 'Steuer' });
	await page.getByTestId('dms-bulk-apply').click();
	const notice = page.getByTestId('dms-bulk-notice');
	await expect(notice).toContainText('100 von 250 geändert.');
	await expect(notice).toContainText('höchstens 200 sind möglich');
	await expect(notice).toContainText('Die übrigen 150 bleiben ausgewählt, deine Eingaben bleiben stehen.');
	await expect(notice.getByTestId('dms-bulk-notice-title')).toHaveText('Nicht alles erledigt');
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('150 ausgewählt');
	await page.getByTestId('dms-bulk-apply').click();
	await expect(notice).toHaveText('150 Dokumente geändert.');
});

test('E48-1: a run can be stopped; what is done stays done and the rest stays selected', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 250, tag_name: 'Steuer' });
	let calls = 0;
	let go = () => {};
	const hold = new Promise<void>((r) => (go = r));
	await page.route('**/documents/bulk', async (r) => {
		if (++calls === 2) await hold;
		await r.continue();
	});
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-remove-tag').selectOption({ label: 'Steuer' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-progress')).toContainText('100 von 250');
	await page.getByTestId('dms-bulk-stop').click();
	await expect(page.getByTestId('dms-bulk-stop')).toBeDisabled();
	go();
	const notice = page.getByTestId('dms-bulk-notice');
	await expect(notice).toContainText('200 von 250 geändert. Du hast den Vorgang angehalten.');
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('50 ausgewählt');
	expect(calls).toBe(2);
});

test('E48-1: the empty list after trashing everything points to the trash', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 3 });
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Doppelt');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('3 Dokumente liegen jetzt im Papierkorb.');
	await expect(page.getByText('Hier sind keine Dokumente. Lade eine Datei hoch.')).toBeVisible();
	await page.getByRole('link', { name: 'Papierkorb öffnen' }).click();
	await expect(page).toHaveURL(/\/dms\/trash$/);
});

test('E48-3: only the page scrolls and every column fits the width', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 3, extraction: invoice, source: 'import', title: 'Jahresabrechnung_Nebenkosten_Musterstrasse_2026_endgueltige_Fassung' });
	await seed(request, { count: 3, extraction: invoice, source: 'mail', status: 'needs_review', title: 'Rechnung für Büromaterial und Druckerpapier im November' });
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(6);
	for (const width of [390, 761, 820, 1024, 1100, 1280, 1440, 1920]) {
		await page.setViewportSize({ width, height: 900 });
		const m = await page.evaluate(() => {
			const table = document.querySelector('[data-testid=dms-list]') as HTMLElement;
			const inner: string[] = [];
			for (let e = table.parentElement; e && e !== document.body; e = e.parentElement) if (['auto', 'scroll'].includes(getComputedStyle(e).overflowX)) inner.push(e.className);
			const right = Math.max(...[...table.querySelectorAll('tbody td')].map((c) => c.getBoundingClientRect().right));
			const title = (table.querySelector('a[data-row-link]') as HTMLElement).getBoundingClientRect().width;
			return { inner, right, title, limit: (table.parentElement as HTMLElement).getBoundingClientRect().right, page: document.documentElement.scrollWidth };
		});
		expect(m.inner, `scroll area at ${width}px`).toEqual([]);
		expect(m.right, `last column at ${width}px`).toBeLessThanOrEqual(m.limit + 1);
		expect(m.page, `page width at ${width}px`).toBeLessThanOrEqual(width);
		expect(m.title, `title width at ${width}px`).toBeGreaterThan(100);
	}
});

test('E48-5: the document shows where it came from', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 1, title: 'Aus Paperless', source: 'import', origin: { paperless_id: 4711, by: 'Root' } });
	await seed(request, { count: 1, title: 'Aus der Mail', source: 'mail', origin: { mail_from: 'rechnung@example.org', mail_subject: 'Ihre Rechnung', mail_date: 'Mon, 02 Nov 2026 10:00:00 +0100' } });
	await page.goto('/dms');
	await page.getByRole('link', { name: 'Aus Paperless' }).click();
	const origin = page.getByTestId('dms-detail-origin');
	await expect(origin).toContainText('Aus Paperless übernommen am');
	await expect(origin).toContainText('Nummer in Paperless: 4711');
	await page.goto('/dms');
	await page.getByRole('link', { name: 'Aus der Mail' }).click();
	await expect(origin).toContainText('Absender: rechnung@example.org');
	await expect(origin).toContainText('Betreff: Ihre Rechnung');
	await expect(origin).toContainText('Gesendet: 02.11.2026');
});
