import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { APIRequestContext, BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 62A39513: the page "All documents" with its folders, preview, selection and undo. Synthetic data only.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.setViewportSize({ width: 1440, height: 900 });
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

async function seed(request: APIRequestContext, data: Record<string, unknown>) {
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, ...data } })).status()).toBe(204);
}

async function seedHome(request: APIRequestContext) {
	await seed(request, { title: 'Stromrechnung', folder: 'Wohnung/Nebenkosten', doc_date: '2026-12-18', extraction: { kind: 'invoice', amount: '84.20' } });
	await seed(request, { title: 'Mietvertrag', folder: 'Wohnung', doc_date: '2026-11-02', extraction: { kind: 'contract' } });
	await seed(request, { title: 'Beitragsrechnung', folder: 'Versicherungen', doc_date: '2026-11-20', extraction: { kind: 'invoice', amount: '61.35' } });
}

const row = (page: Page, title: string) => page.getByTestId('dms-row').filter({ hasText: title });
const folder = (page: Page, name: string) => page.getByTestId('dms-folder').filter({ hasText: name });

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('folder on the left, filtered list, chosen document beside it, then previous and next on its page', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seedHome(request);
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await expect(page.getByTestId('dms-group')).toHaveCount(2);

	await folder(page, 'Wohnung').click();
	await expect(page.getByTestId('dms-title')).toHaveText('Wohnung');
	await expect(page.getByTestId('dms-row')).toHaveCount(2); // with its subfolder
	await page.getByTestId('dms-search').fill('Strom');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);

	await row(page, 'Stromrechnung').getByRole('link').first().click();
	await expect(page.getByTestId('dms-side-title')).toHaveText('Stromrechnung');
	await expect(page).toHaveURL(/\/dms\?/);
	await expectNoSeriousA11y(page);

	await page.getByTestId('dms-search').fill('');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await row(page, 'Stromrechnung').getByRole('link').first().dblclick();
	await expect(page.getByTestId('dms-detail-title')).toHaveText('Stromrechnung');
	await page.getByTestId('dms-step-next').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText('Mietvertrag');
	await page.getByTestId('dms-step-prev').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText('Stromrechnung');
	await page.getByTestId('dms-back').click();
	await expect(page.getByTestId('dms-title')).toHaveText('Wohnung');
});

test('all matches are moved into a folder and the move is taken back; a filter is kept as automatic folder', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seedHome(request);
	await page.goto('/dms');
	await page.getByTestId('dms-search').fill('rechnung');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await page.getByTestId('dms-select-all').check();
	await expect(page.getByTestId('dms-bulk-count')).toContainText('2');
	await page.getByTestId('dms-bulk-folder').selectOption({ label: 'Versicherungen' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toBeVisible();
	await page.goto('/dms');
	await folder(page, 'Versicherungen').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(2);

	await page.goto('/dms');
	await page.getByTestId('dms-search').fill('rechnung');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-folder').selectOption({ label: 'Wohnung' });
	await page.getByTestId('dms-bulk-apply').click();
	await page.getByTestId('dms-undo').click();
	await expect(page.getByTestId('dms-undo')).toHaveCount(0);
	await page.goto('/dms');
	await folder(page, 'Versicherungen').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(2); // both are back where they were before the second move

	await page.goto('/dms?q=rechnung');
	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Alle Rechnungen');
	await page.getByTestId('dms-view-submit').click();
	await expect(page.getByTestId('dms-view')).toContainText('Alle Rechnungen');
	await page.goto('/dms');
	await page.getByTestId('dms-view').click();
	await expect(page.getByTestId('dms-title')).toHaveText('Alle Rechnungen');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await expectNoSeriousA11y(page);
});

test('a folder is created on the left and opens empty with a next step', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms');
	await page.getByTestId('dms-folder-new').click();
	await page.getByTestId('dms-folder-name').fill('Steuer');
	await page.getByTestId('dms-folder-save').click();
	await folder(page, 'Steuer').click();
	await expect(page.getByTestId('dms-title')).toHaveText('Steuer');
	await expect(page.getByTestId('dms-empty')).toBeVisible();
	await expectNoSeriousA11y(page);
});

