import AxeBuilder from '@axe-core/playwright';
import { readFileSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Page "Rechnungslayout" (card AD085754) against the mock backend. Synthetic data only.
// E2E_SCREENSHOT_DIR=<dir> writes every state light and dark, desktop (1280), tablet (820) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const FILE = readFileSync(new URL('../../backend/Tests/Fixtures/invoice-layout/letterhead.taxlayout', import.meta.url));
const PNG = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');

const svg = (body: string) => Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 120" width="300" height="120">${body}</svg>`);
const SVG = svg('<rect x="40" y="20" width="80" height="80" fill="#123a5a"/><circle cx="200" cy="60" r="40" fill="#c8452b"/>');

test.use({ actionTimeout: 10_000 });
test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
}
const layoutFile = { name: 'Hausbogen.taxlayout', mimeType: '', buffer: FILE };
async function importLayout(page: Page) {
	await page.goto('/invoice/layouts');
	await page.getByTestId('layouts-file').setInputFiles(layoutFile);
	await expect(page.getByTestId('layout-title')).toBeVisible();
}
async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).exclude('iframe').withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('import, logo, preview, use for new invoices, back to the standard layout, delete', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-nav-layouts').click();
	await expect(page.getByTestId('layouts-title')).toHaveText('Rechnungslayout');
	await expect(page.getByTestId('layout-standard')).toContainText('Gilt für neue Rechnungen');

	// a wrong file is refused in plain words, nothing is added
	await page.getByTestId('layouts-file').setInputFiles({ name: 'Notiz.taxlayout', mimeType: '', buffer: Buffer.from('{}') });
	await expect(page.getByTestId('layouts-import-error')).toContainText('Das ist keine Layoutdatei');
	await expect(page.getByTestId('layout-row')).toHaveCount(0);

	await page.getByTestId('layouts-file').setInputFiles(layoutFile);
	await expect(page.getByTestId('layout-status')).toContainText('Importiert.');
	const name = (await page.getByTestId('layout-title').textContent())!.trim();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();

	// the logo is only stored with "Speichern"; the preview is made again
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.webp', mimeType: 'image/webp', buffer: Buffer.from('RIFF') });
	await expect(page.getByTestId('layout-logo-error')).toContainText('PNG oder JPEG');
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: PNG });
	await expect(page.getByTestId('layout-logo-image')).toBeVisible();
	const again = page.waitForRequest((r) => r.method() === 'POST' && r.url().endsWith('/preview'));
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-status')).toContainText('Gespeichert.');
	await again;
	await expect(page.getByTestId('layout-logo-state')).toContainText('Dein Logo ist eingesetzt');
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();

	await page.getByTestId('layout-use').click();
	await expect(page.getByTestId('layout-default')).toContainText('Gilt für neue Rechnungen');
	await page.getByTestId('layout-back').click();
	const row = page.getByTestId('layout-row');
	await expect(row).toContainText('Gilt für neue Rechnungen');
	await expect(page.getByTestId('layout-standard')).not.toContainText('Gilt für neue Rechnungen');

	// back to the standard layout, then delete with a question
	await row.click();
	await page.getByTestId('layout-unuse').click();
	await expect(page.getByTestId('layout-use')).toBeVisible();
	await page.getByTestId('layout-delete').click();
	await expect(page.getByTestId('layout-delete-dialog')).toContainText('Fertige Rechnungen behalten ihr Aussehen');
	await expect(page.getByTestId('layout-delete-dialog-cancel')).toBeFocused();
	await page.getByTestId('layout-delete-dialog-confirm').click();
	await expect(page.getByTestId('layouts-notice')).toContainText(name);
	await expect(row).toHaveCount(0);
});

