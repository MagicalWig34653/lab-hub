import { execFileSync } from 'node:child_process';
import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { textPdf } from './scan-pdf';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 0CED3CEF against the REAL backend and worker: a fresh tenant reaches a finalized invoice with number and PDF through the
// interface alone. Customer and sender data are typed in like a person does; nothing is created through the API. Synthetic data only.
// Runs against the built images: `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (also in the Docker workflow).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_INVOICE_CUSTOMERS, 'E2E_SETUP_TOKEN/E2E_INVOICE_CUSTOMERS not set: needs a fresh backend with SETUP_TOKEN');
test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

/** Light and dark, desktop 1280 and phone 390, each checked for accessibility. */
async function shots(page: Page, name: string, overlay = false) {
	for (const [suffix, width, height] of [['', 1280, 900], ['-handy', 390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			// no colour transition while the contrast is measured
			await page.emulateMedia({ colorScheme: mode, reducedMotion: 'reduce' });
			await page.waitForLoadState('networkidle');
			const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
			if (!shotDir) continue;
			await page.mouse.move(0, 0);
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (!overlay && full > height) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/echt-${name}${suffix}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

/** Saves while the first answer gets lost: the server stores, the page says it is unclear, saving again goes on without a second entry. */
async function losingFirstAnswer(page: Page, glob: string, button: string) {
	await page.route(glob, async (route) => {
		if (route.request().method() !== 'POST') return route.fallback();
		expect((await route.fetch()).status()).toBe(201);
		await route.abort('connectionreset');
	});
	await page.getByTestId(button).click();
	await expect(page.getByTestId('error-banner').last()).toContainText('Ob gespeichert wurde, ist unklar.');
	await page.unroute(glob);
	await page.getByTestId(button).click();
}

test('real backend: sender data and customer through the interface, then an invoice with number and PDF', async ({ browser }) => {
	test.setTimeout(240_000);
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
	await page.getByTestId('nav-invoice').click();

	// sender data once, still without the tax number
	await page.getByTestId('invoice-nav-sender').click();
	await page.getByTestId('sender-sender-name').fill('Beispiel Druck GmbH');
	await page.getByTestId('sender-street').fill('Musterweg 1');
	await page.getByTestId('sender-postal-code').fill('12345');
	await page.getByTestId('sender-city').fill('Musterstadt');
	await page.getByTestId('sender-email').fill('post@example.org');
	await page.getByTestId('sender-iban').fill('DE02 1203 0000 0000 2020 51');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await expect(page.getByTestId('sender-gaps')).toContainText('Steuernummer oder USt-IdNr.');
	await shots(page, 'absenderdaten');

	await page.getByTestId('invoice-nav-masters').click();
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	// the first customer is created from the order, the order stays open
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-new-order_confirmation').click();
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-delivery-date').fill(`${year}-12-15`);
	await page.getByTestId('customer-new-here').click();
	await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.getByTestId('customer-street').fill('Hauptstraße 2');
	await page.getByTestId('customer-postal-code').fill('54321');
	await page.getByTestId('customer-city').fill('Beispielort');
	await page.getByTestId('customer-email').fill('einkauf@example.org');
	await losingFirstAnswer(page, '**/contacts', 'customer-save');
	await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
	await losingFirstAnswer(page, '**/invoice/documents', 'invoice-save');
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	for (const list of ['contacts', 'invoice/documents']) {
		const { items } = (await (await context.request.get(`/api/v1/tenants/${session.memberships[0].tenant_id}/${list}`)).json()) as { items: unknown[] };
		expect(items, `one entry in ${list}`).toHaveLength(1);
	}
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toContainText(`-${year}-0001`);

	// the invoice names the missing tax number before it is final
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-gap-tax')).toBeVisible();
	await expect(page.getByTestId('invoice-gap-address')).toHaveCount(0);
	await expect(page.getByTestId('invoice-gap-customer')).toHaveCount(0);
	await shots(page, 'rechnung-luecke', true);
	await page.getByTestId('invoice-gap-tax').getByRole('button').click();
	await page.getByTestId('sender-tax-number').fill('12/345/67890');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('invoice-gap-done')).toBeVisible();
	await page.getByTestId('invoice-gaps-cancel').click();

	// EE2A0E7B: with an otherwise complete draft and no buyer reference, the PDF would still lack an e-invoice.
	const dialog = page.getByTestId('invoice-gaps');
	const finalize = page.getByTestId('invoice-finalize');
	await finalize.click();
	await expect(dialog).toBeVisible();
	await expect(dialog).toContainText('Ohne E-Rechnung abschließen?');
	await expect(dialog).toContainText('In deinen Absenderdaten fehlt die USt-IdNr.');
	await shots(page, 'erechnung-warnung', true);
	await dialog.getByTestId('invoice-gaps-cancel').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(finalize).toBeVisible();
	await finalize.click();
	await dialog.getByRole('button', { name: 'USt-IdNr. eintragen' }).click();
	await expect(page.getByTestId('sender-vat-id')).toBeFocused();
	await page.getByTestId('sender-vat-id').fill('DE123456789');
	await page.getByTestId('sender-save').click();
	await expect(dialog).toBeHidden();
	await finalize.click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung RE-${year}-0001`);
	await expect(dialog).toBeHidden();
	await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Im PDF steckt die E-Rechnung schon drin', { timeout: 60_000 });
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Beispiel Verlag GmbH');
	const view = page.getByTestId('invoice-pdf-view');
	await expect(view).toBeVisible({ timeout: 60_000 });
	const pdf = await context.request.get((await view.getAttribute('href'))!);
	expect(pdf.headers()['content-type']).toBe('application/pdf');
	const bytes = await pdf.body();
	expect(bytes.subarray(0, 5).toString()).toBe('%PDF-');
	if (shotDir) (await import('node:fs')).writeFileSync(`${shotDir}/echt-rechnung.pdf`, bytes);
	await shots(page, 'rechnung-fertig');

	// the customer stands in the list with place and e-mail, and can be found and chosen again
	await page.getByTestId('invoice-nav-customers').click();
	await page.getByTestId('customers-search').fill('verlag');
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await expect(page.getByTestId('customer-row')).toContainText('Beispielort');
	await expect(page.getByTestId('customer-row')).toContainText('einkauf@example.org');
	await shots(page, 'kunden');
	await page.goto('/invoice/new?kind=quote');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');

	// Card 4251CA76: a customer deleted for good is found nowhere any more: not in the interface, not over MCP, not in the database
	const database = process.env.E2E_INVOICE_DB_CONTAINER;
	expect(database, 'Set E2E_INVOICE_DB_CONTAINER to the disposable PostgreSQL container').toBeTruthy();
	const dump = () => execFileSync('docker', ['exec', database!, 'pg_dump', '-U', 'labhub', '-d', 'labhub', '--data-only'], { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] });
	const send = (path: string, body: unknown, token?: string) =>
		page.evaluate(async ([url, json, csrf, bearer]) => {
			const headers: Record<string, string> = { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream' };
			if (bearer) headers.Authorization = `Bearer ${bearer}`;
			else headers['X-CSRF-Token'] = csrf!;
			const answer = await fetch(url!, { method: 'POST', headers, body: json });
			return { status: answer.status, body: await answer.json() };
		}, [path, JSON.stringify(body), session.csrf_token, token] as const);
	const tenant = session.memberships[0].tenant_id;
	const created = await send('/api/v1/auth/api-tokens', { name: 'Assistent', scopes: ['invoice.customers.read', 'invoice.customers.write', 'dms.read'], tenant_id: tenant });
	expect(created.status, JSON.stringify(created.body)).toBe(201);
	const mcp = async (name: string, args: unknown) => {
		const answer = await send('/mcp', { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }, created.body.token);
		expect(answer.status).toBe(200);
		return answer.body.result as { isError: boolean; structuredContent: Record<string, unknown> };
	};
	await page.goto('/invoice/customers/new');
	for (const [field, value] of Object.entries({ name: 'Zaunhof GmbH', street: 'Zaunhofweg 7', 'postal-code': '54321', city: 'Zaunhofen', email: 'zaunhof@example.org', 'vat-id': 'DE987654321', note: 'Zaunhof ruft gern an' })) {
		await page.getByTestId(`customer-${field}`).fill(value);
	}
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(2);
	const id = (await mcp('invoice_list_customers', { query: 'Zaunhof' })).structuredContent.items as { id: string }[];
	expect(id).toHaveLength(1);
	// an entry merged into this customer goes with it
	const twin = await send(`/api/v1/tenants/${tenant}/contacts`, { kind: 'organization', display_name: 'Altbach OHG', is_customer: true, bank_accounts: [{ iban: 'DE89370400440532013000' }] });
	expect((await send(`/api/v1/tenants/${tenant}/contacts/${id[0].id}/merge`, { source_id: twin.body.id })).status).toBe(200);
	for (const text of ['Zaunhof', 'DE987654321', 'Altbach', 'DE89370400440532013000']) expect(dump().includes(text), `${text} is stored before`).toBe(true);

	// a document with the VAT ID of this customer: the hub suggests filing it there and says why
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
	// a rule that asks for this customer as correspondent names them in the reason of what it suggests
	const tag = await send(`/api/v1/tenants/${tenant}/dms/tags`, { name: 'Werkstatt' });
	expect(tag.status, JSON.stringify(tag.body)).toBe(201);
	const rule = await send(`/api/v1/tenants/${tenant}/dms/rules`, { name: 'Werkstattpost', conditions: { conditions: [{ type: 'correspondent_is', value: id[0].id }] }, actions: { tag_ids: [tag.body.id] }, mode: 'suggest', priority: 0 });
	expect(rule.status, JSON.stringify(rule.body)).toBe(201);
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'lieferschein.pdf', mimeType: 'application/pdf', buffer: textPdf(['Lieferschein Musterware', 'USt-IdNr. DE 987 654 321']) });
	const inbox = async () => JSON.stringify((await mcp('dms_list_suggestions', {})).structuredContent);
	await expect.poll(inbox, { timeout: 60_000 }).toContain('DE987654321');
	await page.goto('/dms/review');
	await expect(page.getByTestId('review-list')).toContainText('DE987654321');
	await expect(page.getByTestId('review-list')).toContainText('Regel „Werkstattpost“, Treffer „Zaunhof GmbH“');
	await shots(page, 'kunde-vorschlag-vorher');

	await page.goto('/invoice/customers');
	await page.getByTestId('customer-row').filter({ hasText: 'Zaunhof' }).getByTestId('customer-edit').click();
	await page.getByTestId('customer-delete').click();
	await expect(page.getByTestId('customer-delete-dialog')).toContainText('Alle Angaben zu diesem Kunden werden entfernt.');
	await shots(page, 'kunde-loeschen', true);
	// the server deletes, its answer gets lost: the dialog says that it is unclear, the second try ends like the first one should have
	await page.route('**/contacts/*', async (route) => {
		if (route.request().method() !== 'DELETE') return route.fallback();
		expect((await route.fetch()).ok()).toBe(true);
		await route.abort('connectionreset');
	});
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customer-delete-dialog')).toContainText('Ob Zaunhof GmbH gelöscht wurde, ist unklar.');
	await shots(page, 'kunde-loeschen-unklar', true);
	await page.unroute('**/contacts/*');
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customers-notice')).toHaveText('Zaunhof GmbH ist gelöscht.');
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await shots(page, 'kunde-geloescht');
	await page.reload();
	await page.getByTestId('customers-search').fill('Zaunhof');
	await expect(page.getByTestId('customers-no-hit')).toBeVisible();
	await shots(page, 'kunde-nicht-gefunden');
	await page.goto(`/invoice/customers/${id[0].id}`);
	await expect(page.getByTestId('customer-gone')).toBeVisible();
	for (const query of ['Zaunhof', 'Altbach']) {
		for (const other_contacts of [false, true]) expect((await mcp('invoice_list_customers', { query, other_contacts })).structuredContent.items).toEqual([]);
	}
	expect((await mcp('invoice_get_customer', { customer_id: id[0].id })).isError).toBe(true);
	expect(await inbox()).not.toMatch(/DE987654321|contact_match|Zaunhof|Werkstattpost/);
	await page.goto('/dms/review');
	await expect(page.getByTestId('review-title')).toBeVisible();
	await expect(page.getByText(/DE987654321|Zaunhof/)).toHaveCount(0);
	await shots(page, 'kunde-vorschlag-danach');
	// what the document itself says stays with the document
	const left = dump().replace(/^COPY public\.dms_extractions [\s\S]*?^\\\.$/m, '');
	for (const text of [/zaunhof/i, /DE987654321/, /altbach/i, /DE89370400440532013000/]) expect(text.test(left), `${text} is still stored`).toBe(false);
	expect(left).toContain('Gelöschter Kontakt');

	// the finished invoice keeps its customer when that one is deleted as well
	const invoices = `/api/v1/tenants/${tenant}/invoice/documents`;
	const finished = async () => ((await (await context.request.get(invoices)).json()) as { items: { id: string; number?: string }[] }).items.find((x) => x.number === `RE-${year}-0001`)!.id;
	const invoiceId = await finished();
	const recipient = async () => ((await (await context.request.get(`${invoices}/${invoiceId}`)).json()) as { recipient: unknown }).recipient;
	const kept = await recipient();
	await page.goto('/invoice/customers');
	await page.getByTestId('customer-row').getByTestId('customer-edit').click();
	await page.getByTestId('customer-delete').click();
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customers-empty')).toBeVisible();
	expect(await recipient()).toEqual(kept);
	expect(JSON.stringify(kept)).toContain('Beispiel Verlag GmbH');
	await context.close();
});
