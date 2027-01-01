import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { chooseCustomer } from '../e2e/choose-customer';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Delete a draft, question before a credit note, refund on the credit note (card 4FFFA48B) against the mock backend. Synthetic data only.
test.use({ actionTimeout: 10_000 });
test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

const helper = async (page: Page, path: string, data: unknown = {}) => expect((await page.request.post(`/api/__mock/${path}`, { data })).status()).toBe(204);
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
	await helper(page, 'contacts', { contacts: [{ name: 'Beispiel Verlag GmbH', addresses: [{ street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' }] }], clear: true });
	await helper(page, 'invoice/sender', { vat_id: 'DE123456789', phone: '+49 30 1234567', email: 'rechnung@example.org', iban: 'DE89370400440532013000' });
}
async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}
const noSidewaysScroll = async (page: Page) => expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
const today = () => new Date().toISOString().slice(0, 10);

async function draft(page: Page, kind: string) {
	await page.goto(`/invoice/new?kind=${kind}`);
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-line-description').first().fill('Katalog, 48 Seiten');
	await page.getByTestId('invoice-line-quantity').first().fill('10');
	await page.getByTestId('invoice-line-price').first().fill('100');
	if (kind === 'invoice') await page.getByTestId('invoice-delivery-date').fill(today());
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-edit')).toBeVisible();
}
async function finalInvoice(page: Page) {
	await draft(page, 'invoice');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Rechnung RE-/);
}
async function payAll(page: Page) {
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig bezahlt');
}
async function credit(page: Page) {
	await page.getByTestId('invoice-credit').click();
	await page.getByTestId('invoice-credit-dialog-confirm').click();
	await expect(page.getByTestId('invoice-credit-hint')).toBeVisible();
}
const rows = async (page: Page) => ((await (await page.request.get(await listUrl(page))).json()) as { items: unknown[] }).items.length;
async function listUrl(page: Page) {
	const me = (await (await page.request.get('/api/v1/tenants')).json()) as { items: { id: string }[] };
	return `/api/v1/tenants/${me.items[0].id}/invoice/documents`;
}
/** The server does the work, the answer never arrives. */
const loseAnswer = (page: Page, url: string, method: string) =>
	page.route(url, async (route) => {
		if (route.request().method() !== method) return route.continue();
		await route.fetch();
		await route.abort('connectionreset');
	});

for (const [device, viewport] of [
	['desktop', { width: 1280, height: 900 }],
	['phone', { width: 390, height: 844 }]
] as const) {
	test(`whole way on ${device}: delete a draft, credit note after a question, refund, taken back`, async ({ page, context }) => {
		test.slow();
		await bootstrap(page, context);
		await page.setViewportSize(viewport);

		// the question names the document; cancelling keeps it
		await draft(page, 'quote');
		await page.getByTestId('invoice-delete').click();
		const ask = page.getByTestId('invoice-delete-dialog');
		await expect(ask).toContainText('Diesen Entwurf löschen?');
		await expect(ask).toContainText(/Angebot, Beispiel Verlag GmbH, 1\.190,00\s€/);
		await expect(page.getByTestId('invoice-delete-dialog-cancel')).toBeFocused();
		await expectNoSeriousA11y(page);
		await page.getByTestId('invoice-delete-dialog-cancel').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Angebot');
		await noSidewaysScroll(page);
		await page.getByTestId('invoice-delete').click();
		await page.getByTestId('invoice-delete-dialog-confirm').click();
		await expect(page).toHaveURL(/\/invoice$/);
		await expect(page.getByTestId('invoice-draft-deleted')).toHaveText('Der Entwurf ist gelöscht.');
		await expect(page.getByTestId('invoice-row')).toHaveCount(0);

		// the credit note: the question names the invoice, cancelling creates nothing
		await finalInvoice(page);
		await expect(page.getByTestId('invoice-delete')).toHaveCount(0);
		const invoice = page.url();
		await payAll(page);
		await page.getByTestId('invoice-credit').click();
		await expect(page.getByTestId('invoice-credit-dialog')).toContainText('Rechnung RE-0001 gutschreiben?');
		await expect(page.getByTestId('invoice-credit-dialog')).toContainText(/Beispiel Verlag GmbH, 1\.190,00\s€/);
		await expectNoSeriousA11y(page);
		await page.getByTestId('invoice-credit-dialog-cancel').click();
		await expect(page).toHaveURL(invoice);
		expect(await rows(page)).toBe(1);
		await credit(page);
		// over a part: 2 of 10
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('2');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Gutschrift GS-0001');
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Abgeschlossen');
		const note = page.url();

		// refund: suggested whole, too much is refused, a part leaves the rest
		await expect(page.getByTestId('invoice-payments')).toContainText('Guthaben des Kunden');
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^238,00\s€$/);
		await page.getByTestId('invoice-pay-add').click();
		await expect(page.getByTestId('payment-sheet')).toContainText('Rückzahlung eintragen');
		await expect(page.getByTestId('payment-sheet')).toContainText('Zurückgezahlt am');
		await expect(page.getByTestId('payment-amount')).toHaveValue('238,00');
		await expect(page.getByTestId('payment-effect')).toHaveText('Danach ist alles zurückgezahlt.');
		await page.getByTestId('payment-amount').fill('240');
		await expect(page.getByTestId('payment-effect')).toHaveText(/2,00\s€ mehr als das Guthaben/);
		await expect(page.getByTestId('payment-save')).toBeDisabled();
		await page.getByTestId('payment-amount').fill('100');
		await expect(page.getByTestId('payment-effect')).toHaveText(/Danach noch Guthaben: 138,00\s€/);
		await expectNoSeriousA11y(page);
		await noSidewaysScroll(page);
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-pay-said')).toHaveText('Rückzahlung gespeichert.');
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);

		// the invoice follows
		await page.getByTestId('invoice-credited').click();
		await expect(page.getByTestId('invoice-payments')).toContainText('Guthaben des Kunden');
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);
		await expect(page.getByTestId('invoice-pay-refund')).toContainText('Rückzahlung zu GS-0001');
		await expect(page.getByTestId('invoice-refund-where')).toBeVisible();
		await noSidewaysScroll(page);
		await expectNoSeriousA11y(page);
		await page.getByTestId('invoice-pay-refund').getByRole('link').click();
		await expect(page).toHaveURL(note);

		// the rest, then that one taken back
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig zurückgezahlt');
		await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
		await page.getByTestId('invoice-pay-take-back').last().click();
		await expect(page.getByTestId('payment-take-back')).toContainText('Rückzahlung zurücknehmen?');
		await expect(page.getByTestId('payment-take-back')).toContainText('wieder als Guthaben');
		await page.getByTestId('payment-take-back-confirm').click();
		await expect(page.getByTestId('invoice-pay-said')).toHaveText('Rückzahlung zurückgenommen.');
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(/^138,00\s€$/);
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
		await expectNoSeriousA11y(page);
		await noSidewaysScroll(page);
	});
}