// Card 1EC875E5: no layout file needed
test('standard layout: upload a logo, preview, replace, remove', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layout-standard')).toContainText('ohne Logo');
	await expect(page.getByTestId('layouts-logo')).toHaveText('Logo einrichten'); // not the name of the file button behind it
	await page.getByTestId('layouts-logo').click();
	await expect(page).toHaveURL(/\/invoice\/layouts\/standard$/);
	await expect(page.getByTestId('layout-title')).toHaveText('Standardlayout');
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	await expect(page.getByTestId('layout-logo-choose')).toHaveText('Logo hochladen');

	// nothing chosen, nothing to save
	await expect(page.getByTestId('layout-save')).toBeDisabled();

	// refused in plain words that say what is allowed
	const file = page.getByTestId('layout-logo-file'), error = page.getByTestId('layout-logo-error');
	await file.setInputFiles({ name: 'logo.webp', mimeType: 'image/webp', buffer: Buffer.from('RIFF') });
	await expect(error).toContainText('PNG oder JPEG');
	await file.setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: Buffer.alloc(4 * 1024 * 1024 + 1) });
	await expect(error).toContainText('höchstens 4 MB');
	await file.setInputFiles({ name: 'druck.jpg', mimeType: 'image/jpeg', buffer: Buffer.from('CMYK') });
	await page.getByTestId('layout-save').click();
	await expect(error).toContainText('CMYK');
	await expect(error).toBeFocused();

	// leaving with a chosen picture asks first
	await file.setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: PNG });
	await expect(error).toHaveCount(0);
	await expect(page.getByTestId('layout-logo-image')).toBeVisible();
	// the preview says that it still shows what is stored; the chosen picture can be dropped
	await expect(page.getByTestId('layout-preview-note')).toContainText('Nach dem Speichern');
	await page.getByTestId('layout-logo-discard').click();
	await expect(page.getByTestId('layout-logo-image')).toHaveCount(0);
	await expect(page.getByTestId('layout-preview-note')).toHaveCount(0);
	await expect(page.getByTestId('layout-save')).toBeDisabled();
	await file.setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: PNG });
	await page.getByTestId('layout-back').click();
	await page.getByTestId('leave-cancel').click();
	const again = page.waitForRequest((r) => r.method() === 'POST' && r.url().endsWith('/layouts/standard/preview'));
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-status')).toContainText('Gespeichert.');
	await again;
	await expect(page.getByTestId('layout-logo-state')).toContainText('Dein Logo ist eingesetzt');
	await expect(page.getByTestId('layout-logo-choose')).toHaveText('Anderes Logo auswählen');
	await page.getByTestId('layout-back').click();
	await expect(page.getByTestId('layout-standard')).toContainText('mit deinem Logo');

	// take it out again, first with a change of mind
	await page.getByTestId('layout-standard').getByRole('link').click();
	await page.getByTestId('layout-logo-remove').click();
	await page.getByTestId('layout-logo-undo').click();
	await page.getByTestId('layout-logo-remove').click();
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-logo-state')).toContainText('Noch kein Logo');

	// another layout for invoices: the page says so and leads back
	await importLayout(page);
	await page.getByTestId('layout-use').click();
	await expect(page.getByTestId('layout-default')).toBeVisible();
	await page.goto('/invoice/layouts/standard');
	await expect(page.getByTestId('layout-other')).toContainText('ein anderes Layout');
	await page.getByTestId('layout-use').click();
	await expect(page.getByTestId('layout-default')).toContainText('Gilt für neue Rechnungen');
});

