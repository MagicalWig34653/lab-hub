import AxeBuilder from '@axe-core/playwright';
import { readFileSync, writeFileSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card AD085754 against the REAL backend and worker: import a layout file, put in a logo, look at the preview, choose the layout for new
// invoices and finalize two invoices (one page, several pages) through the interface. Synthetic data and an invented logo only.
// What the editor has no field for yet (term of payment, texts, units, descriptions) is added to the draft over the API, as the layout prints it.
// Runs against the built images: `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (also in the Docker workflow).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const FILE = new URL('../../backend/Tests/Fixtures/invoice-layout/letterhead.taxlayout', import.meta.url);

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

/** Adds to the opened draft what the editor cannot enter yet. */
async function completeDraft(page: Page) {
	const { csrf_token, memberships } = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const url = `/api/v1/tenants/${memberships[0].tenant_id}/invoice/documents/${page.url().split('/').pop()}`;
	const draft = (await (await page.request.get(url)).json()) as { rev: number; issue_date: string; lines: Record<string, unknown>[] };
	const lines = draft.lines.map(({ kind, quantity, unit_price, tax_rate, description }, i) => ({ kind, quantity, unit_price, tax_rate, unit: 'Stk.', description: `${description}\n${DETAILS[i % DETAILS.length]}` }));
	const due_date = new Date(Date.parse(draft.issue_date) + 14 * 86_400_000).toISOString().slice(0, 10);
	const data = { due_date, header_text: 'Guten Tag,\nwir berechnen Ihnen wie folgt:', footer_text: 'Vielen Dank für den Auftrag und freundliche Grüße', lines };
	const answer = await page.request.patch(url, { headers: { 'X-CSRF-Token': csrf_token, 'If-Match': String(draft.rev) }, data });
	expect(answer.status(), await answer.text()).toBe(200);
	await page.reload();
}

test('real backend: a layout file with an own logo prints the next invoices', async ({ browser }) => {
	test.setTimeout(300_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
	const page = await context.newPage();
	// an invented logo, drawn by the browser
	await page.setViewportSize({ width: 900, height: 300 });
	await page.setContent('<body style="margin:0;background:#fff"><svg width="900" height="300" viewBox="0 0 900 300"><circle cx="140" cy="150" r="110" fill="#c2410c"/><path d="M85 205 140 75 195 205Z" fill="#fff"/><text x="290" y="180" font-family="Helvetica,Arial,sans-serif" font-size="88" font-weight="700" fill="#1f2937">Atelier Muster</text></svg></body>');
	const logo = await page.screenshot();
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
		email: 'post@muster.example', phone: '0123 456 78 90', mobile: '0170 123 45 67', website: 'www.muster.example', 'bank-name': 'Musterbank', iban: 'DE02 1203 0000 0000 2020 51' };
	for (const [field, value] of Object.entries(sender)) await page.getByTestId(`sender-${field}`).fill(value);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// import, logo, preview
	await page.getByTestId('invoice-nav-layouts').click();
	await expect(page.getByTestId('layout-standard')).toContainText('Gilt für neue Rechnungen');
	await shots(page, 'layouts-leer');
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

	// two invoices through the interface: one page, several pages
	for (const [name, lines, first] of [['eine-seite', LINES, true], ['mehrere-seiten', MANY, false]] as const) {
		await page.goto('/invoice/new?kind=order_confirmation');
		if (first) {
			await page.getByTestId('customer-new-here').click();
			for (const [field, value] of Object.entries({ name: 'Kulturverein Beispielhausen', street: 'Musterallee 7', 'postal-code': '54321', city: 'Beispielhausen' })) await page.getByTestId(`customer-${field}`).fill(value);
			await page.getByTestId('customer-save').click();
			await expect(page.getByTestId('invoice-contact')).toContainText('Kulturverein Beispielhausen');
		} else await (await import('./choose-customer')).chooseCustomer(page, 'Kulturverein Beispielhausen');
		await page.getByTestId('invoice-delivery-date').fill('2026-12-15'); // printed as date of supply
		for (const [i, [description, quantity, price]] of lines.entries()) {
			if (i > 0) await page.getByTestId('invoice-line-add').click();
			await page.getByTestId('invoice-line-description').nth(i).fill(description);
			await page.getByTestId('invoice-line-quantity').nth(i).fill(quantity);
			await page.getByTestId('invoice-line-price').nth(i).fill(price);
		}
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await page.getByTestId('invoice-convert-invoice').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
		await completeDraft(page);
		await page.getByTestId('invoice-finalize').click();
		const view = page.getByTestId('invoice-pdf-view');
		await expect(view).toBeVisible({ timeout: 90_000 });
		const pdf = await (await context.request.get((await view.getAttribute('href'))!)).body();
		expect(pdf.subarray(0, 5).toString()).toBe('%PDF-');
		// the logo is inside, so it is the imported layout and not the standard one
		expect(pdf.includes('/Subtype /Image') || pdf.includes('/Subtype/Image'), name).toBe(true);
		if (shotDir) writeFileSync(`${shotDir}/echt-rechnung-${name}.pdf`, pdf);
	}
	await context.close();
});
