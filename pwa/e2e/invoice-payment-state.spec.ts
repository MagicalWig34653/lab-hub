import AxeBuilder from '@axe-core/playwright';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const documents = /\/api\/v1\/tenants\/[^/]+\/invoice\/documents$/;
const day = (offset: number) => new Date(Date.now() + offset * 86_400_000).toISOString().slice(0, 10);

test.skip(!setupToken || !process.env.E2E_INVOICE_PAYMENT_STATE, 'Needs a fresh invoice stack');
test.use({ serviceWorkers: 'block' });

async function checkView(page: Page, name: string) {
	for (const [width, height] of [[1280, 900], [820, 1024], [390, 844]]) {
		await page.setViewportSize({ width, height });
		for (const colorScheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
			if (colorScheme === 'dark') await expect(page.locator('html')).toHaveClass(/\bdark\b/);
			else await expect(page.locator('html')).not.toHaveClass(/\bdark\b/);
			await page.evaluate(() => document.fonts.ready);
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
			const { violations } = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
			if (shotDir) {
				// With a full-page screenshot the fixed phone navigation covers the middle of the list.
				const pageHeight = await page.evaluate(() => document.documentElement.scrollHeight);
				if (pageHeight > height) await page.setViewportSize({ width, height: pageHeight });
				await page.screenshot({ path: `${shotDir}/belegliste-${name}-${width}-${colorScheme}.png`, animations: 'disabled' });
				if (pageHeight > height) await page.setViewportSize({ width, height });
			}
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('AK-F6-FF6C6457: document list shows live payment states, empty, loading and failures', async ({ context, page }) => {
	test.setTimeout(180_000);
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

	await page.goto('/invoice');
	await expect(page.getByTestId('invoice-empty')).toBeVisible();
	await expect(page.getByTestId('invoice-count')).toHaveCount(0);
	await checkView(page, 'leer');

	const session = await (await context.request.get('/api/v1/auth/session')).json();
	const tenant = `/api/v1/tenants/${session.memberships[0].tenant_id}`;
	const invoice = `${tenant}/invoice`;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const settings = await context.request.put(`${invoice}/settings`, {
		headers,
		data: { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE' }
	});
	expect(settings.status()).toBe(200);
	const { items: types } = await (await context.request.get(`${invoice}/document-types`)).json();
	const create = async (path: string, data: object, status = 201) => {
		const response = await context.request.post(path, { headers, data });
		expect(response.status(), path.split('/').at(-1)).toBe(status);
		return response.json();
	};

	const expected = new Map<string, string>();
	for (const [label, customer, due, amount] of [
		['Überfällig', 'Atelier Beispiel', day(-2), '20.00'],
		['Überzahlt', 'Buchhandlung Muster', day(12), '125.00'],
		['Bezahlt', 'Druckerei Beispiel', day(-2), '119.00'],
		['Teilweise bezahlt', 'Kontor Muster', day(12), '45.00'],
		['Offen', 'Verlag Beispiel', day(12), null]
	] as const) {
		const contact = await create(`${tenant}/contacts`, {
			kind: 'organization', display_name: customer, is_customer: true,
			addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }]
		});
		const draft = await create(`${invoice}/documents`, {
			document_type_id: types.find((type: { kind: string }) => type.kind === 'invoice').id, contact_id: contact.id,
			issue_date: day(-20), delivery_date: day(-20), due_date: due, currency: 'EUR',
			lines: [{ kind: 'item', description: 'Katalogdruck', quantity: '1', unit_price: '100.00', tax_rate: '19' }]
		});
		const doc = await create(`${invoice}/documents/${draft.id}/finalize`, {}, 200);
		if (amount) await create(`${invoice}/documents/${doc.id}/payments`, { amount, paid_on: day(0), ...(label === 'Überzahlt' ? { overpayment: true } : {}) });
		expected.set(doc.number, label);
	}

	await page.reload();
	await expect(page.getByTestId('invoice-row')).toHaveCount(5);
	for (const [number, label] of expected) {
		const row = page.getByTestId('invoice-row').filter({ has: page.getByRole('link', { name: number, exact: true }) });
		await expect.soft(row.getByTestId('invoice-state'), number).toHaveText(label, { timeout: 1000 });
	}
	await checkView(page, 'zahlungsstand');

	await page.goto('/invoice?open=overdue');
	await expect(page.getByTestId('invoice-row')).toHaveCount(1);
	await expect.soft(page.getByTestId('invoice-state')).toHaveText('Überfällig', { timeout: 1000 });

	let release!: () => void;
	const held = new Promise<void>((resolve) => { release = resolve; });
	await page.route(documents, async (route) => { await held; await route.continue(); });
	try {
		await page.goto('/invoice');
		await expect(page.getByTestId('invoice-loading')).toBeVisible();
		await expect(page.getByTestId('invoice-count')).toHaveCount(0);
		await checkView(page, 'laden');
	} finally {
		release();
		await page.unrouteAll({ behavior: 'wait' });
	}
	await expect(page.getByTestId('invoice-row')).toHaveCount(5);

	for (const [status, code, message, name] of [
		[500, 'internal_error', 'Interner Serverfehler.', 'ladefehler'],
		[403, 'forbidden', 'Dafür fehlt die Berechtigung.', 'ohne-recht']
	] as const) {
		// Simulate failure or permission loss after the workspace itself has loaded.
		await page.route(documents, (route) => route.fulfill({ status, contentType: 'application/problem+json', json: { status, code, title: code } }));
		await page.reload();
		await expect(page.getByTestId('error-banner')).toContainText(message);
		await expect.soft(page.getByTestId('invoice-count')).toHaveCount(0, { timeout: 1000 });
		await expect.soft(page.getByTestId('invoice-list')).toHaveCount(0, { timeout: 1000 });
		await expect(page.getByTestId('invoice-empty')).toHaveCount(0);
		await checkView(page, name);
		await page.unroute(documents);
		if (status === 500) {
			await page.getByRole('button', { name: 'Erneut versuchen' }).click();
			await expect(page.getByTestId('invoice-row')).toHaveCount(5);
		}
	}
});
