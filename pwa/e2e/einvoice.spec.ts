import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, openSync } from 'node:fs';
import { textPdf } from './scan-pdf';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 72A50AE1: a person uploads the electronic invoice of a supplier and reads it in the hub. Real backend, real Postgres, real worker (pdfdetach).
// All companies and numbers are made up. Run with E2E_SPEC=e2e/einvoice.spec.ts scripts/e2e-dms-ocr-failure.sh; pictures go to E2E_SCREENSHOT_DIR when set.
const setupToken = process.env.E2E_SETUP_TOKEN;
const appBin = process.env.E2E_APP_BIN;
test.skip(!setupToken || !process.env.E2E_DMS_FAILURE || !appBin, 'use scripts/e2e-dms-ocr-failure.sh');

let worker: ChildProcess | undefined;
test.afterAll(() => void worker?.kill('SIGTERM'));

const LINES: [string, string, string, string][] = [
	['Druckerpapier A4, 80 g, 500 Blatt', '20', '4.90', '98.00'],
	['Toner schwarz für Laserdrucker', '2', '64.50', '129.00'],
	['Ordner breit, blau', '12', '2.75', '33.00']
];

/** XRechnung (UBL) of an invented office supplier. */
function invoice(): Buffer {
	const delivery = textPdf(['Lieferschein LS-2026-1187', 'Nordlicht Bürobedarf GmbH', 'Geliefert am 02.11.2026']).toString('base64');
	const party = (name: string, street: string, zip: string, city: string, extra = '') =>
		`<cac:Party><cac:PostalAddress><cbc:StreetName>${street}</cbc:StreetName><cbc:CityName>${city}</cbc:CityName><cbc:PostalZone>${zip}</cbc:PostalZone><cac:Country><cbc:IdentificationCode>DE</cbc:IdentificationCode></cac:Country></cac:PostalAddress>${extra}<cac:PartyLegalEntity><cbc:RegistrationName>${name}</cbc:RegistrationName></cac:PartyLegalEntity></cac:Party>`;
	const scheme = '<cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme>';
	return Buffer.from(`<?xml version="1.0" encoding="UTF-8"?>
<ubl:Invoice xmlns:ubl="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
<cbc:CustomizationID>urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0</cbc:CustomizationID>
<cbc:ID>NB-2026-0417</cbc:ID><cbc:IssueDate>2026-11-03</cbc:IssueDate><cbc:DueDate>2026-12-03</cbc:DueDate><cbc:InvoiceTypeCode>380</cbc:InvoiceTypeCode>
<cbc:Note>Vielen Dank für Ihren Auftrag.</cbc:Note><cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode><cbc:BuyerReference>Einkauf Werkstatt</cbc:BuyerReference>
<cac:OrderReference><cbc:ID>B-2026-88</cbc:ID></cac:OrderReference>
<cac:AdditionalDocumentReference><cbc:ID>LS-2026-1187</cbc:ID><cbc:DocumentDescription>Lieferschein zur Rechnung</cbc:DocumentDescription><cac:Attachment><cbc:EmbeddedDocumentBinaryObject mimeCode="application/pdf" filename="Lieferschein-LS-2026-1187.pdf">${delivery}</cbc:EmbeddedDocumentBinaryObject></cac:Attachment></cac:AdditionalDocumentReference>
<cac:AccountingSupplierParty>${party('Nordlicht Bürobedarf GmbH', 'Hafenstraße 12', '24103', 'Kiel', `<cac:PartyTaxScheme><cbc:CompanyID>DE123456789</cbc:CompanyID>${scheme}</cac:PartyTaxScheme>`)}</cac:AccountingSupplierParty>
<cac:AccountingCustomerParty>${party('Werkstatt Lindenhof UG', 'Lindenweg 3', '24114', 'Kiel')}</cac:AccountingCustomerParty>
<cac:PaymentMeans><cbc:PaymentMeansCode>58</cbc:PaymentMeansCode><cbc:PaymentID>NB-2026-0417</cbc:PaymentID><cac:PayeeFinancialAccount><cbc:ID>DE02120300000000202051</cbc:ID><cbc:Name>Nordlicht Bürobedarf GmbH</cbc:Name></cac:PayeeFinancialAccount></cac:PaymentMeans>
<cac:PaymentTerms><cbc:Note>Zahlbar innerhalb von 30 Tagen ohne Abzug.</cbc:Note></cac:PaymentTerms>
<cac:TaxTotal><cbc:TaxAmount currencyID="EUR">49.40</cbc:TaxAmount><cac:TaxSubtotal><cbc:TaxableAmount currencyID="EUR">260.00</cbc:TaxableAmount><cbc:TaxAmount currencyID="EUR">49.40</cbc:TaxAmount><cac:TaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>19</cbc:Percent>${scheme}</cac:TaxCategory></cac:TaxSubtotal></cac:TaxTotal>
<cac:LegalMonetaryTotal><cbc:LineExtensionAmount currencyID="EUR">260.00</cbc:LineExtensionAmount><cbc:TaxExclusiveAmount currencyID="EUR">260.00</cbc:TaxExclusiveAmount><cbc:TaxInclusiveAmount currencyID="EUR">309.40</cbc:TaxInclusiveAmount><cbc:PayableAmount currencyID="EUR">309.40</cbc:PayableAmount></cac:LegalMonetaryTotal>
${LINES.map(([name, count, price, net], i) => `<cac:InvoiceLine><cbc:ID>${i + 1}</cbc:ID><cbc:InvoicedQuantity unitCode="H87">${count}</cbc:InvoicedQuantity><cbc:LineExtensionAmount currencyID="EUR">${net}</cbc:LineExtensionAmount><cac:Item><cbc:Name>${name}</cbc:Name><cac:ClassifiedTaxCategory><cbc:ID>S</cbc:ID><cbc:Percent>19</cbc:Percent>${scheme}</cac:ClassifiedTaxCategory></cac:Item><cac:Price><cbc:PriceAmount currencyID="EUR">${price}</cbc:PriceAmount></cac:Price></cac:InvoiceLine>`).join('\n')}
</ubl:Invoice>
`);
}

