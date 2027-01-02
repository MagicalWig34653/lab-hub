import AxeBuilder from '@axe-core/playwright';
import { mkdirSync } from 'node:fs';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 841EB776 against the REAL backend and database: documents, customers and articles are sorted and filtered on the server
// over all entries, the selection survives a reload, and `aria-sort` names the order. With E2E_SCREENSHOT_DIR it writes the
// pictures light and dark at 360, 728 and 1440 px. Runs through `E2E_SPEC=e2e/invoice-tables.spec.ts
// scripts/e2e-dms-ocr-failure.sh`. Synthetic data only.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_TABLES, 'E2E_SETUP_TOKEN/E2E_TABLES not set: needs a fresh backend with SETUP_TOKEN');
test.use({ serviceWorkers: 'block' });

const day = (offset: number) => new Date(Date.now() + offset * 86_400_000).toISOString().slice(0, 10);

async function view(page: Page, name: string) {
	const size = page.viewportSize()!;
	for (const [width, height] of [[360, 780], [728, 1000], [1440, 900]] as const) {
		await page.setViewportSize({ width, height });
		for (const colorScheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
			await page.waitForLoadState('networkidle');
			await page.evaluate(() => document.fonts.ready);
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), `${name} ${width}`).toBe(true);
			const { violations } = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`), `${name} ${width}`).toEqual([]);
			if (!shotDir) continue;
			mkdirSync(shotDir, { recursive: true });
			await page.mouse.move(0, 0);
			const open = page.locator('dialog[open]');
			if (await open.count()) await expect(open).toBeInViewport({ ratio: 1 });
			await page.screenshot({ path: `${shotDir}/tabellen-${name}-${width}-${colorScheme}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize(size);
}

