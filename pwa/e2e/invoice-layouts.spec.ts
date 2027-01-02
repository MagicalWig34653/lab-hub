import AxeBuilder from '@axe-core/playwright';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card AD085754 against the REAL backend and worker: import a layout file, put in a logo, look at the preview, choose the layout for new
// invoices and finalize two invoices (one page, several pages) through the interface. Synthetic data and an invented logo only.
// Runs against the built images: `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (also in the Docker workflow).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const FILE = new URL('../../backend/Tests/Fixtures/invoice-layout/letterhead.taxlayout', import.meta.url);
const VECTOR = new URL('../../backend/Tests/Fixtures/invoice-layout/logo.svg', import.meta.url);
const hasPicture = (pdf: Buffer) => pdf.includes('/Subtype /Image') || pdf.includes('/Subtype/Image');

test.skip(!setupToken || !process.env.E2E_INVOICE_LAYOUTS, 'E2E_SETUP_TOKEN/E2E_INVOICE_LAYOUTS not set: needs a fresh backend with SETUP_TOKEN');
test.use({ actionTimeout: 15_000, channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

/** Light and dark, desktop 1280, tablet 820 and phone 390, each checked for accessibility and overflow. */
async function shots(page: Page, name: string) {
	for (const [suffix, width, height] of [['', 1280, 900], ['-tablet', 820, 1100], ['-handy', 390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode, reducedMotion: 'reduce' });
			const result = await new AxeBuilder({ page }).exclude('iframe').withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
			expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), `${name} ${width}`).toBeLessThanOrEqual(0);
			if (!shotDir) continue;
			await page.mouse.move(0, 0);
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (full > height) await page.setViewportSize({ width, height: full });
			await page.waitForTimeout(800); // the PDF viewer of the browser draws after the page
			await page.screenshot({ path: `${shotDir}/echt-${name}${suffix}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

const LINES: [string, string, string][] = [
	['Plakat A2 für die Sommerausstellung, Entwurf und Druckdaten', '1', '480'],
	['Einladungskarten A6, beidseitig bedruckt', '250', '0,48'],
	['Korrekturschleife nach Absprache', '2', '45']
];
const MANY = Array.from({ length: 14 }, (_, i): [string, string, string] => [`Schild ${i + 1} für den Rundgang`, String((i % 4) + 1), '18,50']);
const DETAILS = ['Drei Entwürfe in zwei Formaten,\nAbstimmung am Bildschirm und auf Papier,\nÜbergabe als druckfertige Dateien.', 'Karton 300 g, matt,\nLieferung frei Haus.', 'Berechnet wird je angefangene Stunde.'];

test('real backend: a layout file with an own logo prints the next invoices', async ({ browser }) => {
	test.setTimeout(600_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
	const page = await context.newPage();
	// an invented logo, drawn by the browser
	await page.setViewportSize({ width: 900, height: 300 });
	await page.setContent('<body style="margin:0;background:#fff"><svg width="900" height="300" viewBox="0 0 900 300"><circle cx="140" cy="150" r="110" fill="#c2410c"/><path d="M85 205 140 75 195 205Z" fill="#fff"/><text x="290" y="180" font-family="Helvetica,Arial,sans-serif" font-size="88" font-weight="700" fill="#1f2937">Atelier Muster</text></svg></body>');
	const logo = await page.screenshot();
	await page.evaluate(() => (document.body.style.background = 'transparent'));
	const clearLogo = await page.screenshot({ omitBackground: true });
	// the same as a one-page PDF with its font inside, as a drawing program writes it
	const pdfLogo = await page.pdf({ width: '900px', height: '300px', printBackground: true, margin: { top: '0', bottom: '0' }, pageRanges: '1' });
	await page.setViewportSize({ width: 1280, height: 900 });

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
	const sender = { 'sender-name': 'Atelier Muster', 'sender-addition': 'Gestaltung und Druck', street: 'Beispielweg 12', 'postal-code': '12345', city: 'Musterstadt', 'tax-number': '12/345/67890',
		email: 'post@muster.example', phone: '0123 456 78 90', mobile: '0170 123 45 67', website: 'www.muster.example', 'bank-name': 'Musterbank', iban: 'DE02 1203 0000 0000 2020 51', 'vat-id': 'DE123456789' };
	for (const [field, value] of Object.entries(sender)) await page.getByTestId(`sender-${field}`).fill(value);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// an order confirmed and invoiced through the interface; the PDF must carry a logo
	const invoice = async (name: string, lines: [string, string, string][], first: boolean, vector = false) => {
		await page.goto('/invoice/new?kind=order_confirmation');
		if (first) {
			await page.getByTestId('customer-new-here').click();
			for (const [field, value] of Object.entries({ name: 'Kulturverein Beispielhausen', street: 'Musterallee 7', 'postal-code': '54321', city: 'Beispielhausen' })) await page.getByTestId(`customer-${field}`).fill(value);
			await page.getByTestId('customer-save').click();
			await expect(page.getByTestId('invoice-contact')).toContainText('Kulturverein Beispielhausen');
		} else await (await import('./choose-customer')).chooseCustomer(page, 'Kulturverein Beispielhausen');
		await page.getByTestId('invoice-delivery-date').fill('2026-12-15'); // printed as date of supply
		await page.getByTestId('invoice-header-text').fill('Guten Tag,\nwir berechnen Ihnen wie folgt:');
		await page.getByTestId('invoice-footer-text').fill('Vielen Dank für den Auftrag und freundliche Grüße');
		for (const [i, [description, quantity, price]] of lines.entries()) {
			if (i > 0) await page.getByTestId('invoice-line-add').click();
			await page.getByTestId('invoice-line-description').nth(i).fill(`${description}\n${DETAILS[i % DETAILS.length]}`);
			await page.getByTestId('invoice-line-unit').nth(i).selectOption('Stk.');
			await page.getByTestId('invoice-line-quantity').nth(i).fill(quantity);
			await page.getByTestId('invoice-line-price').nth(i).fill(price);
		}
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await page.getByTestId('invoice-convert-invoice').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
		await page.getByTestId('invoice-finalize').click();
		const view = page.getByTestId('invoice-pdf-view');
		await expect(view).toBeVisible({ timeout: 90_000 });
		const pdf = await (await context.request.get((await view.getAttribute('href'))!)).body();
		expect(pdf.subarray(0, 5).toString()).toBe('%PDF-');
		expect(hasPicture(pdf), name).toBe(!vector);
		if (shotDir) writeFileSync(`${shotDir}/echt-rechnung-${name}.pdf`, pdf);
	};

	// import, logo, preview
	await page.getByTestId('invoice-nav-layouts').click();
	await expect(page.getByTestId('layout-standard')).toContainText('Gilt für neue Rechnungen');
	await shots(page, 'layouts-leer');
	// card 1EC875E5: a logo on the standard layout, no layout file needed
	await page.getByTestId('layouts-logo').click();
	await expect(page.getByTestId('layout-preview-frame')).toBeVisible({ timeout: 60_000 });
	await shots(page, 'standard-ohne-logo');
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.svg', mimeType: 'image/svg+xml', buffer: Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 100" width="300" height="100"><text x="20" y="60" font-size="36">Atelier Muster</text></svg>') });
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-logo-error')).toContainText('Text im Logo in Pfade umwandeln');
	await shots(page, 'standard-text-abgelehnt');
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: clearLogo });
	await expect(page.getByTestId('layout-logo-image')).toBeVisible();
	await shots(page, 'standard-ausgewaehlt');
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-logo-state')).toContainText('Dein Logo ist eingesetzt.');
	await expect(page.getByTestId('layout-preview-frame')).toBeVisible({ timeout: 60_000 });
	const standardPreview = await (await context.request.get((await page.getByTestId('layout-preview-open').getAttribute('href'))!)).body();
	expect(hasPicture(standardPreview)).toBe(true);
	if (shotDir) writeFileSync(`${shotDir}/echt-standard-vorschau.pdf`, standardPreview);
	await shots(page, 'standard-mit-logo');
	// states of the same page, photographed without changing what is stored
	await page.getByTestId('layout-logo-remove').click();
	await expect(page.getByTestId('layout-logo-state')).toContainText('wird beim Speichern entfernt');
	await shots(page, 'standard-entfernen');
	await page.getByTestId('layout-logo-undo').click();
	const standardApi = '**/api/v1/tenants/*/invoice/layouts/standard';
	let answer = () => {};
	const held = new Promise<void>((resolve) => (answer = resolve));
	await page.route(standardApi, async (route) => { await held; await route.abort(); });
	await page.goto('/invoice/layouts/standard');
	await expect(page.getByTestId('layout-loading')).toBeVisible();
	await shots(page, 'standard-laden');
	answer();
	await expect(page.getByTestId('layout-error')).toBeVisible();
	await shots(page, 'standard-ladefehler');
	await page.unroute(standardApi);
	// someone who may only look: the real workspace, without the right to change master data
	const workspaceApi = /\/api\/v1\/tenants\/[0-9a-fA-F-]+$/;
	await page.route(workspaceApi, async (route) => {
		const response = await route.fetch();
		const body = await response.json();
		await route.fulfill({ response, json: { ...body, permissions: body.permissions.filter((p: string) => p !== 'invoice.master.manage') } });
	});
	await page.reload();
	await expect(page.getByTestId('layout-readonly')).toBeVisible();
	await expect(page.getByTestId('layout-preview-frame')).toBeVisible({ timeout: 60_000 });
	await shots(page, 'standard-nur-ansicht');
	await page.unroute(workspaceApi);
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layout-standard')).toContainText('mit deinem Logo');
	await shots(page, 'layouts-standard-mit-logo');
	await invoice('standard-logo', LINES, true);
	await shots(page, 'rechnung-standard-logo');
	// card E17CDF68: vector logos stay paths in the preview and in the finished invoice
	for (const [kind, type, buffer] of [['svg', 'image/svg+xml', readFileSync(VECTOR)], ['pdf', 'application/pdf', pdfLogo]] as const) {
		await page.goto('/invoice/layouts/standard');
		await expect(page.getByTestId('layout-preview-frame')).toBeVisible({ timeout: 60_000 });
		await page.getByTestId('layout-logo-file').setInputFiles({ name: `atelier-muster.${kind}`, mimeType: type, buffer });
		await expect(page.getByTestId('layout-logo-state')).toContainText('noch nicht gespeichert');
		await shots(page, `vektor-${kind}-ausgewaehlt`);
		await page.getByTestId('layout-save').click();
		await expect(page.getByTestId('layout-logo-state')).toContainText('Dein Logo ist eingesetzt.', { timeout: 60_000 });
		await expect(page.getByTestId('layout-logo-image')).toBeVisible();
		await expect(page.getByTestId('layout-preview-frame')).toBeVisible({ timeout: 60_000 });
		await shots(page, `vektor-${kind}-gespeichert`);
		const shown = await (await context.request.get((await page.getByTestId('layout-preview-open').getAttribute('href'))!)).body();
		expect(hasPicture(shown), kind).toBe(false);
		await invoice(`vektor-${kind}`, LINES, false, true);
		await shots(page, `rechnung-vektor-${kind}`);
	}
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layout-standard')).toContainText('mit deinem Logo');
	await page.getByTestId('layouts-file').setInputFiles({ name: 'Notiz.taxlayout', mimeType: '', buffer: Buffer.from('{}') });
	await expect(page.getByTestId('layouts-import-error')).toContainText('Das ist keine Layoutdatei');
	await shots(page, 'layouts-falsche-datei');
	await page.getByTestId('layouts-file').setInputFiles({ name: 'Briefbogen.taxlayout', mimeType: '', buffer: readFileSync(FILE) });
	await expect(page.getByTestId('layout-status')).toContainText('Importiert.', { timeout: 30_000 });
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: logo });
	await expect(page.getByTestId('layout-logo-image')).toBeVisible();
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-logo-state')).toContainText('Dein Logo ist eingesetzt.');
	await expect(page.getByTestId('layout-preview-open')).toBeVisible({ timeout: 60_000 });
	await expect(page.getByTestId('layout-preview-frame')).toBeVisible();
	const preview = await (await context.request.get((await page.getByTestId('layout-preview-open').getAttribute('href'))!)).body();
	expect(preview.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) writeFileSync(`${shotDir}/echt-vorschau.pdf`, preview);
	await shots(page, 'layout');
	await page.getByTestId('layout-fonts').locator('summary').click();
	await expect(page.getByTestId('layout-font-upload')).toBeVisible();
	await shots(page, 'layout-schriften');
	await page.getByTestId('layout-use').click();
	await expect(page.getByTestId('layout-default')).toContainText('Gilt für neue Rechnungen');
	await page.getByTestId('layout-back').click();
	await expect(page.getByTestId('layout-row')).toContainText('Gilt für neue Rechnungen');
	await shots(page, 'layouts');

	// two invoices in the imported layout: one page, several pages
	await invoice('eine-seite', LINES, false);
	await invoice('mehrere-seiten', MANY, false);
	await context.close();
});
