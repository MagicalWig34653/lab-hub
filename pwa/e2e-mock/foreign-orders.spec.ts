import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-FA1 against the mock backend (mock/invoice.ts): foreign orders at a final customer order, kanban board, status moves with
// note rules, traffic light, history, dashboard card. Synthetic data only.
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

/** A final customer order; the page stays on its detail. */
async function finalOrder(page: Page) {
	await page.getByTestId('invoice-new-order_confirmation').click();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('100');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0001');
}

async function newForeignOrder(page: Page, what: string, promised: string) {
	await page.getByTestId('fo-block-new').click();
	await expect(page.getByTestId('fo-form')).toBeVisible();
	await page.getByTestId('fo-supplier').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('fo-what').fill(what);
	await page.getByTestId('fo-promised-on').fill(promised);
	await page.getByTestId('fo-cost').fill('42,5');
	await page.getByTestId('fo-save').click();
	await expect(page.getByTestId('fo-detail-title')).toContainText(what);
}

test('AK-FA1-UI-1 a foreign order is created at a final order, shows the traffic light and the history', async ({ page, context }) => {
	await bootstrap(page, context);
	// a draft has no block
	await page.getByTestId('invoice-new-order_confirmation').click();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill('Flyer A5');
	await page.getByTestId('invoice-line-price').fill('100');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag');
	await expect(page.getByTestId('fo-block')).toHaveCount(0);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0001');
	await expect(page.getByTestId('fo-block')).toBeVisible();
	await expect(page.getByTestId('fo-block')).toContainText('Fremdaufträge (0)');

	// validation first
	await page.getByTestId('fo-block-new').click();
	await expect(page.getByTestId('fo-form')).toBeVisible();
	await page.getByTestId('fo-save').click();
	await expect(page.getByTestId('fo-problems')).toContainText('Bitte wähle einen Lieferanten.');
	await expectNoSeriousA11y(page);

	await page.getByTestId('fo-supplier').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('fo-what').fill('Druck der Flyer');
	await page.getByTestId('fo-promised-on').fill('2020-01-01');
	await page.getByTestId('fo-cost').fill('42,5');
	await page.getByTestId('fo-save').click();

	await expect(page.getByTestId('fo-detail-title')).toContainText('Druck der Flyer');
	await expect(page.getByTestId('fo-detail-status')).toHaveText('Angefragt');
	await expect(page.getByTestId('fo-detail-due')).toContainText('Überfällig');
	await expect(page.getByTestId('fo-event')).toHaveCount(1);
	await expectNoSeriousA11y(page);
	await shot(page, 'fo-detail');

	// back at the order: block with the traffic light
	await page.getByRole('link', { name: 'AB-0001' }).click();
	await expect(page.getByTestId('fo-block-row')).toHaveAttribute('data-light', 'red');
	await expect(page.getByTestId('fo-block')).toContainText('Fremdaufträge (1)');
});

test('AK-FA1-UI-2 board: move with keyboard-capable menu, note rules, history, overdue filter, dashboard card', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalOrder(page);
	await newForeignOrder(page, 'Druck der Flyer', '2020-01-01');
	await page.goto('/invoice/foreign-orders');
	await expect(page.getByTestId('fo-title')).toBeVisible();
	await expect(page.getByTestId('fo-col-requested').getByTestId('fo-card')).toHaveCount(1);
	await expect(page.getByTestId('fo-due')).toContainText('Überfällig');
	await shot(page, 'fo-board');

	// forward is free (select instead of drag and drop)
	await page.getByTestId('fo-move').selectOption('ordered');
	await expect(page.getByTestId('fo-col-ordered').getByTestId('fo-card')).toHaveCount(1);
	await expect(page.getByTestId('fo-col-requested').getByTestId('fo-card')).toHaveCount(0);

	// backward needs a note
	await page.getByTestId('fo-move').selectOption('requested');
	await expect(page.getByTestId('fo-note-form')).toBeVisible();
	await expect(page.getByTestId('fo-note-confirm')).toBeDisabled();
	await page.getByTestId('fo-note').fill('Lieferant hat die Bestellung nicht bestätigt');
	await page.getByTestId('fo-note-confirm').click();
	await expect(page.getByTestId('fo-col-requested').getByTestId('fo-card')).toHaveCount(1);
	await expectNoSeriousA11y(page);

	// filter: overdue only
	await page.getByTestId('fo-filters').getByRole('checkbox').check();
	await expect(page.getByTestId('fo-card')).toHaveCount(1);

	// the history shows creation, move and move back (with note)
	await page.getByTestId('fo-open').click();
	await expect(page.getByTestId('fo-event')).toHaveCount(3);
	await expect(page.getByTestId('fo-history')).toContainText('Lieferant hat die Bestellung nicht bestätigt');

	// dashboard card
	await page.goto('/dashboard');
	await expect(page.getByTestId('fo-card-dashboard')).toBeVisible();
	await expect(page.getByTestId('fo-card-open')).toContainText('1');
	await expect(page.getByTestId('fo-card-overdue')).toContainText('1');
	await expectNoSeriousA11y(page);
	await shot(page, 'fo-dashboard');
});

for (const mode of ['light', 'dark'] as const) {
	test(`AK-FA1-UI-3 board has no serious accessibility findings and looks right in ${mode} at phone width`, async ({ page, context }) => {
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		await finalOrder(page);
		await newForeignOrder(page, 'Druck der Flyer', '2020-01-01');
		await page.setViewportSize({ width: 390, height: 800 });
		await page.goto('/invoice/foreign-orders');
		await expect(page.getByTestId('fo-board')).toBeVisible();
		await expectNoSeriousA11y(page);
		await shot(page, `fo-board-phone-${mode}`);
	});
}
