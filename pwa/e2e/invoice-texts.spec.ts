import { readFileSync, writeFileSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Locator, Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 694E14F5 against the REAL backend and worker: an invoice with intro, headings, units, descriptions of several lines, service
// month and closing text over several pages, through the interface alone. Once with the standard layout on a desktop, once with an
// imported layout on a phone; preview and final PDF each. The XRechnungen go to E2E_XML_DIR, where the official validator (KoSIT)
// judges them. Synthetic data only. Runs through `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>`.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const xmlDir = process.env.E2E_XML_DIR;
const LAYOUT = new URL('../../backend/Tests/Fixtures/invoice-layout/letterhead.taxlayout', import.meta.url);

test.skip(!setupToken || !process.env.E2E_INVOICE_TEXTS, 'E2E_SETUP_TOKEN/E2E_INVOICE_TEXTS not set: needs a fresh backend with SETUP_TOKEN');
test.use({ actionTimeout: 15_000, channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

const INTRO = 'Vielen Dank für Ihren Auftrag.\nWir berechnen Ihnen die folgenden Leistungen:';
const CLOSING = 'Wir freuen uns auf den nächsten Auftrag.';
type Row = [string, string, string, string];
const GROUPS: [string, Row[]][] = [
	['Gestaltung', [
		['Katalog, 48 Seiten\nSatz und Bildbearbeitung\nzwei Korrekturläufe', '12,5', 'Std.', '80'],
		['Umschlag\nEntwurf in drei Varianten', '1', 'pauschal', '350'],
		['Abstimmung vor Ort\nmit Muster und Farbproben', '2', 'Std.', '80'],
		['Bildrechte\nfür ein Jahr, alle Sprachen', '12', 'Stk.', '15']
	]],
	['Druck', [
		['Katalog drucken\nPapier 135 g/m², matt gestrichen\nKlebebindung', '1000', 'Stk.', '1,20'],
		['Umschlag veredeln\nFolie matt, einseitig', '1000', 'Stk.', '0,18'],
		['Plakatbahnen\nzum Aushang im Laden', '7,5', 'm²', '24'],
		['Andruck\nauf Auflagenpapier', '1', 'Set', '95']
	]],
	['Versand', [
		['Verpacken\nin Kartons zu 50 Stück', '3', 'Std.', '42'],
		['Anfahrt\nzum Lager und zurück', '64', 'km', '0,60'],
		['Lagerung\nbis zum Abruf', '2', 'Monate', '30']
	]]
];

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	const size = page.viewportSize()!;
	const full = await page.evaluate(() => document.documentElement.scrollHeight);
	if (full > size.height) await page.setViewportSize({ width: size.width, height: full });
	await page.waitForTimeout(800); // the PDF viewer of the browser draws after the page
	await page.screenshot({ path: `${shotDir}/echt-texte-${name}.png`, animations: 'disabled' });
	await page.setViewportSize(size);
}
async function pdf(page: Page, link: Locator, name: string) {
	await expect(link).toBeVisible({ timeout: 90_000 });
	const response = await page.context().request.get((await link.getAttribute('href'))!);
	expect(response.status()).toBe(200);
	const body = await response.body();
	expect(body.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) writeFileSync(`${shotDir}/echt-texte-${name}.pdf`, body);
}

test('real backend: texts, headings, units and service month in preview, PDF and XRechnung, standard and imported layout', async ({ browser }) => {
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
	const sender = { 'sender-name': 'Beispiel Druck GmbH', street: 'Musterweg 1', 'postal-code': '12345', city: 'Musterstadt', 'tax-number': '12/345/67890', 'vat-id': 'DE123456789',
		email: 'rechnung@example.org', phone: '+49 30 1234567', iban: 'DE02 1203 0000 0000 2020 51', 'header-text': INTRO, 'footer-text': CLOSING };
	for (const [field, value] of Object.entries(sender)) await page.getByTestId(`sender-${field}`).fill(value);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await shot(page, '0-absender');
	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	for (const [name, viewport, index] of [
		['standard', { width: 1280, height: 900 }, 1],
		['eigenes-layout', { width: 390, height: 844 }, 2]
	] as const) {
		if (index === 2) {
			await page.goto('/invoice/layouts');
			await page.getByTestId('layouts-file').setInputFiles({ name: 'Briefbogen.taxlayout', mimeType: '', buffer: readFileSync(LAYOUT) });
			await expect(page.getByTestId('layout-status')).toContainText('Importiert.', { timeout: 30_000 });
			await page.getByTestId('layout-use').click();
			await expect(page.getByTestId('layout-default')).toContainText('Gilt für neue Rechnungen');
		}
		await page.setViewportSize(viewport);
		await page.goto('/invoice/new?kind=invoice');
		await expect(page.getByTestId('invoice-header-text')).toHaveValue(INTRO);
		await expect(page.getByTestId('invoice-footer-text')).toHaveValue(CLOSING);
		if (index === 1) {
			await page.getByTestId('customer-new-here').click();
			for (const [field, value] of Object.entries({ name: 'Beispiel Verlag GmbH', street: 'Hauptstraße 2', 'postal-code': '54321', city: 'Beispielort', email: 'einkauf@example.org' })) await page.getByTestId(`customer-${field}`).fill(value);
			await page.getByTestId('customer-save').click();
			await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
		} else await chooseCustomer(page, 'Beispiel Verlag GmbH');
		// the empty first line goes once the first heading is there
		let item = 0;
		for (const [g, [heading, rows]] of GROUPS.entries()) {
			await page.getByTestId('invoice-heading-add').click();
			await page.getByTestId('invoice-line-heading').nth(g).fill(heading);
			if (g === 0) await page.getByTestId('invoice-line-remove').first().click();
			for (const [description, quantity, unit, price] of rows) {
				await page.getByTestId('invoice-line-add').click();
				await page.getByTestId('invoice-line-description').nth(item).fill(description);
				await page.getByTestId('invoice-line-quantity').nth(item).fill(quantity);
				await page.getByTestId('invoice-line-unit').nth(item).selectOption(unit);
				await page.getByTestId('invoice-line-price').nth(item++).fill(price);
			}
		}
		await page.getByTestId('invoice-buyer-reference').fill('04011000-1234512345-06');
		// without the date of supply the invoice is not finalized and says so
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-problems')).toContainText('Bitte gib an, wann du geliefert oder geleistet hast');
		await page.getByTestId('invoice-service').getByText('Monat', { exact: true }).click();
		await page.getByTestId('invoice-service-month').selectOption('11');
		await page.getByTestId('invoice-service-year').selectOption(String(year));
		await expect(page.getByTestId('preview-net')).toHaveText(/3\.569,40\s€/);
		await shot(page, `${index}-formular-${name}`);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-detail-meta')).toContainText(`Leistungsdatum: November ${year}`);

		await page.getByTestId('draft-preview-make').click();
		await pdf(page, page.getByTestId('draft-preview-open'), `${index}-vorschau-${name}`);
		await shot(page, `${index}-vorschau-${name}`);

		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung RE-${year}-000${index}`);
		await pdf(page, page.getByTestId('invoice-pdf-view'), `${index}-rechnung-${name}`);
		await shot(page, `${index}-rechnung-${name}`);
		const response = await context.request.get((await page.getByTestId('invoice-xrechnung').getAttribute('href'))!);
		const xml = await response.text();
		for (const part of ['unitCode="HUR"', 'unitCode="MTK"', 'Satz und Bildbearbeitung', 'BillingSpecifiedPeriod', `${year}1101`, `${year}1130`]) expect(xml, part).toContain(part);
		if (xmlDir) writeFileSync(`${xmlDir}/texte-${name}.xml`, xml);
	}
	await context.close();
});