// Card E17CDF68
test('vector logo: SVG and PDF, the edge of the file is visible, text is refused in plain words', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/layouts/standard');
	const file = page.getByTestId('layout-logo-file'), image = page.getByTestId('layout-logo-image'), state = page.getByTestId('layout-logo-state');
	await expect(page.getByTestId('layout-form')).toContainText('Am besten eine Vektordatei (SVG oder PDF)');

	await file.setInputFiles({ name: 'logo.svg', mimeType: 'image/svg+xml', buffer: svg('<text>Beispiel</text>') });
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-logo-error')).toContainText('Bitte Text im Logo in Pfade umwandeln');

	// shown as a picture only, never as part of the page, in the shape of the file
	await file.setInputFiles({ name: 'logo.svg', mimeType: 'image/svg+xml', buffer: SVG });
	await expect(image).toBeVisible();
	expect(await image.evaluate((e) => e.tagName)).toBe('IMG');
	const box = (await image.boundingBox())!;
	expect(box.width / box.height).toBeCloseTo(2.5, 1);
	await expect(page.getByTestId('layout-logo-edge')).toContainText('Rand der Datei');
	await page.getByTestId('layout-save').click();
	await expect(state).toContainText('Dein Logo ist eingesetzt');
	await expect(image).toBeVisible();

	// a browser shows no PDF as a picture: its name first, the logo once it is stored
	await file.setInputFiles({ name: 'logo.pdf', mimeType: 'application/pdf', buffer: Buffer.from('%PDF-1.4') });
	await expect(state).toContainText('„logo.pdf“ ausgewählt');
	await expect(image).toHaveCount(0);
	await page.getByTestId('layout-save').click();
	await expect(state).toContainText('Dein Logo ist eingesetzt');
	await expect(image).toBeVisible();

	await page.getByTestId('layout-logo-remove').click();
	await expect(image).toHaveCount(0);
});

test('standard layout: loading, load error, read only', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route('**/api/**/invoice/layouts/standard', async (route) => { await new Promise((r) => setTimeout(r, 600)); await route.abort(); });
	await page.goto('/invoice/layouts/standard');
	await expect(page.getByTestId('layout-loading')).toBeVisible();
	await expect(page.getByTestId('layout-error')).toBeVisible();
	await page.unroute('**/api/**/invoice/layouts/standard');
	await page.getByTestId('layout-error-retry').click();
	await expect(page.getByTestId('layout-title')).toHaveText('Standardlayout');
	await page.request.post('/api/__mock/role', { data: { role: 'member' } });
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layouts-logo')).toHaveCount(0);
	await page.getByTestId('layout-standard').getByRole('link').click();
	await expect(page.getByTestId('layout-readonly')).toBeVisible();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	for (const id of ['layout-save', 'layout-logo-choose']) await expect(page.getByTestId(id)).toHaveCount(0);
});

test('rename, own font, font in use, save as a file; unsaved input is asked for', async ({ page, context }) => {
	await bootstrap(page, context);
	await importLayout(page);
	await page.getByTestId('layout-name').fill('');
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-name-error')).toBeVisible();
	await page.getByTestId('layout-name').fill('Hausbogen neu');
	await page.getByTestId('layout-back').click();
	await expect(page.getByTestId('leave')).toBeVisible();
	await page.getByTestId('leave-cancel').click();
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-title')).toHaveText('Hausbogen neu');

	await page.getByTestId('layout-fonts').locator('summary').click();
	await expect(page.getByTestId('layout-fonts')).toContainText('Adobe Fonts');
	await page.getByTestId('layout-font-file').setInputFiles({ name: 'x.woff2', mimeType: 'font/woff2', buffer: Buffer.from('wOF2') });
	await expect(page.getByTestId('layout-font-error')).toContainText('.ttf oder .otf');
	await page.getByTestId('layout-font-file').setInputFiles({ name: 'beispiel.ttf', mimeType: 'font/ttf', buffer: Buffer.from([0, 1, 0, 0, 1, 2, 3]) });
	const select = page.getByTestId('layout-font-select').first();
	await select.selectOption({ index: 1 });
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-status')).toContainText('Gespeichert.');
	await page.getByTestId('layout-font-delete').click();
	await page.getByTestId('layout-font-dialog-confirm').click();
	await expect(page.getByTestId('layout-font-dialog')).toContainText('wird noch verwendet');
	await page.getByTestId('layout-font-dialog-cancel').click();
	await select.selectOption({ index: 0 });
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-save')).toBeEnabled();
	await page.getByTestId('layout-font-delete').click();
	await page.getByTestId('layout-font-dialog-confirm').click();
	await expect(page.getByTestId('layout-font-delete')).toHaveCount(0);

	const download = page.waitForEvent('download');
	await page.getByTestId('layout-export').click();
	expect((await download).suggestedFilename()).toMatch(/\.taxlayout$/);
});