test('every kind of draft can be deleted, also one made from another document', async ({ page, context }) => {
	test.slow();
	await bootstrap(page, context);
	const remove = async (title: string) => {
		await expect(page.getByTestId('invoice-detail-title')).toHaveText(title);
		await page.getByTestId('invoice-delete').click();
		await page.getByTestId('invoice-delete-dialog-confirm').click();
		await expect(page.getByTestId('invoice-draft-deleted')).toBeVisible();
	};
	for (const [kind, title] of [['quote', 'Angebot'], ['order_confirmation', 'Auftrag'], ['invoice', 'Rechnung']] as const) {
		await draft(page, kind);
		await remove(title);
	}
	await draft(page, 'order_confirmation');
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('invoice-convert-delivery_note').click();
	await remove('Lieferschein');
	await finalInvoice(page);
	const invoice = page.url();
	await credit(page);
	await page.getByTestId('invoice-delete').click();
	await expect(page.getByTestId('invoice-delete-dialog')).toContainText('Die Rechnung RE-0001 bleibt, wie sie ist.');
	await page.getByTestId('invoice-delete-dialog-cancel').click();
	await remove('Gutschrift');
	// the invoice offers a new credit note again
	await page.goto(invoice);
	await expect(page.getByTestId('invoice-credit')).toBeVisible();
	// the message is not repeated after leaving the list
	await page.goto('/invoice');
	await expect(page.getByTestId('invoice-row')).toHaveCount(2);
});

