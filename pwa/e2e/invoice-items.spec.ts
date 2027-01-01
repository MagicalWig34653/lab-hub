import { mkdirSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { totalsZip } from './totals-store';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 3FC0EF22 against the REAL backend and database: taken-over articles in the list, create, search, change, delete (and stay
// deleted on another takeover), insert several into a document, the same through MCP, and another company sees none of it.
// Runs through `E2E_SPEC=e2e/invoice-items.spec.ts scripts/e2e-dms-ocr-failure.sh`. Synthetic data only.
const setupToken = process.env.E2E_SETUP_TOKEN;
const backend = process.env.E2E_BACKEND_URL ?? 'http://127.0.0.1:8080';
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_ITEMS, 'E2E_SETUP_TOKEN/E2E_ITEMS not set: needs a fresh backend with SETUP_TOKEN');

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	const size = page.viewportSize()!;
	for (const colorScheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme });
		for (const [device, width, height] of [['handy', 390, 844], ['rechner', 1280, 900]] as const) {
			await page.setViewportSize({ width, height });
			await page.waitForTimeout(400);
			await page.screenshot({ path: `${shotDir}/artikel-echt-${name}-${device}-${colorScheme}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize(size);
}

const totals = {
	name: 'beispiel.totalsdb3.zip',
	mimeType: 'application/zip',
	buffer: totalsZip({
		Client: [{ uniqueID: 'c-1', company: 'Beispiel Verlag GmbH', isClient: 1, nr: 'K-1' }],
		Address: [{ label: 'Rechnung', streetNr: 'Hauptstraße 2', zip: '54321', city: 'Beispielort', country: 'Deutschland', client: 1 }],
		Item: [
			{ uniqueID: 'i-1', title: 'Arbeitsstunde Gestaltung', unit: 'Std.', price: 80, tax: 19 },
			{ uniqueID: 'i-2', title: 'Anfahrt', unit: 'km', price: 0.6, tax: 19 }
		]
	})
};

async function takeOver(page: Page) {
	await page.goto('/invoice/customers');
	await page.getByTestId('customers-take-over').click();
	await page.getByTestId('takeover-file').setInputFiles(totals);
}

test('real backend: articles in the interface and through MCP, one company only', async ({ page, context, browser, request }) => {
	test.setTimeout(240_000);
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
	// a quote needs its document type: the standard set, the way a new company gets it
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// taken-over articles stand in the list
	await takeOver(page);
	await expect(page.getByTestId('takeover-items')).toContainText('2 neu');
	await page.getByTestId('takeover-take').click();
	await expect(page.getByTestId('takeover-done')).toBeVisible();
	await page.goto('/invoice/items');
	await expect(page.getByTestId('item-row')).toHaveCount(2);

	// create, search, change, delete
	await page.getByTestId('item-new').click();
	await page.getByTestId('item-name').fill('Plakat A1');
	await page.getByTestId('item-sku').fill('DR-340');
	await page.getByTestId('item-price').fill('23,80');
	await page.getByTestId('item-price-type').selectOption('gross');
	await page.getByTestId('item-unit').selectOption('Stk.');
	await shot(page, 'neu');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-row')).toHaveCount(3);
	await page.getByTestId('items-search').fill('dr-340');
	await expect(page.getByTestId('item-row')).toHaveCount(1);
	await page.getByTestId('items-search').fill('');
	await expect(page.getByTestId('item-row')).toHaveCount(3);
	await page.getByRole('link', { name: 'Arbeitsstunde Gestaltung bearbeiten' }).click();
	await page.getByTestId('item-price').fill('85');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-row').filter({ hasText: 'Arbeitsstunde' })).toContainText('85,00 €');
	await shot(page, 'liste');
	await page.getByRole('link', { name: 'Anfahrt bearbeiten' }).click();
	await page.getByTestId('item-delete').click();
	await page.getByTestId('item-delete-dialog-confirm').click();
	await expect(page.getByTestId('items-notice')).toHaveText('„Anfahrt“ wurde gelöscht.');
	await expect(page.getByTestId('item-row')).toHaveCount(2);

	// the same file again brings neither the deleted article back nor undoes the change
	await takeOver(page);
	await expect(page.getByTestId('takeover-nothing')).toBeVisible();
	await page.goto('/invoice/items');
	await expect(page.getByTestId('item-row')).toHaveCount(2);
	await expect(page.getByTestId('item-row').filter({ hasText: 'Arbeitsstunde' })).toContainText('85,00 €');

	// insert several into a quote, create a missing one on the way; the server adds up
	await page.goto('/invoice/new?kind=quote');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-item-insert').click();
	await page.getByRole('button', { name: 'Arbeitsstunde Gestaltung einfügen' }).click();
	await page.getByRole('button', { name: 'Plakat A1 einfügen' }).click();
	await page.getByRole('button', { name: 'Plakat A1 einfügen' }).click();
	await expect(page.getByTestId('item-inserted')).toHaveText('„Plakat A1“ eingefügt, jetzt 2× im Beleg.');
	await shot(page, 'einfuegen');
	await page.getByTestId('item-picker-new').click();
	await page.getByTestId('item-name').fill('Lektorat');
	await page.getByTestId('item-price').fill('6,50');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-inserted')).toHaveText('„Lektorat“ eingefügt, jetzt 1× im Beleg.');
	await page.getByRole('button', { name: 'Fertig' }).click();
	await expect(page.getByTestId('invoice-line')).toHaveCount(4);
	await expect(page.getByTestId('invoice-line-price').nth(1)).toHaveValue('20');
	await page.getByTestId('invoice-save').click();
	// 85 + 20 + 20 + 6.50 = 131.50 net, 24.99 tax
	await expect(page.getByTestId('invoice-detail-lines')).toContainText('Lektorat');
	await expect(page.locator('main')).toContainText('156,49 €');
	await shot(page, 'beleg');

	// an article in a document is not deleted by the real database either; it can be taken out of the offer
	await page.goto('/invoice/items');
	await page.getByRole('link', { name: 'Lektorat bearbeiten' }).click();
	await expect(page.getByTestId('item-price')).toHaveValue('6,50');
	await shot(page, 'aendern');
	await page.getByTestId('item-delete').click();
	await page.getByTestId('item-delete-dialog-confirm').click();
	await expect(page.getByTestId('item-inuse')).toContainText('Der Artikel steht in Belegen und bleibt deshalb erhalten.');
	await shot(page, 'loeschen-geht-nicht');
	await page.getByTestId('item-inuse').getByRole('button', { name: 'Nicht mehr anbieten' }).click();
	await expect(page.getByTestId('item-row').filter({ hasText: 'Lektorat' })).toContainText('Wird nicht angeboten');

	// the same through MCP, with a token of this company
	const session = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const tokenResult = await page.request.post('/api/v1/auth/api-tokens', {
		headers: { 'X-CSRF-Token': session.csrf_token, Origin: new URL(page.url()).origin },
		data: { name: 'Artikel-Prüfung', tenant_id: tenant, scopes: ['invoice.items.read', 'invoice.items.write'] }
	});
	expect(tokenResult.status()).toBe(201);
	const { token } = await tokenResult.json();
	const mcp = async (name: string, args: Record<string, unknown> = {}) => {
		const response = await request.post(`${backend}/mcp`, {
			headers: { Authorization: `Bearer ${token}` },
			data: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }
		});
		expect(response.ok()).toBeTruthy();
		const { result } = await response.json();
		expect(result.isError, `${name}: ${JSON.stringify(result.content)}`).toBe(false);
		return result.structuredContent;
	};
	const created = await mcp('invoice_create_item', { name: 'Flyer A5', unit_price: '129.90', tax_rate: '19' });
	await mcp('invoice_update_item', { item_id: created.id, unit_price: '139.90' });
	await page.goto('/invoice/items');
	await expect(page.getByTestId('item-row').filter({ hasText: 'Flyer A5' })).toContainText('139,90 €');
	expect((await mcp('invoice_get_item', { item_id: created.id })).name).toBe('Flyer A5');
	await mcp('invoice_delete_item', { item_id: created.id });
	await page.reload();
	await expect(page.getByTestId('item-row').filter({ hasText: 'Arbeitsstunde' })).toBeVisible();
	await expect(page.getByTestId('item-row').filter({ hasText: 'Flyer A5' })).toHaveCount(0);
	const own = (await mcp('invoice_list_items')).items as { id: string; name: string }[];
	expect(own.map((item) => item.name).sort()).toEqual(['Arbeitsstunde Gestaltung', 'Lektorat', 'Plakat A1']);

	// another company sees none of it, neither in the interface nor when asking the server for the first one
	await page.goto('/settings/companies');
	await page.getByTestId('company-name').fill('Gärtnerei Birke');
	await page.getByTestId('company-create').click();
	await expect(page.getByTestId('company-created')).toContainText('Gärtnerei Birke ist angelegt');
	await page.getByTestId('company-invite-owner').click();
	await page.getByTestId('invite-create').click();
	const link = await page.getByTestId('invite-link').innerText();
	const other = await browser.newContext({ locale: 'de-DE' });
	const guest = await other.newPage();
	await addVirtualAuthenticator(other, guest);
	await guest.goto(link);
	await guest.getByLabel('Kennung').fill('alex');
	await guest.getByLabel('Anzeigename').fill('Alex Muster');
	await guest.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(guest).toHaveURL(/\/dashboard$/);
	await guest.goto('/settings/modules');
	await guest.getByTestId('module-toggle-invoice').click();
	await expect(guest.getByTestId('nav-invoice')).toBeVisible();
	await guest.goto('/invoice/items');
	await expect(guest.getByTestId('items-empty')).toBeVisible();
	await shot(guest, 'andere-firma');
	expect((await guest.request.get(`/api/v1/tenants/${tenant}/invoice/items`)).status()).toBe(404);
	expect((await guest.request.get(`/api/v1/tenants/${tenant}/invoice/items/${own[0].id}`)).status()).toBe(404);
	await other.close();
});
