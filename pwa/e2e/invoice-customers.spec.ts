import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 0CED3CEF against the REAL backend and worker: a fresh tenant reaches a finalized invoice with number and PDF through the
// interface alone. Customer and sender data are typed in like a person does; nothing is created through the API. Synthetic data only.
// Runs against the built images: `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (also in the Docker workflow).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_CUSTOMERS, 'E2E_SETUP_TOKEN/E2E_INVOICE_CUSTOMERS not set: needs a fresh backend with SETUP_TOKEN');
test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

/** Light and dark, desktop 1280 and phone 390, each checked for accessibility. */
async function shots(page: Page, name: string, overlay = false) {
	for (const [suffix, width, height] of [['', 1280, 900], ['-handy', 390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			// no colour transition while the contrast is measured
			await page.emulateMedia({ colorScheme: mode, reducedMotion: 'reduce' });
			await page.waitForLoadState('networkidle');
			const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
			if (!shotDir) continue;
			await page.mouse.move(0, 0);
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (!overlay && full > height) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/echt-${name}${suffix}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

/** Saves while the first answer gets lost: the server stores, the page says it is unclear, saving again goes on without a second entry. */
async function losingFirstAnswer(page: Page, glob: string, button: string) {
	await page.route(glob, async (route) => {
		if (route.request().method() !== 'POST') return route.fallback();
		expect((await route.fetch()).status()).toBe(201);
		await route.abort('connectionreset');
	});
	await page.getByTestId(button).click();
	await expect(page.getByTestId('error-banner').last()).toContainText('Ob gespeichert wurde, ist unklar.');
	await page.unroute(glob);
	await page.getByTestId(button).click();
}

test('real backend: sender data and customer through the interface, then an invoice with number and PDF', async ({ browser }) => {
	test.setTimeout(240_000);
	const year = new Date().getUTCFullYear();
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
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
	await page.getByTestId('nav-invoice').click();

	// sender data once, still without the tax number
	await page.getByTestId('invoice-nav-sender').click();
	await page.getByTestId('sender-sender-name').fill('Beispiel Druck GmbH');
	await page.getByTestId('sender-street').fill('Musterweg 1');
	await page.getByTestId('sender-postal-code').fill('12345');
	await page.getByTestId('sender-city').fill('Musterstadt');
	await page.getByTestId('sender-email').fill('post@example.org');
	await page.getByTestId('sender-iban').fill('DE02 1203 0000 0000 2020 51');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await expect(page.getByTestId('sender-gaps')).toContainText('Steuernummer oder USt-IdNr.');
	await shots(page, 'absenderdaten');

	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// the first customer is created from the order, the order stays open
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-new-order_confirmation').click();
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-delivery-date').fill(`${year}-12-15`);
	await page.getByTestId('customer-new-here').click();
	await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.getByTestId('customer-street').fill('Hauptstraße 2');
	await page.getByTestId('customer-postal-code').fill('54321');
	await page.getByTestId('customer-city').fill('Beispielort');
	await page.getByTestId('customer-email').fill('einkauf@example.org');
	await losingFirstAnswer(page, '**/contacts', 'customer-save');
	await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
	await losingFirstAnswer(page, '**/invoice/documents', 'invoice-save');
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { memberships: { tenant_id: string }[] };
	for (const list of ['contacts', 'invoice/documents']) {
		const { items } = (await (await context.request.get(`/api/v1/tenants/${session.memberships[0].tenant_id}/${list}`)).json()) as { items: unknown[] };
		expect(items, `one entry in ${list}`).toHaveLength(1);
	}
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toContainText(`-${year}-0001`);

	// the invoice names the missing tax number before it is final
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-gap-tax')).toBeVisible();
	await expect(page.getByTestId('invoice-gap-address')).toHaveCount(0);
	await expect(page.getByTestId('invoice-gap-customer')).toHaveCount(0);
	await shots(page, 'rechnung-luecke', true);
	await page.getByTestId('invoice-gap-tax').getByRole('button').click();
	await page.getByTestId('sender-tax-number').fill('12/345/67890');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('invoice-gap-done')).toBeVisible();
	await page.getByTestId('invoice-gaps-cancel').click();

	// EE2A0E7B: with an otherwise complete draft and no buyer reference, the PDF would still lack an e-invoice.
	const dialog = page.getByTestId('invoice-gaps');
	const finalize = page.getByTestId('invoice-finalize');
	await finalize.click();
	await expect(dialog).toBeVisible();
	await expect(dialog).toContainText('Ohne E-Rechnung abschließen?');
	await expect(dialog).toContainText('In deinen Absenderdaten fehlt die USt-IdNr.');
	await shots(page, 'erechnung-warnung', true);
	await dialog.getByTestId('invoice-gaps-cancel').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(finalize).toBeVisible();
	await finalize.click();
	await dialog.getByRole('button', { name: 'USt-IdNr. eintragen' }).click();
	await expect(page.getByTestId('sender-vat-id')).toBeFocused();
	await page.getByTestId('sender-vat-id').fill('DE123456789');
	await page.getByTestId('sender-save').click();
	await expect(dialog).toBeHidden();
	await finalize.click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung RE-${year}-0001`);
	await expect(dialog).toBeHidden();
	await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Im PDF steckt die E-Rechnung schon drin', { timeout: 60_000 });
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Beispiel Verlag GmbH');
	const view = page.getByTestId('invoice-pdf-view');
	await expect(view).toBeVisible({ timeout: 60_000 });
	const pdf = await context.request.get((await view.getAttribute('href'))!);
	expect(pdf.headers()['content-type']).toBe('application/pdf');
	const bytes = await pdf.body();
	expect(bytes.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) (await import('node:fs')).writeFileSync(`${shotDir}/echt-rechnung.pdf`, bytes);
	await shots(page, 'rechnung-fertig');

	// the customer stands in the list with place and e-mail, and can be found and chosen again
	await page.getByTestId('invoice-nav-customers').click();
	await page.getByTestId('customers-search').fill('verlag');
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await expect(page.getByTestId('customer-row')).toContainText('Beispielort');
	await expect(page.getByTestId('customer-row')).toContainText('einkauf@example.org');
	await shots(page, 'kunden');
	await page.goto('/invoice/new?kind=quote');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await context.close();
});