test('delete: lost answer, changed or finalized in the meantime', async ({ page, context }) => {
	await bootstrap(page, context);
	await draft(page, 'quote');
	await loseAnswer(page, '**/documents/*', 'DELETE');
	await page.getByTestId('invoice-delete').click();
	await page.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(page.getByTestId('invoice-delete-dialog-error')).toContainText('unklar');
	await page.unroute('**/documents/*');
	await page.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(page.getByTestId('invoice-draft-deleted')).toBeVisible();

	await draft(page, 'quote');
	const url = `${await listUrl(page)}/${page.url().split('/').pop()}`;
	const session = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string };
	const headers = { 'X-CSRF-Token': session.csrf_token, Origin: new URL(page.url()).origin };
	expect((await page.request.patch(url, { headers, data: { note: 'changed elsewhere' } })).status()).toBe(200);
	await page.getByTestId('invoice-delete').click();
	await page.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(page.getByTestId('error-banner')).toContainText('inzwischen geändert und nicht gelöscht');
	expect((await page.request.post(`${url}/finalize`, { headers, data: {} })).status()).toBe(200);
	await page.getByTestId('invoice-delete').click();
	await page.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(page.getByTestId('error-banner')).toContainText('inzwischen abgeschlossen');
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Angebot AN-/);
	await expect(page.getByTestId('invoice-delete')).toHaveCount(0);
});

test('unpaid invoice: the credit note has nothing to refund and says why', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await credit(page);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-open-amount')).toHaveText('Nichts zurückzuzahlen');
	await expect(page.getByTestId('invoice-payments')).toContainText('Der Kunde hat kein Guthaben.');
	await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
});

test('refund: a lost answer books nothing twice, a fully refunded invoice counts as credited', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	const invoice = page.url();
	await payAll(page);
	await credit(page);
	await page.getByTestId('invoice-finalize').click();
	await loseAnswer(page, '**/payments', 'POST');
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('payment-form').getByTestId('error-banner')).toContainText('Ob die Rückzahlung gebucht wurde, ist unklar.');
	await page.unroute('**/payments');
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig zurückgezahlt');
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
	await page.goto(invoice);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Gutgeschrieben');
});

test('rights: a member deletes drafts but enters no refund; who may only read does neither', async ({ page, context }) => {
	test.slow();
	await bootstrap(page, context);
	await finalInvoice(page);
	const invoice = page.url();
	await payAll(page);
	await credit(page);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-pay-add')).toBeVisible();
	const note = page.url();
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-amount').fill('10');
	await page.getByTestId('payment-save').click();
	await draft(page, 'quote');
	const quote = page.url();
	for (const role of ['tax_advisor', 'member']) {
		await helper(page, 'role', { role });
		await page.goto(note);
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
		await expect(page.getByTestId('invoice-pay-who')).toHaveText('Rückzahlungen tragen der Inhaber und die Buchhaltung ein.');
		await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
		await expect(page.getByTestId('invoice-pay-take-back')).toHaveCount(0);
		await page.goto(invoice);
		await expect(page.getByTestId('invoice-open-amount')).toBeVisible();
		await expect(page.getByTestId('invoice-refund-where')).toHaveCount(0);
		await page.goto(quote);
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Angebot');
		await expect(page.getByTestId('invoice-delete')).toHaveCount(role === 'member' ? 1 : 0);
	}
	await page.getByTestId('invoice-delete').click();
	await page.getByTestId('invoice-delete-dialog-confirm').click();
	await expect(page.getByTestId('invoice-draft-deleted')).toBeVisible();
});
