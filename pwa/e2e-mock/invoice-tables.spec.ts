import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 841EB776: documents, customers and articles are sorted and filtered over all entries, by mouse, keyboard and on a phone.
// Invented data only.
test.use({ actionTimeout: 10_000 });
test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeAttached();
}

const accessible = async (page: Page) => {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
};

const article = (i: number) => ({
	name: `Artikel ${String(i).padStart(3, '0')}`, sku: `A-${i}`, unit: i % 2 ? 'Stk.' : 'Std.', unit_price: `${i}.0000`, tax_rate: i % 3 ? '19.0000' : '7.0000'
});

test('articles: sort by column, filter with counts, load more, and the address keeps it', async ({ page, context }) => {
	await bootstrap(page, context);
	expect((await page.request.post('/api/__mock/invoice/items', { data: { items: Array.from({ length: 120 }, (_, i) => article(i + 1)) } })).status()).toBe(204);
	await page.goto('/invoice/items');
	const rows = page.getByTestId('item-row');
	await expect(rows).toHaveCount(50);
	await expect(page.getByTestId('items-shown')).toHaveText('50 von 120 angezeigt');
	await page.getByTestId('items-more').click();
	await expect(rows).toHaveCount(100);

	// the column name sorts all entries, the second activation turns round; by keyboard
	const price = page.getByRole('columnheader', { name: 'Einzelpreis' });
	await expect(price).toHaveAttribute('aria-sort', 'none');
	await page.getByTestId('sort-price').focus();
	await page.keyboard.press('Enter');
	await expect(price).toHaveAttribute('aria-sort', 'ascending');
	await expect(rows.first()).toContainText('Artikel 001');
	await page.keyboard.press('Enter');
	await expect(price).toHaveAttribute('aria-sort', 'descending');
	await expect(rows.first()).toContainText('Artikel 120');

	await page.getByTestId('items-filter').click();
	const panel = page.getByTestId('items-panel');
	await expect(panel.getByRole('checkbox', { name: /Std\. 60/ })).toBeVisible();
	await panel.getByRole('checkbox', { name: /Std\./ }).check();
	await panel.getByTestId('items-category-tax_rate').click();
	await panel.getByRole('checkbox', { name: /^7 % 20/ }).check();
	await accessible(page);
	await page.keyboard.press('Escape');
	await expect(panel).toBeHidden();
	await expect(page.getByTestId('items-filter')).toBeFocused();
	await expect(page.getByTestId('items-shown')).toHaveText('20 von 20 angezeigt');
	await expect(rows.first()).toContainText('Artikel 120');

	await page.reload();
	await expect(page.getByTestId('items-chips')).toContainText('Einheit: Std.');
	await expect(page.getByTestId('items-shown')).toHaveText('20 von 20 angezeigt');
	await expect(price).toHaveAttribute('aria-sort', 'descending');
	await page.getByRole('button', { name: 'Filter entfernen: USt: 7 %' }).click();
	await expect(page.getByTestId('items-shown')).toHaveText('50 von 60 angezeigt');
	await page.getByTestId('items-clear').click();
	await expect(page.getByTestId('items-shown')).toHaveText('50 von 120 angezeigt');
	await accessible(page);
});

test('on a phone the order is under "Anzeige", and documents and customers filter the same way', async ({ page, context }) => {
	await bootstrap(page, context);
	const contacts = [
		{ name: 'Anton Muster', addresses: [{ city: 'Ulm' }] },
		{ name: 'Berta Beispiel', addresses: [{ city: 'Bonn' }] },
		{ name: 'Cäsar Probe', addresses: [{ city: 'Bonn' }] }
	];
	expect((await page.request.post('/api/__mock/contacts', { data: { contacts, clear: true } })).status()).toBe(204);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/invoice/customers');
	const cards = page.getByTestId('customers-cards').getByRole('listitem');
	await expect(cards).toHaveCount(3);
	await page.getByTestId('customers-sort').click();
	await page.getByTestId('customers-panel').getByRole('radio', { name: 'Ort' }).check();
	await page.getByTestId('customers-descending').check();
	await accessible(page);
	await page.getByTestId('customers-panel').getByRole('button', { name: 'Fertig' }).click();
	await expect(cards.first()).toContainText('Ulm');
	await page.getByTestId('customers-filter').click();
	await page.getByTestId('customers-panel').getByRole('checkbox', { name: /Bonn 2/ }).check();
	await page.getByTestId('customers-show').click();
	await expect(cards).toHaveCount(2);
	await expect(page).toHaveURL(/city=Bonn/);
	expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);

	await page.goto('/invoice?kind=quote');
	await expect(page.getByTestId('invoice-empty').or(page.getByTestId('invoice-no-hit'))).toBeVisible();
	await page.getByTestId('invoice-reset').click();
	await expect(page.getByTestId('invoice-empty')).toBeVisible();
});
