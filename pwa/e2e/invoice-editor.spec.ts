import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';
import { chooseCustomer } from './choose-customer';

// WP-F6b against the REAL backend and render worker: create a draft, change a position in the editor, the totals preview (computed by
// the server) updates, save, finalize, then view and download the PDF of the server renderer. Synthetic data only.
// Runs via `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (Docker workflow), or locally against `App serve` + `App worker`.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_EDITOR, 'E2E_SETUP_TOKEN/E2E_INVOICE_EDITOR not set: needs a fresh backend and worker');

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

/** Light and dark at 1280 and 390; the viewport grows to the page height so the sidebar reaches the bottom. */
async function shots(page: Page, name: string) {
	if (!shotDir) return;
	for (const width of [1280, 390]) {
		await page.setViewportSize({ width, height: 844 });
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			await page.waitForLoadState('networkidle');
			await page.mouse.move(0, 0);
			await page.evaluate(() => window.scrollTo(0, 0));
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (full > 844) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/${name}-${width}-${mode}.png`, animations: 'disabled' });
			if (full > 844) await page.setViewportSize({ width, height: 844 });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

// native date fields follow the browser's language, not the context locale: the evidence pictures must read German
test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

test('AK-F6b real backend: draft -> change position -> server totals update -> finalize -> view and download PDF', async ({ browser }) => {
	test.setTimeout(180_000);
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
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const contact = await context.request.post(`/api/v1/tenants/${tenant}/contacts`, {
		headers,
		data: { kind: 'organization', display_name: 'Muster GmbH', is_customer: true, addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] }
	});
	expect(contact.status()).toBe(201);
	const settings = await context.request.put(`/api/v1/tenants/${tenant}/invoice/settings`, {
		headers,
		data: { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE' }
	});
	expect(settings.status()).toBe(200);
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// draft
	await page.goto('/invoice/new?kind=quote');
	await chooseCustomer(page, 'Muster GmbH');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('100');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('119,00');

	// editor: the preview shows the stored totals and follows every change without saving
	await page.getByTestId('invoice-edit').click();
	await expect(page.getByTestId('invoice-editor')).toBeVisible();
	const totals = page.getByTestId('invoice-preview-totals');
	await expect(page.getByTestId('preview-gross')).toContainText('119,00');
	await page.getByTestId('invoice-line-price').fill('200');
	await expect(page.getByTestId('preview-net')).toContainText('200,00');
	await expect(page.getByTestId('preview-gross')).toContainText('238,00');
	await page.getByTestId('invoice-line-add').click();
	await page.getByTestId('invoice-line-description').nth(1).fill('Gestaltung Beispielheft');
	await page.getByTestId('invoice-line-quantity').nth(1).fill('2,5');
	await page.getByTestId('invoice-line-price').nth(1).fill('40');
	await page.getByTestId('invoice-line-tax').nth(1).fill('7');
	await expect(totals).toContainText('USt 7 %');
	await expect(totals).toContainText('USt 19 %');
	await expect(page.getByTestId('preview-net')).toContainText('300,00');
	await expect(page.getByTestId('preview-gross')).toContainText('345,00');
	// an unfinished line says so instead of showing outdated totals
	await page.getByTestId('invoice-line-price').nth(1).fill('');
	await expect(page.getByTestId('invoice-preview-incomplete')).toBeVisible();
	await page.getByTestId('invoice-line-price').nth(1).fill('40');
	await expect(page.getByTestId('preview-gross')).toContainText('345,00');
	await expectNoSeriousA11y(page);
	await shots(page, 'belegeditor');

	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('345,00');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Angebot AN-${year}-0001`);
	await expect(page.getByTestId('invoice-edit')).toHaveCount(0);

	// PDF of the server renderer: response type and file name for viewing and downloading
	const view = page.getByTestId('invoice-pdf-view');
	await expect(view).toBeVisible({ timeout: 60_000 });
	const inline = await context.request.get((await view.getAttribute('href'))!);
	expect(inline.status()).toBe(200);
	expect(inline.headers()['content-type']).toBe('application/pdf');
	expect(inline.headers()['content-disposition']).toBe(`inline; filename="AN-${year}-0001.pdf"`);
	expect((await inline.body()).subarray(0, 5).toString()).toBe('%PDF-');
	await expectNoSeriousA11y(page);
	await shots(page, 'detail-pdf');
	const download = page.getByTestId('invoice-pdf-download');
	const attachment = await context.request.get((await download.getAttribute('href'))!);
	expect(attachment.headers()['content-type']).toBe('application/pdf');
	expect(attachment.headers()['content-disposition']).toBe(`attachment; filename="AN-${year}-0001.pdf"`);
	const [file] = await Promise.all([page.waitForEvent('download'), download.click()]);
	expect(file.suggestedFilename()).toBe(`AN-${year}-0001.pdf`);
	if (shotDir) await file.saveAs(`${shotDir}/AN-${year}-0001.pdf`);
	await context.close();
});
