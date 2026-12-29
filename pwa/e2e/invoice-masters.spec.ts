import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';
import { chooseCustomer } from './choose-customer';

// Card 3E3CDA78 against the REAL backend: a fresh tenant has no document types and no number series. The master data page
// sets up the standard set, an own series with a first number above 1 is only "first number set" (not "numbers issued"), a
// type gets a new series from its own form, a new order without customers and a draft without sender data say what is
// missing (finalize locked until the sender data exist), and after a finalized quote its series shows "Nummern vergeben" (format locked). Synthetic data only.
// Runs against the built image: `scripts/e2e-invoice-stack.sh <image> [shotdir]` (also in the Docker workflow, pictures as
// artifact). The customer and the sender data come through the API here; invoice-customers.spec.ts enters them in the interface.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE, 'E2E_SETUP_TOKEN/E2E_INVOICE not set: needs a fresh backend with SETUP_TOKEN');

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

/** Light and dark, desktop 1280 and phone 390; the viewport grows to the page height so the sidebar reaches the bottom. */
async function shots(page: Page, name: string) {
	if (!shotDir) return;
	for (const [suffix, width, height] of [['', 1280, 900], ['-handy', 390, 844]] as const) {
		await page.setViewportSize({ width, height });
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			await page.waitForLoadState('networkidle');
			await page.mouse.move(0, 0);
			await page.evaluate(() => window.scrollTo(0, 0));
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (full > height) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/echt-${name}${suffix}-${mode}.png`, animations: 'disabled' });
			if (full > height) await page.setViewportSize({ width, height });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

async function openSeries(page: Page) {
	if (!(await page.getByTestId('series-new').isVisible())) await page.getByTestId('series-toggle').click();
	await expect(page.getByTestId('series-new')).toBeVisible();
}

test('AK-F6m-6 real backend: fresh tenant -> standard set -> own series -> hints for customers and sender -> numbers issued', async ({ browser }) => {
	test.setTimeout(240_000);
	const year = new Date().getUTCFullYear();
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/, { timeout: 20_000 });
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token };

	// 1. fresh tenant: the overview leads to the setup, the empty page offers the standard set
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-setup-callout')).toBeVisible();
	await shots(page, 'rechnungen-hinweis');
	await page.getByTestId('invoice-setup-callout-link').click();
	await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
	await expect(page.getByTestId('types-section')).toHaveCount(0);
	await expectNoSeriousA11y(page);
	await shots(page, 'stammdaten-leer');

	// 2. standard set: five types, the table names each series with its next number from the backend counter
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('5 Belegtypen mit eigener Nummernserie angelegt.', { timeout: 30_000 });
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	await expect(page.getByTestId('type-row').filter({ hasText: 'Angebot' })).toContainText(`Angebote · nächste AN-${year}-0001`);
	await expectNoSeriousA11y(page);
	await shots(page, 'stammdaten-eingerichtet');
	await page.getByTestId('invoice-masters-status-close').click();

	// 3. a type gets its own series from the type form; the first number 5 fixes the pattern but issues no number
	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Exportrechnung');
	await page.getByTestId('type-kind').selectOption({ label: 'Rechnung' });
	await page.getByTestId('type-series-new').click();
	await page.getByTestId('series-name').fill('Exportrechnungen');
	await page.getByTestId('series-format').fill('EX-{JAHR}-{N}');
	await expect(page.getByTestId('series-format-error')).toContainText('{JAHR}');
	await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
	await page.getByTestId('series-start').fill('5');
	await expect(page.getByTestId('series-example')).toHaveText(`EX-${year}-005`);
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('type-series').locator('option:checked')).toHaveText('Exportrechnungen');
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Exportrechnung' })).toContainText(`Exportrechnungen · nächste EX-${year}-005`);
	await openSeries(page);
	const exportRow = page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' });
	await expect(exportRow).toContainText('Erste Nummer festgelegt');
	await expect(exportRow).not.toContainText('Nummern vergeben');
	await expect(exportRow.getByTestId('series-delete')).toHaveCount(0);
	await exportRow.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format-locked')).toContainText('erste Nummer schon festgelegt');
	await expectNoSeriousA11y(page);
	await shots(page, 'stammdaten-serie-erste-nummer');
	await page.getByTestId('series-cancel').click();

	// 4. new order without customers: the form says what is missing instead of an empty choice
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-new-order_confirmation').click();
	await expect(page.getByTestId('invoice-no-contacts')).toContainText('Noch keine Kunden');
	await shots(page, 'auftrag-ohne-kunden');

	// 5. a customer through the API; finalize without sender data says what is missing
	const contact = await context.request.post(`/api/v1/tenants/${tenant}/contacts`, {
		headers,
		data: { kind: 'organization', display_name: 'Muster GmbH', is_customer: true, addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] }
	});
	expect(contact.status()).toBe(201);
	await page.goto('/invoice/new?kind=quote');
	await chooseCustomer(page, 'Muster GmbH');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-save').click();
	// the draft names the missing sender data before any click, and finalize stays locked
	await expect(page.getByTestId('invoice-missing-sender')).toContainText('Absenderdaten');
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
	await shots(page, 'auftrag-ohne-absender');

	// 6. sender data through the API, then the quote gets its number from the series
	const settings = await context.request.put(`/api/v1/tenants/${tenant}/invoice/settings`, {
		headers,
		data: { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE' }
	});
	expect(settings.status()).toBe(200);
	await page.reload();
	await expect(page.getByTestId('invoice-missing-sender')).toHaveCount(0);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Angebot AN-${year}-0001`);

	// 7. now numbers are issued: the row and the lock text say so
	await page.goto('/invoice/masters');
	await openSeries(page);
	const used = page.getByTestId('series-row').filter({ hasText: 'Angebote' });
	await expect(used).toContainText(`AN-${year}-0002`);
	await expect(used).toContainText('Nummern vergeben');
	await expect(used.getByTestId('series-delete')).toHaveCount(0);
	await used.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await expect(page.getByTestId('series-format-locked')).toContainText('hat schon Nummern vergeben');
	await shots(page, 'stammdaten-nummern-vergeben');
	await page.getByTestId('series-name').fill('Angebote Inland');
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('series-row').filter({ hasText: 'Angebote Inland' })).toContainText(`AN-${year}-0002`);
	await context.close();
});