test('5,000 documents: one scrolling list, only the rows on screen are built, the end is reachable', async ({ page, context, request }) => {
	test.setTimeout(90_000);
	await bootstrap(page, context);
	await seed(request, { count: 5000 });
	await page.goto('/dms');
	await expect(page.getByTestId('dms-count')).toContainText('5.000');
	expect(await page.getByTestId('dms-row').count()).toBeLessThan(60);
	await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
	await expect(page.locator('a[data-row-link][data-offset="4999"]')).toBeVisible();
	expect(await page.getByTestId('dms-row').count()).toBeLessThan(60);
});

test('a credit note filed with the outgoing invoices is still called a credit note in the list', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { title: 'Beleg Eins', type_name: 'Rechnung', extraction: { kind: 'credit_note' } });
	await page.goto('/dms');
	await page.getByTestId('dms-sort').click();
	await page.getByTestId('dms-column-kind').check();
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('dms-row-kind')).toHaveText('Gutschrift');
});

test('a typed sender or kind becomes a filter with one click, and the filter of an automatic folder can be changed', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { title: 'Abschlag', contact: 'Stadtwerke Beispiel', extraction: { kind: 'invoice' } });
	await seed(request, { title: 'Vertrag', extraction: { kind: 'contract' } });
	await page.goto('/dms');
	await page.getByTestId('dms-search').fill('stadtw');
	await expect(page.getByTestId('dms-suggest-filter')).toHaveText(['Filtern nach Absender: Stadtwerke Beispiel']);
	await page.getByTestId('dms-suggest-filter').click();
	await expect(page).toHaveURL(/corr=/);
	await expect(page).not.toHaveURL(/q=/);
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
	await page.getByTestId('dms-search').fill('vertr');
	await page.goto('/dms?q=vertr');
	await page.getByTestId('dms-suggest-filter').filter({ hasText: 'Vertrag' }).click();
	await expect(page).toHaveURL(/art=kind%3Acontract|art=kind:contract/);
	await expect(page.getByTestId('dms-row')).toHaveCount(1);

	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Papiere');
	await page.getByTestId('dms-view-submit').click();
	await page.getByRole('button', { name: /Papiere/ }).click();
	await page.getByTestId('dms-view-actions-filter').click();
	await expect(page).toHaveURL(/edit=/);
	await page.goto(page.url().replace('art=kind%3Acontract', 'art=kind%3Ainvoice'));
	await expect(page.getByTestId('dms-row')).toContainText('Abschlag');
	await page.getByTestId('dms-filter-save').click();
	await expect(page).toHaveURL(/\/dms\?auto=/);
	await page.reload();
	await expect(page.getByTestId('dms-row')).toContainText('Abschlag');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
});

test('the selected documents get archive numbers after a confirmation', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seedHome(request);
	await page.goto('/dms');
	await page.getByTestId('dms-select-all').check();
	await page.getByTestId('dms-bulk-asn').click();
	await expect(page.getByTestId('dms-bulk-asn-dialog')).toContainText('nicht rückgängig');
	await expectNoSeriousA11y(page);
	await page.getByTestId('dms-bulk-asn-dialog').getByRole('button', { name: 'Archivnummer vergeben' }).click();
	await expect(page.getByTestId('dms-bulk-asn-dialog')).toHaveCount(0);
	const numbers: string[] = [];
	for (const title of ['Stromrechnung', 'Mietvertrag', 'Beitragsrechnung']) {
		await page.goto('/dms');
		await row(page, title).getByRole('link').first().dblclick();
		await expect(page.getByTestId('dms-detail-asn')).toHaveText(/^\d+$/);
		numbers.push((await page.getByTestId('dms-detail-asn').textContent())!);
	}
	expect(new Set(numbers).size).toBe(3);
});

test('with the keyboard alone the preview opens beside the list and follows the arrows', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seedHome(request);
	await page.goto('/dms');
	const links = page.locator('a[data-row-link]');
	await expect(links).toHaveCount(3);
	await page.keyboard.press('/');
	await expect(page.getByTestId('dms-search')).toBeFocused();
	await links.first().focus();
	await page.keyboard.press('ArrowRight');
	await expect(page.getByTestId('dms-side-title')).toHaveText(await links.first().innerText());
	await page.keyboard.press('ArrowDown');
	await expect(page.getByTestId('dms-side-title')).toHaveText(await links.nth(1).innerText());
	await page.keyboard.press('Enter');
	await expect(page.getByTestId('dms-detail-title')).toBeVisible();
});
