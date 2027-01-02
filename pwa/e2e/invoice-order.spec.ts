import { writeFileSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card L-637B against the REAL backend and worker, through the interface alone: quote, order, delivery note and invoice, each
// finalized and with its PDF, the state on the order following along. Side paths: an order without a quote and an invoice written
// directly from it. Synthetic data only. Runs through `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>`.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_ORDER, 'E2E_SETUP_TOKEN/E2E_INVOICE_ORDER not set: needs a fresh backend with SETUP_TOKEN');
test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	const size = page.viewportSize()!;
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	const full = await page.evaluate(() => document.documentElement.scrollHeight);
	if (full > size.height) await page.setViewportSize({ width: size.width, height: full });
	await page.screenshot({ path: `${shotDir}/echt-auftrag-${name}.png`, animations: 'disabled' });
	await page.setViewportSize(size);
}

/** Finalizes the open draft, checks its title and reads the PDF the worker printed. */
async function finalizeWithPdf(page: Page, title: string, name: string) {
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(title);
	const view = page.getByTestId('invoice-pdf-view');
	await expect(view).toBeVisible({ timeout: 60_000 });
	const response = await page.context().request.get((await view.getAttribute('href'))!);
	expect(response.status()).toBe(200);
	const pdf = await response.body();
	expect(pdf.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) writeFileSync(`${shotDir}/echt-auftrag-${name}.pdf`, pdf);
	await shot(page, name);
}

async function convert(page: Page, target: 'order_confirmation' | 'delivery_note' | 'invoice', title: string) {
	await page.getByTestId(`invoice-convert-${target}`).click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(title);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText(/Entwurf/);
}

/** Opens a document from the list, the way a person gets back to it. */
async function openFromList(page: Page, number: string) {
	await page.getByRole('link', { name: 'Zurück zu den Belegen' }).click();
	await page.getByTestId('invoice-row').filter({ hasText: number }).getByTestId('invoice-open').click();
	await expect(page.getByTestId('invoice-detail-title')).toContainText(number);
}

async function fillDraft(page: Page, description: string, quantity: string, price: string) {
	await page.getByTestId('invoice-line-description').fill(description);
	await page.getByTestId('invoice-line-quantity').fill(quantity);
	await page.getByTestId('invoice-line-price').fill(price);
	await page.getByTestId('invoice-save').click();
}

test('real backend: quote to order, delivery note and invoice; order without a quote invoiced directly', async ({ browser }) => {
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
	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// ---- quote -> order -> delivery note -> invoice ----
	await page.goto('/invoice');
	await page.getByTestId('invoice-new-quote').click();
	await page.getByTestId('customer-new-here').click();
	await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.getByTestId('customer-street').fill('Hauptstraße 2');
	await page.getByTestId('customer-postal-code').fill('54321');
	await page.getByTestId('customer-city').fill('Beispielort');
	await page.getByTestId('customer-email').fill('einkauf@example.org');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-sheet')).toBeHidden();
	await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
	await page.getByTestId('invoice-delivery-date').fill(`${year}-12-15`);
	await fillDraft(page, 'Katalog, 48 Seiten', '10', '100');
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Angebot');
	await finalizeWithPdf(page, `Angebot AN-${year}-0001`, '1-angebot');

	await convert(page, 'order_confirmation', 'Auftrag');
	await expect(page.getByTestId('invoice-origin')).toHaveText('Aus einem Angebot');
	await finalizeWithPdf(page, `Auftrag AB-${year}-0001`, '2-auftrag');
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Offen');

	await convert(page, 'delivery_note', 'Lieferschein');
	await finalizeWithPdf(page, `Lieferschein LS-${year}-0001`, '3-lieferschein');
	await openFromList(page, `AB-${year}-0001`);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Geliefert');
	await shot(page, '4-auftrag-geliefert');

	await openFromList(page, `LS-${year}-0001`);
	await convert(page, 'invoice', 'Rechnung');
	await finalizeWithPdf(page, `Rechnung RE-${year}-0001`, '5-rechnung');
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Offen');
	await openFromList(page, `AB-${year}-0001`);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Abgerechnet');
	await shot(page, '6-auftrag-abgerechnet');

	// ---- order without a quote, invoiced directly from the order ----
	await page.goto('/invoice');
	await page.getByTestId('invoice-new-order_confirmation').click();
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-delivery-date').fill(`${year}-12-18`);
	await fillDraft(page, 'Flyer A5, 500 Stück', '2', '100,50');
	await expect(page.getByTestId('invoice-origin')).toHaveText('Ohne Angebot angelegt');
	await finalizeWithPdf(page, `Auftrag AB-${year}-0002`, '7-auftrag-ohne-angebot');
	await convert(page, 'invoice', 'Rechnung');
	await finalizeWithPdf(page, `Rechnung RE-${year}-0002`, '8-rechnung-aus-auftrag');
	await openFromList(page, `AB-${year}-0002`);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Abgerechnet');
	await shot(page, '9-auftrag-ohne-angebot-abgerechnet');

	await page.getByRole('link', { name: 'Zurück zu den Belegen' }).click();
	await expect(page.getByTestId('invoice-row')).toHaveCount(6);
	await shot(page, '10-belegliste');
	await page.emulateMedia({ colorScheme: 'dark' });
	await shot(page, '10-belegliste-dunkel');
	await page.setViewportSize({ width: 390, height: 844 });
	await shot(page, '10-belegliste-handy-dunkel');
	await page.emulateMedia({ colorScheme: 'light' });
	await page.getByTestId('invoice-row').filter({ hasText: `AB-${year}-0001` }).getByTestId('invoice-open').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Auftrag AB-${year}-0001`);
	await shot(page, '11-auftrag-handy');
	await context.close();
});
