import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 87B0610A (WP-X1) against the REAL backend and worker: somebody finishes an invoice in the interface and finds its PDF in docs as an
// outgoing invoice, with the way back. docs is switched on after the first invoice: that one is caught up. Synthetic data only.
// Runs through `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>`; the worker needs the kinds dms.ocr and dms.thumbnail, too.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_FILING, 'E2E_SETUP_TOKEN/E2E_INVOICE_FILING not set: needs a fresh backend with SETUP_TOKEN');
test.use({ channel: 'chromium', serviceWorkers: 'block', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

/** Desktop and phone, light and dark: nothing sticks out, no serious accessibility finding, one picture each. */
async function checkView(page: Page, name: string) {
	for (const [width, height] of [[1280, 900], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const colorScheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
			if (colorScheme === 'dark') await expect(page.locator('html')).toHaveClass(/\bdark\b/);
			else await expect(page.locator('html')).not.toHaveClass(/\bdark\b/);
			await page.evaluate(() => document.fonts.ready);
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), `${name} ${width}`).toBe(true);
			const { violations } = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).exclude('iframe').analyze();
			expect(violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
			if (!shotDir) continue;
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (full > height) await page.setViewportSize({ width, height: full });
			await page.waitForTimeout(400); // the resized page is painted once more before the picture
			await page.screenshot({ path: `${shotDir}/echt-ablage-${name}-${width}-${colorScheme}.png`, animations: 'disabled' });
			await page.setViewportSize({ width, height });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('real backend: a finished invoice is filed in docs, with the way there and back, and cannot be deleted', async ({ context, page }) => {
	test.setTimeout(300_000);
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);

	const session = await (await context.request.get('/api/v1/auth/session')).json();
	const tenant = `/api/v1/tenants/${session.memberships[0].tenant_id}`;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const send = async (method: 'post' | 'put', path: string, data: object) => {
		const response = await context.request[method](`${tenant}${path}`, { headers, data });
		expect(response.ok(), `${path}: ${response.status()}`).toBe(true);
		return response.json();
	};
	await send('put', '/invoice/settings', { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE', vat_id: 'DE123456789', email: 'rechnung@example.org' });
	const { items: types } = await (await context.request.get(`${tenant}/invoice/document-types`)).json();
	const draft = async (customer: string, description: string) => {
		const contact = await send('post', '/contacts', { kind: 'organization', display_name: customer, is_customer: true, addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] });
		const doc = await send('post', '/invoice/documents', {
			document_type_id: types.find((t: { kind: string }) => t.kind === 'invoice').id, contact_id: contact.id, issue_date: '2026-12-15', delivery_date: '2026-12-15', due_date: '2026-12-29', currency: 'EUR',
			lines: [{ kind: 'item', description, quantity: '2', unit_price: '240.00', tax_rate: '19' }]
		});
		return doc.id as string;
	};
	const finish = async (id: string) => {
		await page.goto(`/invoice/${id}`);
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-pdf-view')).toBeVisible({ timeout: 60_000 });
		return ((await page.getByTestId('invoice-detail-title').textContent()) ?? '').trim();
	};

	// docs is off: finishing works, and nothing points to docs.
	const first = await finish(await draft('Buchhandlung Muster', 'Plakate A2'));
	await expect(page.getByTestId('invoice-filed')).toHaveCount(0);

	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	// docs is on: the way from the invoice to its document appears by itself.
	const invoiceId = await draft('Atelier Beispiel', 'Katalogdruck');
	const second = await finish(invoiceId);
	await expect(page.getByTestId('invoice-filed')).toHaveText('In docs ansehen', { timeout: 30_000 });
	await checkView(page, '1-rechnung');

	await page.getByTestId('invoice-filed').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText(second);
	await expect(page.getByTestId('dms-detail-status')).toHaveText('Archiviert');
	await expect(page.getByTestId('dms-edit-type').locator('option:checked')).toHaveText('Ausgangsrechnung');
	await expect(page.getByTestId('dms-edit-corr').locator('option:checked')).toHaveText('Atelier Beispiel');
	await expect(page.getByTestId('dms-edit-date')).toHaveValue('2026-12-15');
	await expect(page.getByTestId('dms-detail-origin')).toContainText('Aus Rechnungen abgelegt am');
	await expect(page.getByTestId('dms-preview-pdf')).toBeVisible();
	await expect(page.getByTestId('dms-filed-kept')).toBeVisible();
	await expect(page.getByTestId('dms-trash')).toHaveCount(0);
	// the text is read by the worker; then the facts show the amount of the invoice
	await expect(page.getByTestId('dms-processing-status')).toHaveCount(0, { timeout: 60_000 });
	await page.reload();
	await expect(page.getByTestId('dms-detail-title')).toHaveText(second);
	await expect(page.getByText('571,20').first()).toBeVisible();
	await checkView(page, '2-dokument');

	await page.getByTestId('dms-filed-record').click();
	await expect(page).toHaveURL(new RegExp(`/invoice/${invoiceId}$`, 'i'));
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(second);

	// Both are in docs exactly once: the one from before docs was switched on, too.
	await page.goto('/dms');
	await expect(page.getByRole('link', { name: first })).toHaveCount(1);
	await expect(page.getByRole('link', { name: second })).toHaveCount(1);
	const listed = await (await context.request.get(`${tenant}/dms/documents`)).json();
	expect(listed.items.map((d: { title: string }) => d.title).sort()).toEqual([first, second].sort());
	await checkView(page, '3-uebersicht');

	// A credit note is an outgoing invoice as well, but is called a credit note everywhere.
	const note = await send('post', `/invoice/documents/${invoiceId}/credit-note`, { document_type_id: types.find((t: { kind: string }) => t.kind === 'credit_note').id, issue_date: '2026-12-18' });
	const credit = await finish(note.id);
	expect(credit).toMatch(/^Gutschrift /);
	await expect(page.getByTestId('invoice-filed')).toBeVisible({ timeout: 30_000 });
	await page.getByTestId('invoice-filed').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText(credit);
	const creditUrl = page.url();
	await expect(page.getByTestId('dms-processing-status')).toHaveCount(0, { timeout: 60_000 });
	await page.reload();
	await expect(page.getByTestId('dms-detail-title')).toHaveText(credit);
	await expect(page.getByTestId('kind-badge')).toHaveText(['Gutschrift', 'Gutschrift']);
	await expect(page.getByTestId('dms-edit-type').locator('option:checked')).toHaveText('Ausgangsrechnung');
	await expect(page.getByTestId('dms-facts')).toContainText('Angaben aus dem Beleg');
	await expect(page.getByTestId('dms-facts')).toContainText('Belegnummer');
	await expect(page.getByTestId('dms-facts')).not.toContainText(/%|Rechnung|Erkennung/);
	await page.setViewportSize({ width: 390, height: 844 });
	expect((await page.getByTestId('dms-download').boundingBox())!.height).toBeGreaterThanOrEqual(44);
	await checkView(page, '4-gutschrift');

	await page.goto('/dms');
	await page.getByTestId('dms-sort').click();
	await page.getByTestId('dms-column-kind').check();
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('dms-row-kind').filter({ hasText: 'Gutschrift' })).toHaveCount(1);
	await expect(page.getByTestId('dms-row-kind').filter({ hasText: 'rechnung' })).toHaveCount(2);
	await checkView(page, '5-gutschrift-uebersicht');

	// Loading shows the shape of the document; without a connection the page says what to do, and trying again works.
	const source = `**/dms/documents/${creditUrl.split('/').pop()!.split('?')[0]}`;
	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(source, async (route) => {
		await held;
		await route.abort('connectionfailed').catch(() => {});
	});
	await page.goto(creditUrl);
	await expect(page.getByTestId('dms-detail-loading')).toBeVisible();
	await checkView(page, '6-laden');
	release();
	await expect(page.getByTestId('dms-load-hint')).toBeVisible();
	await checkView(page, '7-fehler');
	await page.unroute(source);
	await page.getByTestId('dms-load-retry').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText(credit);
});
