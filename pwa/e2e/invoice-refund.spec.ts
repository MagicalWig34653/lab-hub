import { mkdirSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { chooseCustomer } from './choose-customer';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 4FFFA48B against the REAL backend and database: delete a draft, a credit note only after a question, the refund on the credit
// note and back again, on desktop and phone, the same through MCP, and what a member may do. Synthetic data only.
// Runs through `E2E_REFUND=1 E2E_SPEC=e2e/invoice-refund.spec.ts scripts/e2e-dms-ocr-failure.sh`.
const setupToken = process.env.E2E_SETUP_TOKEN;
const backend = process.env.E2E_BACKEND_URL ?? 'http://127.0.0.1:8080';
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_REFUND, 'E2E_SETUP_TOKEN/E2E_REFUND not set: needs a fresh backend with SETUP_TOKEN');
// pictures show dates as a German browser does
if (shotDir) test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });

/** Light and dark in the current size; `whole`: the page to its end instead of the visible part; `loading`: a request is held on purpose. */
async function shot(page: Page, name: string, whole = false, loading = false) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	if (!loading) await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	const size = page.viewportSize()!;
	if (whole) await page.setViewportSize({ width: size.width, height: Math.max(size.height, await page.evaluate(() => document.documentElement.scrollHeight)) });
	for (const colorScheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme });
		await page.waitForTimeout(300);
		await page.screenshot({ path: `${shotDir}/rueckzahlung-${name}-${colorScheme === 'light' ? 'hell' : 'dunkel'}.png`, animations: 'disabled' });
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize(size);
}

/** The server does the work, the answer never arrives. */
const loseAnswer = (page: Page, url: string, method: string) =>
	page.route(url, async (route) => {
		if (route.request().method() !== method) return route.fallback();
		await route.fetch();
		await route.abort('connectionreset');
	});

async function fill(page: Page, kind: string, day: string) {
	await page.goto(`/invoice/new?kind=${kind}`);
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-line-description').fill('Katalog, 48 Seiten');
	await page.getByTestId('invoice-line-quantity').fill('10');
	await page.getByTestId('invoice-line-price').fill('100');
	if (kind === 'invoice') await page.getByTestId('invoice-delivery-date').fill(day);
	await expect(page.getByTestId('preview-gross')).toHaveText(/1\.190,00\s€/);
}

