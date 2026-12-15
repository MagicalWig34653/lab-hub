import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-R2b/WP-F6a against the mock backend (mock/invoice.ts): "Neuer Auftrag" next to "Neues Angebot", an order without a quote,
// finalize, delivery note and invoice from it, order flow. Synthetic data only.
// E2E_SCREENSHOT_DIR=<dir> writes pictures in light and dark (design review).
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: Parameters<typeof addVirtualAuthenticator>[0]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-title')).toBeVisible();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	await page.screenshot({ path: `${shotDir}/${name}.png`, animations: 'disabled' });
}

async function newOrder(page: Page, description: string, price: string) {
	await page.getByTestId('invoice-new-order_confirmation').click();
	await expect(page.getByTestId('invoice-form')).toHaveAttribute('data-kind', 'order_confirmation');
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill(description);
	await page.getByTestId('invoice-line-price').fill(price);
}

test('AK-R2b-5 both entry points exist side by side; an order is created without a quote, finalized, delivered and invoiced', async ({ page, context }) => {
	await bootstrap(page, context);
	await expect(page.getByTestId('invoice-empty')).toBeVisible();
	await expect(page.getByTestId('invoice-new-quote')).toHaveText('Neues Angebot');
	await expect(page.getByTestId('invoice-new-order_confirmation')).toHaveText('Neuer Auftrag');
	await expectNoSeriousA11y(page);

	// "Neuer Auftrag": validation first, then the draft
	await page.getByTestId('invoice-new-order_confirmation').click();
	await expect(page).toHaveURL(/\/invoice\/new\?kind=order_confirmation$/);
	await expect(page.getByTestId('invoice-form-title')).toHaveText('Neuer Auftrag');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-problems')).toContainText('Bitte wähle einen Kunden.');
	await expect(page.getByTestId('invoice-problems')).toContainText('Bitte gib mindestens eine Position an.');
	await expectNoSeriousA11y(page);
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-quantity').fill('2');
	await page.getByTestId('invoice-line-price').fill('100,50');
	await shot(page, 'order-new');
	await page.getByTestId('invoice-save').click();

	// draft: server totals, origin "without a quote", no number yet
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag');
	await expect(page.getByTestId('invoice-origin')).toHaveText('Ohne Angebot angelegt');
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('201,00');
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('239,19');
	await expect(page.getByTestId('invoice-convert-invoice')).toHaveCount(0);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0001');
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Offen');
	await shot(page, 'order-detail');

	// delivery note and invoice from the order; the order follows the final documents
	await page.getByTestId('invoice-convert-delivery_note').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Lieferschein');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Lieferschein LS-0001');
	await page.getByRole('link', { name: 'Zurück zu den Belegen' }).click();
	await page.locator('[data-kind="order_confirmation"] [data-testid="invoice-open"]').click();
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Geliefert');
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
	await page.getByRole('link', { name: 'Zurück zu den Belegen' }).click();
	await expect(page.getByTestId('invoice-row')).toHaveCount(3);
	await expect(page.locator('[data-kind="order_confirmation"] [data-testid="invoice-state"]')).toHaveText('Abgerechnet');
	await expectNoSeriousA11y(page);
	await shot(page, 'order-list');
});

test('AK-R2b-6 the quote path stays: quote, finalize, order from it, own number series', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.getByTestId('invoice-new-quote').click();
	await expect(page.getByTestId('invoice-form-title')).toHaveText('Neues Angebot');
	await page.getByTestId('invoice-contact').selectOption({ label: 'Beispiel AG' });
	await page.getByTestId('invoice-line-description').fill('Banner 2 x 1 m');
	await page.getByTestId('invoice-line-price').fill('80');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Angebot AN-0001');
	await expect(page.getByTestId('invoice-origin')).toHaveCount(0);
	await page.getByTestId('invoice-convert-order_confirmation').click();
	await expect(page.getByTestId('invoice-origin')).toHaveText('Aus einem Angebot');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0001');
	// a second, direct order gets the next number of the same series
	await page.goto('/invoice');
	await newOrder(page, 'Aufkleber', '5');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0002');
});

for (const mode of ['light', 'dark'] as const) {
	test(`AK-R2b-7 "Neuer Auftrag" has no serious accessibility findings and looks right in ${mode}`, async ({ page, context }) => {
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		await page.getByTestId('invoice-new-order_confirmation').click();
		await expect(page.getByTestId('invoice-form')).toBeVisible();
		await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
		await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
		await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
		await page.getByTestId('invoice-line-quantity').fill('2');
		await page.getByTestId('invoice-line-price').fill('100,50');
		await page.getByTestId('invoice-line-add').click();
		await expect(page.getByTestId('invoice-line')).toHaveCount(2);
		await expectNoSeriousA11y(page);
		await shot(page, `neuer-auftrag-${mode}`);
		// phone width: no horizontal page scroll
		await page.setViewportSize({ width: 390, height: 844 });
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
		await shot(page, `neuer-auftrag-phone-${mode}`);
	});
}
