import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 3E3CDA78 against the REAL backend: a fresh tenant has no document types and no number series. The master data page
// sets up the standard set, an own series is checked and saved, a quote is finalized with a number from the series and the
// series then shows as in use (format locked). Run with `npm run test:e2e:invoice` (fresh database, backend with SETUP_TOKEN,
// PUBLIC_URL=http://localhost:<E2E_PORT>, WEBAUTHN_RP_ID=localhost; see docs/FRONTEND.md section 11). Synthetic data only.
// The sender settings and the customer come through the API: the PWA has no page for them yet (WP-F6).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE, 'E2E_SETUP_TOKEN/E2E_INVOICE not set: needs a fresh backend with SETUP_TOKEN');

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string) {
	if (!shotDir) return;
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await page.waitForLoadState('networkidle');
		await page.mouse.move(0, 0);
		await page.evaluate(() => window.scrollTo(0, 0));
		await page.screenshot({ path: `${shotDir}/${name}-${mode}.png`, animations: 'disabled', fullPage: true });
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

test('AK-F6m-6 real backend: fresh tenant -> standard set -> own series -> quote numbered from the series -> series in use', async ({ browser }) => {
	test.setTimeout(120_000);
	const year = new Date().getUTCFullYear();
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Owner Test');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/, { timeout: 20_000 });
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();

	// sender settings and a customer through the API (no PWA page yet)
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const settings = await context.request.put(`/api/v1/tenants/${tenant}/invoice/settings`, {
		headers,
		data: { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE' }
	});
	expect(settings.status()).toBe(200);
	const contact = await context.request.post(`/api/v1/tenants/${tenant}/contacts`, {
		headers,
		data: { kind: 'organization', display_name: 'Muster GmbH', is_customer: true, addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] }
	});
	expect(contact.status()).toBe(201);

	// 1. fresh tenant: the overview and the form lead to the setup
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-setup-callout')).toBeVisible();
	await page.getByTestId('invoice-new-quote').click();
	await expect(page.getByTestId('invoice-no-type')).toBeVisible();
	await page.getByTestId('invoice-setup-link').click();
	await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
	await expectNoSeriousA11y(page);
	await shots(page, 'echt-stammdaten-leer');

	// 2. standard set: five types, each with its own series; the preview comes from the backend counter
	await page.getByTestId('invoice-setup').click();
	// ten sequential requests against the debug build: more time than the default 5 s
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('5 Belegtypen mit eigener Nummernserie angelegt.', { timeout: 30_000 });
	await expect(page.getByTestId('series-row')).toHaveCount(5);
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	await expect(page.getByTestId('series-row').filter({ hasText: 'Angebote' })).toContainText(`AN-${year}-0001`);

	// 3. own series: the client check names the unknown placeholder, the backend saves the valid one with start number
	await page.getByTestId('series-new').click();
	await page.getByTestId('series-name').fill('Exportrechnungen');
	await page.getByTestId('series-format').fill('EX-{JAHR}-{N}');
	await expect(page.getByTestId('series-format-error')).toContainText('{JAHR}');
	await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
	await page.getByTestId('series-start').fill('5');
	await expect(page.getByTestId('series-example')).toHaveText(`EX-${year}-005`);
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' })).toContainText(`EX-${year}-005`);
	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Exportrechnung');
	await page.getByTestId('type-kind').selectOption({ label: 'Rechnung' });
	await page.getByTestId('type-series').selectOption({ label: 'Exportrechnungen' });
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Exportrechnung' })).toContainText('Exportrechnungen');
	await expectNoSeriousA11y(page);
	await shots(page, 'echt-stammdaten-eingerichtet');

	// 4. a quote is written and finalized: the number comes from the standard series
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-setup-callout')).toHaveCount(0);
	await page.getByTestId('invoice-new-quote').click();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Angebot AN-${year}-0001`);

	// 5. the series is in use: next number moved on, format locked, no delete
	await page.goto('/invoice/masters');
	const used = page.getByTestId('series-row').filter({ hasText: 'Angebote' });
	await expect(used).toContainText(`AN-${year}-0002`);
	await expect(used).toContainText('Nummern vergeben');
	await expect(used.getByTestId('series-delete')).toHaveCount(0);
	await used.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await page.getByTestId('series-name').fill('Angebote Inland');
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('series-row').filter({ hasText: 'Angebote Inland' })).toContainText(`AN-${year}-0002`);
	await page.setViewportSize({ width: 390, height: 844 });
	expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
	await shots(page, 'echt-stammdaten-handy');
	await context.close();
});