test('real backend: delete a draft, credit note after a question, refund and back, interface and MCP', async ({ page, context, browser, request }) => {
	test.setTimeout(420_000);
	const day = new Date().toISOString().slice(0, 10);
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
	await page.goto('/invoice/sender');
	for (const [field, value] of [['sender-name', 'Beispiel Druck GmbH'], ['street', 'Musterweg 1'], ['postal-code', '12345'], ['city', 'Musterstadt'], ['tax-number', '12/345/67890'], ['vat-id', 'DE123456789']] as const)
		await page.getByTestId(`sender-${field}`).fill(value);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5, { timeout: 30_000 });

	const session = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token, Origin: new URL(page.url()).origin };
	expect((await page.request.post(`/api/v1/tenants/${tenant}/contacts`, { headers, data: { kind: 'organization', display_name: 'Beispiel Verlag GmbH', is_customer: true, addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] } })).status()).toBe(201);
	const documents = async () => ((await (await page.request.get(`/api/v1/tenants/${tenant}/invoice/documents`)).json()) as { items: unknown[] }).items.length;

	let invoice = '';
	let note = '';
	for (const [device, viewport] of [['rechner', { width: 1280, height: 900 }], ['tablet', { width: 820, height: 1180 }], ['handy', { width: 390, height: 844 }]] as const) {
		// errors, loading and "nothing to refund" are pictured on desktop and phone
		const states = device !== 'tablet';
		await page.setViewportSize(viewport);
		const before = await documents();
		// a draft is deleted after a question
		await fill(page, 'quote', day);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-delete')).toBeVisible();
		await shot(page, `1-entwurf-${device}`, true);
		await page.getByTestId('invoice-delete').click();
		await shot(page, `2-entwurf-loeschen-${device}`);
		await page.getByTestId('invoice-delete-dialog-cancel').click();
		expect(await documents()).toBe(before + 1);
		await page.getByTestId('invoice-delete').click();
		if (states) {
			await loseAnswer(page, '**/documents/*', 'DELETE');
			await page.getByTestId('invoice-delete-dialog-confirm').click();
			await expect(page.getByTestId('invoice-delete-dialog-error')).toContainText('unklar');
			await shot(page, `12-fehler-loeschen-${device}`);
			await page.unroute('**/documents/*');
		}
		await page.getByTestId('invoice-delete-dialog-confirm').click();
		await expect(page.getByTestId('invoice-draft-deleted')).toBeVisible();
		await shot(page, `3-geloescht-${device}`);
		expect(await documents()).toBe(before);

		// a paid invoice; cancelling the question creates nothing
		await fill(page, 'invoice', day);
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Rechnung RE-/, { timeout: 20_000 });
		await expect(page.getByTestId('invoice-delete')).toHaveCount(0);
		invoice = page.url();
		const number = (await page.getByTestId('invoice-detail-title').innerText()).replace('Rechnung ', '');
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig bezahlt');
		await page.getByTestId('invoice-credit').click();
		await expect(page.getByTestId('invoice-credit-dialog')).toContainText(`Rechnung ${number} gutschreiben?`);
		await shot(page, `4-gutschrift-frage-${device}`);
		await page.getByTestId('invoice-credit-dialog-cancel').click();
		expect(await documents()).toBe(before + 1);
		await page.getByTestId('invoice-credit').click();
		await page.getByTestId('invoice-credit-dialog-confirm').click();
		await expect(page.getByTestId('invoice-credit-hint')).toBeVisible();
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('2');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Gutschrift GS-/, { timeout: 20_000 });
		note = page.url();

		// the refund, and the invoice follows
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^238,00\s€$/);
		await shot(page, `5-guthaben-${device}`);
		await page.getByTestId('invoice-pay-add').click();
		if (states) {
			await page.getByTestId('payment-amount').fill('240');
			await expect(page.getByTestId('payment-effect')).toHaveText(/2,00\s€ mehr als das Guthaben/);
			await expect(page.getByTestId('payment-save')).toBeDisabled();
			await shot(page, `13-zu-hoch-${device}`);
		}
		await page.getByTestId('payment-amount').fill('100');
		await expect(page.getByTestId('payment-effect')).toHaveText(/Danach noch Guthaben: 138,00\s€/);
		await shot(page, `6-rueckzahlung-eintragen-${device}`);
		if (states) {
			await loseAnswer(page, '**/payments', 'POST');
			await page.getByTestId('payment-save').click();
			await expect(page.getByTestId('payment-form').getByTestId('error-banner')).toContainText('Ob die Rückzahlung gebucht wurde, ist unklar.');
			await shot(page, `14-fehler-eintragen-${device}`);
			await page.unroute('**/payments');
		}
		// the same entry again books nothing twice
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);
		await shot(page, `7-teil-zurueckgezahlt-${device}`);
		await page.getByTestId('invoice-credited').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);
		await shot(page, `8-rechnung-guthaben-${device}`);
		await page.getByTestId('invoice-pay-refund').getByRole('link').click();
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig zurückgezahlt');
		await shot(page, `9-vollstaendig-${device}`);
		await page.getByTestId('invoice-pay-take-back').last().click();
		await shot(page, `10-zuruecknehmen-${device}`);
		await page.getByTestId('payment-take-back-confirm').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);
		expect(await documents()).toBe(before + 2);

		if (states) {
			// an unpaid invoice: its credit note has nothing to refund
			await fill(page, 'invoice', day);
			await page.getByTestId('invoice-save-finalize').click();
			await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Rechnung RE-/, { timeout: 20_000 });
			await page.getByTestId('invoice-credit').click();
			await page.getByTestId('invoice-credit-dialog-confirm').click();
			await expect(page.getByTestId('invoice-credit-hint')).toBeVisible();
			await page.getByTestId('invoice-finalize').click();
			await expect(page.getByTestId('invoice-open-amount')).toHaveText('Nichts zurückzuzahlen', { timeout: 20_000 });
			await shot(page, `15-nichts-zurueckzuzahlen-${device}`, true);

			// the same credit note while it is still loading
			const path = `**/invoice/documents/${page.url().split('/').pop()}`;
			let release = () => {};
			const held = new Promise<void>((resolve) => (release = resolve));
			await page.route(path, async (route) => {
				await held;
				await route.continue();
			});
			await page.reload({ waitUntil: 'commit' });
			await expect(page.getByTestId('invoice-detail-loading')).toBeVisible();
			await shot(page, `16-laden-${device}`, false, true);
			release();
			await expect(page.getByTestId('invoice-open-amount')).toHaveText('Nichts zurückzuzahlen');
			await page.unroute(path);
		}
	}

	// the same through MCP
	const created = await page.request.post('/api/v1/auth/api-tokens', {
		headers,
		data: { name: 'Rückzahlung-Prüfung', tenant_id: tenant, scopes: ['invoice.documents.read', 'invoice.documents.write', 'invoice.payments.read', 'invoice.payments.write'] }
	});
	expect(created.status()).toBe(201);
	const { token } = await created.json();
	const call = async (name: string, args: Record<string, unknown>) => {
		const response = await request.post(`${backend}/mcp`, { headers: { Authorization: `Bearer ${token}` }, data: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } } });
		const { result } = await response.json();
		return { failed: result.isError as boolean, value: result.structuredContent };
	};
	const [invoiceId, noteId] = [invoice, note].map((url) => url.split('/').pop()!);
	const count = await documents();
	expect((await call('invoice_convert_document', { document_id: invoiceId, kind: 'credit_note' })).value.error.errors).toEqual([{ field: 'confirmed', code: 'required' }]);
	expect(await documents()).toBe(count);
	const draft = await call('invoice_convert_document', { document_id: invoiceId, kind: 'credit_note', confirmed: true });
	expect(draft.failed).toBe(false);
	expect((await call('invoice_delete_draft', { document_id: draft.value.id })).value).toEqual({ result: 'deleted' });
	expect((await call('invoice_delete_draft', { document_id: invoiceId })).value.error.code).toBe('document_final_immutable');
	expect(await documents()).toBe(count);
	const refunded = await call('invoice_record_payment', { document_id: noteId, amount: '138.00', paid_on: day });
	expect(refunded.value.total_balance).toBe('0.00');
	await page.goto(note);
	await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig zurückgezahlt');
	const last = refunded.value.refunds.at(-1).payment_id;
	expect((await call('invoice_take_back_payment', { document_id: noteId, payment_id: last })).value.total_balance).toBe('-138.00');

	// a member may delete drafts, but refunds are for the owner and the accountant
	const invited = await page.request.post(`/api/v1/tenants/${tenant}/invitations`, { headers, data: { role: 'member' } });
	expect(invited.status()).toBe(201);
	const other = await browser.newContext({ locale: 'de-DE', viewport: { width: 390, height: 844 } });
	const member = await other.newPage();
	await addVirtualAuthenticator(other, member);
	await member.goto(`/invite/${(await invited.json()).token}`);
	await member.getByLabel('Kennung').fill('alex');
	await member.getByLabel('Anzeigename').fill('Alex Muster');
	await member.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(member).toHaveURL(/\/dashboard$/);
	await member.goto(note);
	await expect(member.getByTestId('invoice-pay-who')).toBeVisible();
	await expect(member.getByTestId('invoice-pay-add')).toHaveCount(0);
	await shot(member, '11-mitglied-handy');
	await fill(member, 'quote', day);
	await member.getByTestId('invoice-save').click();
	await member.getByTestId('invoice-delete').click();
	await member.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(member.getByTestId('invoice-draft-deleted')).toBeVisible();
	await other.close();
});