async function shots(page: Page, name: string, target = 'dms-einvoice') {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [width, height] of [[1280, 900], [820, 1180], [390, 844]] as const) {
		for (const scheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' });
			await page.getByTestId(target).first().waitFor();
			await page.evaluate(() => window.scrollTo(0, 0)); // the sticky header would cover the middle of a full-page picture
			await page.waitForTimeout(600); // theme and layout transitions are over
			await page.screenshot({ path: `${dir}/${name}-${width}-${scheme}.png`, fullPage: true });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

async function expectAccessible(page: Page) {
	const result = await new AxeBuilder({ page }).include('[data-testid=dms-einvoice]').withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('a person uploads e-invoices of a supplier and reads them in the hub', async ({ browser }) => {
	test.setTimeout(240_000);
	const context = await browser.newContext({ locale: 'de-DE' });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Owner Test');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	// XRechnung: no worker is running, the invoice is readable right after the upload.
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'XRechnung-NB-2026-0417.xml', mimeType: 'application/xml', buffer: invoice() });
	await expect(page.getByTestId('dms-upload-done')).toBeVisible({ timeout: 30_000 });
	await page.getByTestId('dms-upload-done').getByRole('link', { name: 'Öffnen' }).click();
	const view = page.getByTestId('dms-einvoice');
	await expect(view.getByTestId('dms-einvoice-payable')).toHaveText(/309,40\s€/);
	await expect(view.getByTestId('dms-einvoice-head')).toContainText('NB-2026-0417');
	await expect(view.getByTestId('dms-einvoice-head')).toContainText('03.12.2026');
	await expect(view.getByTestId('dms-einvoice-seller')).toContainText('Nordlicht Bürobedarf GmbH');
	await expect(view.getByTestId('dms-einvoice-line')).toHaveCount(3);
	await expect(view.getByTestId('dms-einvoice-line').first()).toContainText(/20 Stück zu je 4,90\s€/);
	await expect(view.getByTestId('dms-einvoice-payment')).toContainText('DE02 1203 0000 0000 2020 51');
	await expect(page.locator('[data-testid=dms-fact][data-type=iban]')).toContainText('Steht so in der E-Rechnung');
	await expect(page.getByTestId('dms-preview')).toHaveCount(0);
	await expect(page.getByText('aus dem Text:')).toHaveCount(0);
	await expectAccessible(page);

	// While it loads, and when the server cannot answer: the page says so and offers another try.
	let answer: () => void = () => {};
	const held = new Promise<void>((done) => (answer = done));
	await page.route('**/e-invoice', async (route) => {
		await held;
		await route.fulfill({ status: 503, contentType: 'application/problem+json', body: JSON.stringify({ type: 'about:blank', title: 'x', status: 503, code: 'storage_unavailable' }) });
	});
	await page.reload();
	await expect(view.getByTestId('dms-einvoice-loading')).toBeVisible();
	await shots(page, 'loading');
	answer();
	await expect(view.getByTestId('dms-einvoice-error')).toBeVisible();
	await shots(page, 'error');
	await page.unroute('**/e-invoice');
	await view.getByRole('button', { name: 'Erneut versuchen' }).click();
	await expect(view.getByTestId('dms-einvoice-payable')).toBeVisible();

	// The original comes back byte for byte; the embedded delivery note as the PDF it is.
	const original = await page.request.get((await page.getByTestId('dms-download').getAttribute('href'))!);
	expect((await original.body()).equals(invoice())).toBe(true);
	const note = await page.request.get((await view.getByRole('link', { name: 'Lieferschein-LS-2026-1187.pdf öffnen' }).getAttribute('href'))!);
	expect(note.headers()['content-type']).toBe('application/pdf');
	expect((await note.body()).subarray(0, 5).toString()).toBe('%PDF-');
	await shots(page, 'xrechnung');

	// Something else in XML: the message says what it is.
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'Bestellung.xml', mimeType: 'application/xml', buffer: Buffer.from('<Order xmlns="urn:oasis:names:specification:ubl:schema:xsd:Order-2"/>') });
	await expect(page.getByTestId('dms-upload-error')).toHaveText('Diese XML-Datei ist keine Rechnung. Erkannt: Bestellung.');
	await shots(page, 'not-an-invoice', 'dms-upload');

	// ZUGFeRD: the page of the PDF names another amount than the embedded data.
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.ocr', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', openSync(process.env.E2E_WORKER_LOG ?? '/dev/null', 'a'), 'ignore'] });
	const pdf = textPdf(['Nordlicht Bürobedarf GmbH', 'Hafenstraße 12, 24103 Kiel', '', 'Rechnung Nr. NB-2026-0417', 'Rechnungsdatum: 03.11.2026', 'Fällig am 03.12.2026', '', 'Gesamtbetrag: 390,40 EUR', 'IBAN: DE02 1203 0000 0000 2020 51'], { name: 'factur-x.xml', data: invoice() });
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'Rechnung-NB-2026-0417.pdf', mimeType: 'application/pdf', buffer: pdf });
	await expect(page.getByTestId('dms-upload-done')).toBeVisible({ timeout: 90_000 });
	await page.getByTestId('dms-upload-done').getByRole('link', { name: 'Öffnen' }).click();
	await expect(page.getByTestId('dms-preview-pdf')).toBeVisible();
	const difference = view.getByTestId('dms-einvoice-difference');
	await expect(difference).toHaveCount(1);
	await expect(difference).toContainText(/309,40\s€/);
	await expect(difference).toContainText(/390,40\s€/);
	await expect(page.locator('[data-testid=dms-fact][data-type=amount_gross] [data-testid=dms-fact-value]')).toHaveText(/309,40\s€/);
	const kept = await page.request.get((await page.getByTestId('dms-download').getAttribute('href'))!);
	expect((await kept.body()).equals(pdf)).toBe(true);
	await expectAccessible(page);
	await shots(page, 'zugferd-difference');
});
