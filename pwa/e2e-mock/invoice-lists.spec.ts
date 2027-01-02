import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 898EBD12: the lists name the customer, contact no. 201 can be chosen everywhere, costs are written like money.
// Synthetic data only. E2E_SCREENSHOT_DIR=<dir> writes pictures light and dark, desktop (1280) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const address = { street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' };

test.use({ actionTimeout: 10_000 });
test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext, modules: string[]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	for (const key of modules) {
		await page.getByTestId(`module-toggle-${key}`).click();
		await expect(page.getByTestId(`nav-${key}`)).toBeAttached();
	}
	// 201 contacts, the last one by name and by date is the one the tests need
	const contacts = Array.from({ length: 200 }, (_, i) => ({ name: `Kontakt ${String(i + 1).padStart(3, '0')}`, is_supplier: true, addresses: [address] }));
	contacts.push({ name: 'Zeta Papier KG', is_supplier: true, addresses: [address] });
	expect((await page.request.post('/api/__mock/contacts', { data: { contacts, clear: true } })).status()).toBe(204);
}

/** Checks accessibility and the width, and writes the four pictures. */
async function both(page: Page, name: string) {
	for (const [suffix, width, height] of [['', 1280, 900], ['-handy', 390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode, reducedMotion: 'reduce' });
			await page.waitForLoadState('networkidle');
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
			const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
			if (shotDir) await page.screenshot({ path: `${shotDir}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

async function save(page: Page, kind: string, customer: string) {
	await page.goto(`/invoice/new?kind=${kind}`);
	await page.getByTestId('invoice-contact').click();
	await page.getByTestId('customer-search').fill(customer);
	await expect(page.getByTestId('customer-option')).toHaveCount(1);
	await page.getByTestId('customer-option').click();
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('1000');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
}

test('both document lists name the customer, also contact no. 201 and on drafts without a number', async ({ page, context }) => {
	test.setTimeout(60_000);
	await bootstrap(page, context, ['invoice']);
	await save(page, 'quote', 'Kontakt 007');
	await save(page, 'order_confirmation', 'Zeta Papier KG');
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Zeta Papier KG');
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/^Rechnung RE-/);

	await page.goto('/invoice');
	const rows = page.getByTestId('invoice-row');
	await expect(rows).toHaveCount(3);
	await expect(page.getByTestId('invoice-list').getByRole('columnheader', { name: 'Kunde' })).toBeVisible();
	await expect(rows.filter({ hasText: 'Angebot' })).toContainText('Kontakt 007');
	await expect(rows.filter({ hasText: 'Rechnung' })).toContainText('Zeta Papier KG');
	await both(page, 'belege-mit-kunde');
	await page.goto('/invoice?open=open');
	await expect(rows).toHaveCount(1);
	await expect(rows).toContainText('Zeta Papier KG');
	await both(page, 'offene-posten-mit-kunde');
});

test('foreign order: supplier no. 201 can be chosen, the cost reads 1.190,00 €', async ({ page, context }) => {
	test.setTimeout(60_000);
	await bootstrap(page, context, ['invoice']);
	await save(page, 'order_confirmation', 'Zeta Papier KG');
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('fo-block-new').click();
	await page.getByTestId('fo-supplier').selectOption({ label: 'Zeta Papier KG' });
	await page.getByTestId('fo-what').fill('Druck der Flyer');
	await page.getByTestId('fo-cost').fill('1190');
	await page.getByTestId('fo-save').click();
	await expect(page.getByTestId('fo-detail-meta')).toContainText(/: 1\.190,00\s€/);
	await both(page, 'fremdauftrag-kosten');
});

test('documents: contact no. 201 can be chosen as correspondent', async ({ page, context }) => {
	await bootstrap(page, context, ['dms']);
	await page.goto('/dms');
	// the list filter offers only senders that documents have; every contact is offered when a document gets one
	await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Brief' } });
	await page.reload();
	await page.getByTestId('dms-row').getByRole('checkbox').check();
	const filter = page.getByTestId('dms-bulk-corr');
	await expect(filter.locator('option', { hasText: 'Zeta Papier KG' })).toHaveCount(1);
});