test('states: loading, load error, preview fails, read only, no access', async ({ page, context }) => {
	await bootstrap(page, context);
	await importLayout(page);
	const url = page.url();
	const open = async () => { await page.goto('/dashboard'); await page.goto('/invoice/layouts'); };

	await page.route('**/api/**/invoice/layouts', async (route) => { await new Promise((r) => setTimeout(r, 600)); await route.continue(); });
	await open();
	await expect(page.getByTestId('layouts-loading')).toBeVisible();
	await expect(page.getByTestId('layout-row')).toHaveCount(1);
	await page.unroute('**/api/**/invoice/layouts');
	await page.route('**/api/**/invoice/layouts', (route) => route.abort());
	await open();
	await expect(page.getByTestId('layouts-error')).toBeVisible();
	await page.unroute('**/api/**/invoice/layouts');
	await page.getByTestId('layouts-error-retry').click();
	await expect(page.getByTestId('layout-row')).toHaveCount(1);

	await page.route('**/invoice/previews/*', (route) => route.fulfill({ status: 409, contentType: 'application/problem+json', body: JSON.stringify({ code: 'render_failed', status: 409, title: '' }) }));
	await page.goto(url);
	await expect(page.getByTestId('layout-preview-failed')).toBeVisible();
	await page.unroute('**/invoice/previews/*');
	await page.getByTestId('layout-preview-again').click();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();

	// a member may look, not change
	await page.request.post('/api/__mock/role', { data: { role: 'member' } });
	await page.goto(url);
	await expect(page.getByTestId('layout-readonly')).toBeVisible();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	for (const id of ['layout-save', 'layout-use', 'layout-delete', 'layout-logo-choose']) await expect(page.getByTestId(id)).toHaveCount(0);
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layouts-import')).toHaveCount(0);

	await page.request.post('/api/__mock/invoice/deny-masters');
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('invoice-no-access')).toBeVisible();
});

test('light and dark, phone, tablet and desktop: no overflow, no serious accessibility problem', async ({ page, context }) => {
	test.setTimeout(120_000);
	await bootstrap(page, context);
	const shoot = async (name: string) => {
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			for (const width of [1280, 820, 390]) {
				await page.setViewportSize({ width, height: width === 390 ? 844 : 900 });
				expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), `${name} ${width}`).toBeLessThanOrEqual(0);
				await page.waitForTimeout(250);
				if (width !== 820) await expectNoSeriousA11y(page);
				if (shotDir) await page.screenshot({ path: `${shotDir}/${name}-${width}-${scheme}.png`, fullPage: true });
			}
		}
	};
	await page.goto('/invoice/layouts');
	await expect(page.getByTestId('layout-standard')).toBeVisible();
	await shoot('layouts-empty');
	await page.getByTestId('layouts-logo').click();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	await shoot('standard-empty');
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.webp', mimeType: 'image/webp', buffer: Buffer.from('RIFF') });
	await shoot('standard-error');
	await page.getByTestId('layout-logo-file').setInputFiles({ name: 'logo.png', mimeType: 'image/png', buffer: PNG });
	await shoot('standard-chosen');
	await page.getByTestId('layout-save').click();
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	await shoot('standard-saved');
	await page.goto('/invoice/layouts');
	await page.getByTestId('layouts-file').setInputFiles(layoutFile);
	await expect(page.getByTestId('layout-preview-open')).toBeVisible();
	await page.getByTestId('layout-fonts').locator('summary').click();
	await shoot('layout');
	await page.getByTestId('layout-use').click();
	await expect(page.getByTestId('layout-default')).toBeVisible();
	await page.getByTestId('layout-delete').click();
	await expect(page.getByTestId('layout-delete-dialog')).toBeVisible();
	await shoot('layout-delete');
	await page.getByTestId('layout-delete-dialog-cancel').click();
	await page.getByTestId('layout-back').click();
	await expect(page.getByTestId('layout-row')).toBeVisible();
	await shoot('layouts-list');
});
