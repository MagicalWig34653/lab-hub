import { writeFileSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Locator, Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 87A186A3 against the REAL backend and worker: an invoice written directly, finalized, PDF, XRechnung, payments and credit
// note through the interface alone, on desktop and phone. The downloaded XRechnungen go to E2E_XML_DIR, where the official
// validator (KoSIT) judges them. Synthetic data only. Runs through `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>`.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const xmlDir = process.env.E2E_XML_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_WRITE, 'E2E_SETUP_TOKEN/E2E_INVOICE_WRITE not set: needs a fresh backend with SETUP_TOKEN');
test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	const size = page.viewportSize()!;
	await page.waitForLoadState('networkidle');
	const full = await page.evaluate(() => document.documentElement.scrollHeight);
	if (full > size.height) await page.setViewportSize({ width: size.width, height: full });
	await page.screenshot({ path: `${shotDir}/echt-schreiben-${name}.png`, animations: 'disabled' });
	await page.setViewportSize(size);
}
const file = async (page: Page, link: Locator) => {
	const response = await page.context().request.get((await link.getAttribute('href'))!);
	expect(response.status()).toBe(200);
	return response.body();
};
async function files(page: Page, name: string) {
	const view = page.getByTestId('invoice-pdf-view');
	await expect(view).toBeVisible({ timeout: 60_000 });
	const pdf = await file(page, view);
	expect(pdf.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) writeFileSync(`${shotDir}/echt-schreiben-${name}.pdf`, pdf);
	await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Im PDF steckt die E-Rechnung schon drin');
	const xml = await file(page, page.getByTestId('invoice-xrechnung'));
	expect(xml.toString()).toContain('xrechnung_3.0');
	if (xmlDir) writeFileSync(`${xmlDir}/${name}.xml`, xml);
	return xml.toString();
}

test('real backend: invoice written directly, finalized, XRechnung, part payment, rest, taken back, credit note', async ({ browser }) => {
	test.setTimeout(300_000);
	const year = new Date().getUTCFullYear();
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE', timezoneId: 'UTC' });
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

	await page.getByTestId('invoice-nav-sender').click();
	for (const [field, value] of [
		['sender-name', 'Beispiel Druck GmbH'],
		['street', 'Musterweg 1'],
		['postal-code', '12345'],
		['city', 'Musterstadt'],
		['tax-number', '12/345/67890'],
		['vat-id', 'DE123456789'],
		['email', 'rechnung@example.org'],
		['phone', '+49 30 1234567'],
		['iban', 'DE02 1203 0000 0000 2020 51'],
		['payment-term-days', '14']
	] as const)
		await page.getByTestId(`sender-${field}`).fill(value);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');

	// invoice numbers 2026-100, 2026-101 … and 2027-100 again
	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });
	await page.getByTestId('type-row').filter({ hasText: 'Rechnung' }).getByTestId('type-edit').click();
	await page.getByTestId('type-series-new').click();
	await page.getByTestId('series-name').fill('Rechnungen je Jahr');
	await page.getByTestId('series-format').fill('{YYYY}-{N:3}');
	await page.getByTestId('series-start').fill('100');
	await expect(page.getByTestId('series-example')).toHaveText(`${year}-100`);
	await page.getByTestId('series-save').click();
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Rechnungen je Jahr' })).toContainText(`${year}-100`);

	const fillInvoice = async () => {
		await page.getByTestId('invoice-line-description').fill('Katalog, 48 Seiten');
		await page.getByTestId('invoice-line-quantity').fill('10');
		await page.getByTestId('invoice-line-price').fill('100');
		await page.getByTestId('invoice-delivery-date').fill(`${year}-12-01`);
		await page.getByTestId('invoice-buyer-reference').fill('04011000-1234512345-06');
		await expect(page.getByTestId('preview-gross')).toHaveText(/1\.190,00\s€/);
	};
	for (const [device, viewport, index] of [
		['desktop', { width: 1280, height: 900 }, 0],
		['handy', { width: 390, height: 844 }, 1]
	] as const) {
		await page.setViewportSize(viewport);
		const number = `${year}-${100 + index}`;
		await page.goto('/invoice');
		await page.getByTestId('invoice-new-invoice').click();
		if (index === 0) {
			await page.getByTestId('customer-new-here').click();
			await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
			await page.getByTestId('customer-street').fill('Hauptstraße 2');
			await page.getByTestId('customer-postal-code').fill('54321');
			await page.getByTestId('customer-city').fill('Beispielort');
			await page.getByTestId('customer-email').fill('einkauf@example.org');
			await page.getByTestId('customer-save').click();
			// the open sheet keeps the focus: whatever is typed before it closes is lost
			await expect(page.getByTestId('customer-sheet')).toBeHidden();
			await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
		} else await chooseCustomer(page, 'Beispiel Verlag GmbH');
		await fillInvoice();
		await shot(page, `1-neu-${device}`);
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung ${number}`);
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Offen');
		await files(page, `rechnung-${device}`);
		await shot(page, `2-offen-${device}`);

		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-amount').fill('500');
		if (index === 1)
			await page.route('**/payments', async (route) => {
				await route.fetch();
				await route.abort('connectionreset');
			});
		await expect(page.getByTestId('payment-effect')).toHaveText(/Danach noch offen: 690,00\s€/);
		await page.getByTestId('payment-save').click();
		if (index === 1) await expect(page.getByTestId('payment-form').getByTestId('error-banner')).toContainText('Ob die Zahlung gebucht wurde, ist unklar.');
		await page.unrouteAll();
		// the answer got lost on the phone: saving again books nothing twice
		if (index === 1) await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Teilweise bezahlt');
		await shot(page, `3-teilweise-${device}`);
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig bezahlt');
		await shot(page, `4-bezahlt-${device}`);
		await page.getByTestId('invoice-pay-take-back').last().click();
		await page.getByTestId('payment-take-back-confirm').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/690,00\s€/);

		await page.getByTestId('invoice-credit').click();
		await page.getByTestId('invoice-credit-dialog-confirm').click();
		await expect(page.getByTestId('page-lead')).toHaveText(`Entwurf zu Rechnung ${number}, Beispiel Verlag GmbH`);
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('2');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Gutschrift GS-${year}-000${index + 1}`);
		expect(await files(page, `gutschrift-${device}`)).toContain(number);
		await shot(page, `5-gutschrift-${device}`);
		await page.getByTestId('invoice-credited').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/452,00\s€/);
		await shot(page, `6-nach-gutschrift-${device}`);
	}

	// the first invoice of the next year begins at 100 again
	await page.goto('/invoice/new?kind=invoice');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await fillInvoice();
	await page.getByTestId('invoice-issue-date').fill(`${year + 1}-01-04`);
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung ${year + 1}-100`);
	await shot(page, '7-naechstes-jahr-handy');
	await context.close();
});