test('real backend: documents, customers and articles are sorted and filtered over all entries', async ({ page, context }) => {
	test.setTimeout(300_000);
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
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// ---- the three tables before there is anything in them ----
	for (const [path, testid, name] of [['/invoice', 'invoice-empty', 'belege-leer'], ['/invoice/customers', 'customers-empty', 'kunden-leer'], ['/invoice/items', 'items-empty', 'artikel-leer']]) {
		await page.goto(path);
		await expect(page.getByTestId(testid)).toBeVisible();
		await view(page, name);
	}

	// ---- invented data through the API ----
	const session = await (await context.request.get('/api/v1/auth/session')).json();
	const tenant = `/api/v1/tenants/${session.memberships[0].tenant_id}`;
	const invoice = `${tenant}/invoice`;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const post = async (path: string, data: object, status = 201) => {
		const response = await context.request.post(path, { headers, data });
		expect(response.status(), `${path}: ${await response.text()}`).toBe(status);
		return response.json();
	};
	expect((await context.request.put(`${invoice}/settings`, { headers, data: { sender_name: 'Beispiel Druck GmbH', street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE' } })).status()).toBe(200);
	const { items: types } = await (await context.request.get(`${invoice}/document-types`)).json();
	const type = (kind: string) => types.find((t: { kind: string }) => t.kind === kind).id;

	const names = ['Atelier Sonnenhof', 'Bäckerei Morgenrot', 'Buchhandlung Seitenweise', 'Gärtnerei Lindenblatt', 'Kanzlei Nordwind', 'Praxis am Park', 'Schreinerei Holzwerk', 'Verlag Beispiel'];
	const cities = ['Ulm', 'Bonn', 'Bonn', 'Erfurt', 'Kiel', 'Ulm', 'Bonn', 'Erfurt'];
	const contacts: string[] = [];
	for (const [i, display_name] of names.entries()) {
		const contact = await post(`${tenant}/contacts`, {
			kind: 'organization', display_name, is_customer: true,
			addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: cities[i], country: 'DE' }], emails: [{ email: `post${i + 1}@example.org` }]
		});
		contacts.push(contact.id);
	}
	// 60 documents: more than one load of 50
	for (let i = 0; i < 60; i++) {
		const kind = i % 5 === 0 ? 'quote' : 'invoice';
		const draft = await post(`${invoice}/documents`, {
			document_type_id: type(kind), contact_id: contacts[i % contacts.length], issue_date: day(-90 + i), delivery_date: day(-90 + i),
			...(kind === 'invoice' ? { due_date: day(i % 3 === 0 ? -5 : 14) } : {}), currency: 'EUR',
			lines: [{ kind: 'item', description: 'Katalogdruck', quantity: '1', unit_price: `${100 + i * 7}.00`, tax_rate: '19' }]
		});
		if (i % 4 === 0) continue;
		const done = await post(`${invoice}/documents/${draft.id}/finalize?allow_without_einvoice=true`, {}, 200);
		if (kind === 'invoice' && i % 7 === 0) await post(`${invoice}/documents/${done.id}/payments`, { amount: done.gross_total, paid_on: day(0) });
	}
	const articles = [
		['Lektorat', 'Std.', '75.00', '19'], ['Gestaltung', 'Std.', '85.00', '19'], ['Fachbuch', 'Stk.', '24.90', '7'], ['Broschüre', 'Stk.', '3.40', '7'],
		['Anfahrt', 'km', '0.60', '19'], ['Plakat A1', 'Stk.', '23.80', '19']
	];
	for (const [i, [name, unit, unit_price, tax_rate]] of articles.entries()) {
		await post(`${invoice}/items`, { name, unit, unit_price, tax_rate, sku: `A-${100 + i}`, active: i !== 5 });
	}

	// ---- documents ----
	await page.goto('/invoice');
	const rows = page.getByTestId('invoice-row');
	await expect(rows).toHaveCount(50);
	await expect(page.getByTestId('invoice-shown')).toHaveText('50 von 60 angezeigt');
	await page.getByTestId('sort-total').click();
	await expect(page.getByRole('columnheader', { name: 'Brutto' })).toHaveAttribute('aria-sort', 'descending');
	// 100 + 59 * 7 = 513,00 net: the largest of all 60, not only of the loaded ones
	await expect(rows.first()).toContainText('610,47');
	await view(page, 'belege-sortiert');
	await page.getByTestId('invoice-filter').click();
	const panel = page.getByTestId('invoice-panel');
	await panel.getByTestId('invoice-category-state').click();
	await expect(panel.getByRole('checkbox', { name: /Überfällig/ })).toBeVisible();
	// every state has its everyday word, no message key
	await expect(panel.getByRole('checkbox', { name: /Bezahlt/ })).toBeVisible();
	await expect(panel).not.toContainText('invoice.');
	await view(page, 'belege-filterfenster');
	await panel.getByRole('checkbox', { name: /Überfällig/ }).check();
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('invoice-chips')).toContainText('Überfällig');
	await expect(page.getByTestId('invoice-state').first()).toHaveText('Überfällig');
	const found = await page.getByTestId('invoice-shown').textContent();
	await page.reload();
	await expect(page.getByTestId('invoice-shown')).toHaveText(found!);
	await view(page, 'belege-gefiltert');
	await page.getByTestId('invoice-search').fill('gibt es nicht');
	await expect(page.getByTestId('invoice-no-hit')).toBeVisible();
	await view(page, 'belege-kein-treffer');
	await page.getByTestId('invoice-reset').click();
	await expect(rows).toHaveCount(50);

	// ---- customers ----
	await page.goto('/invoice/customers?sort=open&order=desc');
	await expect(page.getByTestId('customer-row')).toHaveCount(8);
	await page.getByTestId('customers-filter').click();
	await page.getByTestId('customers-panel').getByRole('checkbox', { name: /Bonn 3/ }).check();
	await page.getByTestId('customers-show').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(3);
	await view(page, 'kunden');

	// ---- articles ----
	await page.goto('/invoice/items');
	await page.getByTestId('sort-price').click();
	await expect(page.getByTestId('item-row').first()).toContainText('Anfahrt');
	await page.getByTestId('items-filter').click();
	await page.getByTestId('items-panel').getByRole('checkbox', { name: /Stk\./ }).check();
	await page.getByTestId('items-show').click();
	await expect(page.getByTestId('item-row')).toHaveCount(3);
	await view(page, 'artikel');
});
