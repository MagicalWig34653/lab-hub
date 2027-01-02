import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { chooseCustomer } from '../e2e/choose-customer';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Write an invoice up to the payment (card 87A186A3, accepted concept) against the mock backend. Synthetic data only.
// E2E_SCREENSHOT_DIR=<dir> writes every state light and dark, desktop (1280), tablet (820) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const address = { street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' };
const FULL_SENDER = { vat_id: 'DE123456789', phone: '+49 30 1234567', email: 'rechnung@example.org', iban: 'DE89370400440532013000' };

test.use({ actionTimeout: 10_000 });
// pictures show dates as a German browser does
if (shotDir) test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });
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
	await helper(page, 'contacts', { contacts: [{ name: 'Beispiel Verlag GmbH', addresses: [address], emails: [{ email: 'einkauf@example.org' }] }], clear: true });
	await helper(page, 'invoice/sender', FULL_SENDER);
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}
const noSidewaysScroll = async (page: Page) => expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);

const iso = (days = 0) => {
	const d = new Date();
	d.setDate(d.getDate() + days);
	return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const shown = (date: string) => new Intl.DateTimeFormat('de', { dateStyle: 'medium', timeZone: 'UTC' }).format(new Date(`${date}T00:00:00Z`));
/** Amounts have a no-break space before the sign. */
const euro = (text: string) => new RegExp(text.replaceAll('.', '\\.').replace(' €', '\\s€'));

async function fillInvoice(page: Page, price = '1000') {
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-line-description').first().fill('Katalog, 48 Seiten');
	await page.getByTestId('invoice-line-quantity').first().fill('10');
	await page.getByTestId('invoice-line-price').first().fill(String(Number(price) / 10));
	await page.getByTestId('invoice-delivery-date').fill(iso(-1));
}
const term = (page: Page, name: string) => page.getByTestId('invoice-term').getByText(name, { exact: true }).click();
async function finalInvoice(page: Page, reference = '') {
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	if (reference) await page.getByTestId('invoice-buyer-reference').fill(reference);
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Rechnung RE-/);
}
async function pay(page: Page, amount?: string) {
	await page.getByTestId('invoice-pay-add').click();
	if (amount) await page.getByTestId('payment-amount').fill(amount);
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-pay-said')).toHaveText('Zahlung gespeichert.');
}

for (const [device, viewport] of [
	['desktop', { width: 1280, height: 900 }],
	['phone', { width: 390, height: 844 }]
] as const) {
	test(`whole way on ${device}: customer, invoice, finalize, PDF, XRechnung, part payment, rest, take back, credit note`, async ({ page, context }) => {
		test.slow();
		await bootstrap(page, context);
		await page.setViewportSize(viewport);

		// directly from the documents, without an order, for a customer entered on the way
		await page.goto('/invoice');
		await page.getByTestId('invoice-new-invoice').click();
		await expect(page.getByTestId('invoice-form-title')).toHaveText('Neue Rechnung');
		await expect(page.getByTestId('page-lead')).toHaveText('Ein Angebot oder ein Auftrag ist dafür nicht nötig.');
		await expect(page.getByTestId('invoice-due')).toHaveText(`Fällig am ${shown(iso(14))}`);
		await expect(page.getByTestId('invoice-preview-totals')).toHaveCount(0);
		await fillInvoice(page);
		await page.getByTestId('invoice-buyer-reference').fill('04011000-1234512345-06');
		await expect(page.getByTestId('preview-gross')).toHaveText(euro('1.190,00 €'));
		await term(page, '30 Tage');
		await expect(page.getByTestId('invoice-due')).toHaveText(`Fällig am ${shown(iso(30))}`);
		await noSidewaysScroll(page);
		await expectNoSeriousA11y(page);

		// one click: stored, number given; the way back does not finalize anything again
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Offen');
		await expect(page.getByTestId('invoice-detail-due')).toHaveText(`Fällig am ${shown(iso(30))}`);
		const invoice = page.url();

		// PDF and XRechnung
		await expect(page.getByTestId('invoice-pdf-view')).toBeVisible();
		await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Im PDF steckt die E-Rechnung schon drin');
		const download = page.waitForEvent('download');
		await page.getByTestId('invoice-xrechnung').click();
		expect((await download).suggestedFilename()).toBe('RE-0001-xrechnung.xml');

		// part payment: the effect is said before saving, too much cannot be saved
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('1.190,00 €'));
		await page.getByTestId('invoice-pay-add').click();
		await expect(page.getByTestId('payment-amount')).toHaveValue('1190,00');
		await expect(page.getByTestId('payment-effect')).toHaveText('Danach ist die Rechnung bezahlt.');
		await page.getByTestId('payment-amount').fill('1.200,00');
		await expect(page.getByTestId('payment-effect')).toHaveText(/10,00\s€ mehr als offen\. Bitte prüfen\./);
		await expect(page.getByTestId('payment-save')).toBeDisabled();
		await page.getByTestId('payment-amount').fill('');
		await expect(page.getByTestId('payment-effect')).toHaveText('Bitte einen Betrag eingeben.');
		await page.getByTestId('payment-amount').fill('500');
		await expect(page.getByTestId('payment-effect')).toHaveText(/Danach noch offen: 690,00\s€/);
		await expectNoSeriousA11y(page);
		await noSidewaysScroll(page);
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('690,00 €'));
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Teilweise bezahlt');
		await expect(page.getByTestId('invoice-pay-entry')).toContainText('Überweisung');

		// the rest
		await pay(page);
		await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig bezahlt');
		await expect(page.getByTestId('invoice-detail-status')).toHaveText('Bezahlt');
		await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
		await noSidewaysScroll(page);

		// taken back after a question
		await page.getByTestId('invoice-pay-take-back').last().click();
		await expect(page.getByTestId('payment-take-back')).toContainText(/über 690,00\s€ zählt dann nicht mehr/);
		await page.getByTestId('payment-take-back-cancel').click();
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(2);
		await page.getByTestId('invoice-pay-take-back').last().click();
		await page.getByTestId('payment-take-back-confirm').click();
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('690,00 €'));

		// credit note over a part: more than the invoice is refused in plain words
		await page.getByTestId('invoice-credit').click();
		await page.getByTestId('invoice-credit-dialog-confirm').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Gutschrift');
		await expect(page.getByTestId('page-lead')).toHaveText('Entwurf zu Rechnung RE-0001, Beispiel Verlag GmbH');
		await expect(page.getByTestId('invoice-credit-hint')).toContainText('ändere vorher die Mengen');
		await page.getByTestId('invoice-edit').click();
		await expect(page.getByTestId('invoice-credit-customer')).toHaveText('Beispiel Verlag GmbH');
		await expect(page.getByTestId('invoice-line-quantity')).toHaveValue('10');
		await page.getByTestId('invoice-line-quantity').fill('11');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('error-banner')).toContainText('mehr, als auf der Rechnung noch übrig ist');
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('2');
		await expect(page.getByTestId('preview-gross')).toHaveText(/-238,00\s€/);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-saved')).toBeVisible();

		// the invoice leads back to the draft instead of starting a second one
		await page.goto(invoice);
		await page.getByTestId('invoice-credit-draft').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Gutschrift GS-0001');
		await expectNoSeriousA11y(page);
		await page.getByTestId('invoice-credited').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
		await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('452,00 €'));
		await expect(page.getByTestId('invoice-pay-credit')).toContainText('Gutschrift GS-0001');
		await expectNoSeriousA11y(page);
		await noSidewaysScroll(page);
	});
}

test('payment term: company term suggested, follows the invoice date, own date checked, draft keeps it', async ({ page, context }) => {
	await bootstrap(page, context);
	// the suggestion comes from the sender data, entered in the page
	await page.goto('/invoice/sender');
	await page.getByTestId('sender-payment-term-days').fill('366');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-payment-term-days-error')).toHaveText('Bitte eine ganze Zahl von 0 bis 365.');
	await page.getByTestId('sender-payment-term-days').fill('21');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-payment-term-days-error')).toHaveCount(0);

	await page.goto('/invoice/new?kind=invoice');
	await expect(page.getByTestId('invoice-term-21')).toBeChecked();
	// nothing typed yet: leaving asks nothing
	await page.getByRole('link', { name: 'Abbrechen' }).click();
	await expect(page).toHaveURL(/\/invoice$/);
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-issue-date').fill('2026-12-20');
	await expect(page.getByTestId('invoice-due')).toHaveText(`Fällig am ${shown('2027-01-10')}`);
	await term(page, 'Sofort');
	await expect(page.getByTestId('invoice-due')).toHaveText(`Fällig am ${shown('2026-12-20')}`);
	await term(page, 'Anderes Datum');
	await page.getByTestId('invoice-due-date').fill('2026-12-19');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-problems')).toContainText('nicht vor dem Rechnungsdatum');
	await page.getByTestId('invoice-due-date').fill('2027-01-31');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-due')).toHaveText(`Fällig am ${shown('2027-01-31')}`);
	await page.getByTestId('invoice-edit').click();
	await expect(page.getByTestId('invoice-term-date')).toBeChecked();
	await expect(page.getByTestId('invoice-due-date')).toHaveValue('2027-01-31');
	await term(page, '30 Tage');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-due')).toHaveText(`Fällig am ${shown('2027-01-19')}`);
});

test('from an order: due date comes along, whole credit note closes the invoice, gone from the open ones', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=order_confirmation');
	await fillInvoice(page);
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(page.getByTestId('invoice-detail-due')).toHaveText(`Fällig am ${shown(iso(14))}`);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
	const invoice = page.url();
	await page.getByTestId('invoice-credit').click();
	await page.getByTestId('invoice-credit-dialog-confirm').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Gutschrift GS-0001');
	await page.goto(invoice);
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Gutgeschrieben');
	await expect(page.getByTestId('invoice-open-amount')).toHaveText('Vollständig gutgeschrieben');
	await expect(page.getByTestId('invoice-credit')).toHaveCount(0);
	await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
});

test('XRechnung: asked for before finalizing only when it is wanted, afterwards the reason is said', async ({ page, context }) => {
	await bootstrap(page, context);
	await helper(page, 'invoice/sender', { phone: null, iban: null });
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-buyer-reference').fill('B-4711');
	await page.getByTestId('invoice-save-finalize').click();
	const row = page.getByTestId('invoice-gap-xsender');
	await expect(row).toContainText('Für die XRechnung in deinen Absenderdaten: Telefon, IBAN');
	await row.getByRole('button').click();
	await page.getByTestId('sender-phone').fill('+49 30 1234567');
	await page.getByTestId('sender-iban').fill('DE89 3704 0044 0532 0130 00');
	await page.getByTestId('sender-save').click();
	await expect(row.getByTestId('invoice-gap-done')).toBeVisible();
	await page.getByTestId('invoice-gaps-confirm').click();
	await expect(page.getByTestId('invoice-xrechnung')).toBeVisible();

	// not wanted: no question, the page says what was missing
	await finalInvoice(page);
	await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Beim Abschließen fehlte: die Leitweg-ID oder Bestellnummer des Kunden');
	await expect(page.getByTestId('invoice-xrechnung')).toHaveCount(0);
});

test('rights: a member writes drafts and sees payments, only accounting finalizes, books and takes back', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await pay(page, '100');
	const invoice = page.url();
	await helper(page, 'role', { role: 'member' });
	await page.goto(invoice);
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
	await expect(page.getByTestId('invoice-pay-add')).toHaveCount(0);
	await expect(page.getByTestId('invoice-pay-take-back')).toHaveCount(0);
	await page.goto('/invoice/new?kind=invoice');
	await expect(page.getByTestId('invoice-save')).toBeVisible();
	await expect(page.getByTestId('invoice-save-finalize')).toHaveCount(0);
	await helper(page, 'role', { role: 'accountant' });
	await page.goto(invoice);
	await pay(page, '50');
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(2);
});

test('payments that do not load or save: said plainly, nothing typed is lost', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await page.route('**/balance', (route) => route.fulfill({ status: 500, body: '{}' }));
	await page.reload();
	await expect(page.getByTestId('invoice-pay-error')).toContainText('konnte nicht geladen werden');
	await page.unroute('**/balance');
	await page.getByTestId('invoice-pay-error').getByRole('button').click();
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-amount').fill('200');
	await page.route('**/payments', (route) => route.fulfill({ status: 500, body: '{}' }));
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('payment-form').getByTestId('error-banner')).toBeVisible();
	await expect(page.getByTestId('payment-amount')).toHaveValue('200');
	await page.unroute('**/payments');
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
});

test('phone: a credit note that is too high says so where the button is', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await page.setViewportSize({ width: 375, height: 667 });
	await page.getByTestId('invoice-credit').click();
	await page.getByTestId('invoice-credit-dialog-confirm').click();
	await page.getByTestId('invoice-edit').click();
	await page.getByTestId('invoice-line-quantity').fill('20');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-saved')).toBeVisible();
	await page.getByTestId('invoice-finalize').click();
	const said = page.getByTestId('error-banner');
	await expect(said).toContainText('mehr, als auf der Rechnung noch übrig ist');
	await expect(said).toBeInViewport({ ratio: 1 });
	await expect(page.getByTestId('invoice-edit')).toBeInViewport({ ratio: 1 });
	await expect(page.getByTestId('invoice-saved')).toHaveCount(0);
	await expectNoSeriousA11y(page);
});

test('narrow phones: method and amount of a payment never overlap', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await pay(page, '1190');
	const row = page.getByTestId('invoice-pay-entry');
	for (const width of [320, 344, 360, 375, 390, 412, 640, 820]) {
		await page.setViewportSize({ width, height: 800 });
		await noSidewaysScroll(page);
		// the boxes of the texts themselves, not of the elements around them
		const [what, amount] = await row.locator('span').evaluateAll((spans) =>
			spans.slice(0, 2).map((span) => {
				const range = document.createRange();
				range.selectNodeContents(span);
				const { left, right, top, bottom } = range.getBoundingClientRect();
				return { left, right, top, bottom };
			})
		);
		expect(what.right <= amount.left || what.bottom <= amount.top, `${width} px: ${JSON.stringify([what, amount])}`).toBe(true);
	}
});

/** The server does its work, the answer never arrives. */
const loseAnswer = (page: Page, url: string, method = 'POST') =>
	page.route(url, async (route) => {
		if (route.request().method() !== method) return route.fallback();
		await route.fetch();
		await route.abort('connectionreset');
	});

test('payment: the answer gets lost, the window says it is unclear and saving again books once', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-amount').fill('100');
	await loseAnswer(page, '**/payments');
	await page.getByTestId('payment-save').click();
	const said = page.getByTestId('payment-form').getByTestId('error-banner');
	await expect(said).toContainText('Ob die Zahlung gebucht wurde, ist unklar.');
	await expect(said).toContainText('nicht doppelt gebucht');
	// only the very same payment may be repeated: another amount would be a second one
	await expect(page.getByTestId('payment-amount')).toBeDisabled();
	await page.unroute('**/payments');
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-pay-said')).toHaveText('Zahlung gespeichert.');
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(1);
	await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('1.090,00 €'));

	// closing instead of repeating: the list shows what the server has
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-amount').fill('90');
	await loseAnswer(page, '**/payments');
	await page.getByTestId('payment-save').click();
	await expect(said).toContainText('unklar');
	await page.getByTestId('payment-sheet-cancel').click();
	await expect(page.getByTestId('payment-sheet-leave')).toBeHidden();
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(2);
	await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('1.000,00 €'));
	await page.unroute('**/payments');

	// without any connection the window opens again with the open question, not with a new payment
	await page.getByTestId('invoice-pay-add').click();
	await page.getByTestId('payment-amount').fill('10');
	await page.route('**/payments', (route) => route.abort('connectionreset'));
	await page.route('**/balance', (route) => route.abort('connectionreset'));
	await page.getByTestId('payment-save').click();
	await expect(said).toContainText('unklar');
	await page.getByTestId('payment-sheet-cancel').click();
	await expect(page.getByTestId('payment-sheet')).toBeHidden();
	await page.getByTestId('invoice-pay-add').click();
	await expect(said).toContainText('unklar');
	await expect(page.getByTestId('payment-amount')).toHaveValue('10');
	await page.unroute('**/payments');
	await page.unroute('**/balance');
	await page.getByTestId('payment-save').click();
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(3);
	await expect(page.getByTestId('invoice-open-amount')).toHaveText(euro('990,00 €'));
});

test('taking a payment back, finalizing and crediting: a lost answer is said plainly and trying again does nothing twice', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	await pay(page, '100');
	await loseAnswer(page, '**/payments/*', 'DELETE');
	await page.getByTestId('invoice-pay-take-back').click();
	await page.getByTestId('payment-take-back-confirm').click();
	await expect(page.getByTestId('payment-take-back-error')).toContainText('unklar');
	await page.unroute('**/payments/*');
	await page.getByTestId('payment-take-back-confirm').click();
	await expect(page.getByTestId('invoice-pay-said')).toHaveText('Zahlung zurückgenommen.');
	await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(0);

	await loseAnswer(page, '**/credit-note');
	await page.getByTestId('invoice-credit').click();
	await page.getByTestId('invoice-credit-dialog-confirm').click();
	await expect(page.getByTestId('invoice-credit-dialog-error')).toContainText('unklar');
	await page.unroute('**/credit-note');
	await page.getByTestId('invoice-credit-dialog-confirm').click();
	await expect(page.getByTestId('invoice-credit-hint')).toBeVisible();

	await page.route('**/finalize?*', (route) => route.abort('connectionreset'));
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('error-banner')).toContainText('unklar');
	await page.unroute('**/finalize?*');
	// this time the server finalizes it: the page looks itself and goes on
	await loseAnswer(page, '**/finalize?*');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/Gutschrift GS-/);
	await expect(page.getByTestId('error-banner')).toHaveCount(0);
	await page.goto('/invoice');
	await expect(page.getByTestId('invoice-row').filter({ hasText: 'Gutschrift' })).toHaveCount(1);
});

test('an invoice changed in the meantime is not finalized: the page shows the new version and says so, then it goes through', async ({ page, context }) => {
	test.slow();
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('1.190,00');
	const draft = new URL(page.url()).pathname;
	await page.getByTestId('draft-preview-make').click();
	await expect(page.getByTestId('draft-preview')).toBeVisible();

	const other = await context.newPage();
	await other.goto(`${draft}/edit`);
	await other.getByTestId('invoice-line-price').fill('150');
	await other.getByTestId('invoice-save').click();
	await expect(other.getByTestId('invoice-detail-totals')).toContainText('1.785,00');
	await other.close();

	await expect(page.getByTestId('invoice-detail-totals')).toContainText('1.190,00');
	// what the button says at the end of its work; the mark is gone again after a moment
	await page.getByTestId('invoice-finalize').evaluate((button) => {
		const marks: string[] = ((window as unknown as { marks: string[] }).marks = []);
		new MutationObserver(() => button.dataset.done && marks.push(button.dataset.done)).observe(button, { attributeFilter: ['data-done'] });
	});
	await page.getByTestId('invoice-finalize').click();
	const notice = page.getByTestId('invoice-changed');
	await expect(notice).toContainText('inzwischen geändert');
	await expect(notice).toContainText('noch nicht abgeschlossen');
	await expect(notice).toBeInViewport();
	await expect.poll(() => page.evaluate(() => (window as unknown as { marks: string[] }).marks)).toEqual(['fail']);
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('1.785,00');
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(page.getByTestId('invoice-detail-status')).toHaveText('Entwurf');
	await expect(page.getByTestId('error-banner')).toHaveCount(0);
	// the preview still showed the old version
	await expect(page.getByTestId('draft-preview')).toHaveCount(0);
	for (const width of [1280, 390])
		for (const colorScheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height: 844 });
			await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
			await expect.poll(() => page.evaluate(() => document.getAnimations().filter((a) => a instanceof CSSTransition).length)).toBe(0);
			await noSidewaysScroll(page);
			await expectNoSeriousA11y(page);
			if (shotDir) await page.screenshot({ path: `${shotDir}/changed-${width}-${colorScheme}.png`, animations: 'disabled' });
		}

	// seen now: the same button finalizes this version, with the first number
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
	await expect(notice).toHaveCount(0);
});

test('finalizing straight from the form holds back too when the stored invoice is changed before its page opens', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	let first = true;
	await page.route(/\/invoice\/documents\/[0-9a-fA-F-]{36}$/, async (route) => {
		if (first && route.request().method() === 'GET') {
			first = false;
			const session = await (await page.request.get('/api/v1/auth/session')).json();
			const headers = { 'x-csrf-token': session.csrf_token };
			expect((await page.request.patch(route.request().url(), { headers, data: { header_text: 'Neue Fassung' } })).status()).toBe(200);
		}
		await route.fallback();
	});
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-changed')).toBeVisible();
	await expect(page.getByTestId('invoice-detail-header-text')).toHaveText('Neue Fassung');
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
});

test('missing input is said at every field it belongs to', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await page.getByTestId('invoice-issue-date').fill('');
	await page.getByTestId('invoice-save-finalize').click();
	/** The field is marked and names its own message. */
	const says = async (testid: string, text: string, marker = 'aria-invalid') => {
		const field = page.getByTestId(testid).first();
		await expect(field).toHaveAttribute(marker, 'true');
		await expect(field).toHaveAccessibleDescription(new RegExp(text));
		await expect(page.locator(`[id="${(await field.getAttribute('aria-describedby'))!.split(' ').at(-1)}"]`)).toBeVisible();
	};
	// a button, which knows no aria-invalid
	await says('invoice-contact', 'Bitte wähle einen Kunden.', 'data-invalid');
	await says('invoice-issue-date', 'Bitte gib ein gültiges Belegdatum an.');
	await says('invoice-delivery-date', 'Bitte gib an, wann du geliefert oder geleistet hast');
	await says('invoice-line-description', 'Bitte gib mindestens eine Position an.');
	await page.getByTestId('invoice-line-quantity').first().fill('x');
	await page.getByTestId('invoice-line-price').first().fill('x');
	await says('invoice-line-description', 'Bitte prüfe diese Angabe.');
	await says('invoice-line-quantity', 'Bitte prüfe diese Angabe.');
	await says('invoice-line-price', 'Bitte prüfe diese Angabe.');
	await page.getByTestId('invoice-line-tax').first().fill('');
	await says('invoice-line-tax', 'Bitte prüfe diese Angabe.');
	await expectNoSeriousA11y(page);
	await fillInvoice(page);
	await page.getByTestId('invoice-line-tax').first().fill('19');
	await page.getByTestId('invoice-issue-date').fill(iso());
	await term(page, 'Anderes Datum');
	await page.getByTestId('invoice-due-date').fill(iso(-3));
	await says('invoice-due-date', 'Die Fälligkeit darf nicht vor dem Rechnungsdatum liegen.');
	await page.getByTestId('invoice-due-date').fill(iso(3));
	await expect(page.locator('[data-testid="invoice-form"] [aria-invalid="true"]')).toHaveCount(0);
});

test('a member reads who finalizes and who enters payments', async ({ page, context }) => {
	await bootstrap(page, context);
	await finalInvoice(page);
	const invoice = page.url();
	await expect(page.getByTestId('invoice-pay-who')).toHaveCount(0);
	await helper(page, 'role', { role: 'member' });
	await page.goto(invoice);
	await expect(page.getByTestId('invoice-pay-who')).toHaveText('Zahlungen tragen der Inhaber und die Buchhaltung ein.');
	await page.goto('/invoice/new?kind=invoice');
	await expect(page.getByTestId('invoice-finalize-who')).toContainText('Abschließen können der Inhaber und die Buchhaltung.');
	await fillInvoice(page);
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(page.getByTestId('invoice-finalize')).toHaveCount(0);
	await expect(page.getByTestId('invoice-finalize-who')).toContainText('Abschließen können der Inhaber und die Buchhaltung.');
	await expectNoSeriousA11y(page);
});

test('small things: full cents in the suggestion, the next step stands out, totals once on the phone', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=order_confirmation');
	await fillInvoice(page);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.getByTestId('invoice-save').scrollIntoViewIfNeeded();
	await expect(page.getByTestId('invoice-preview-totals')).toBeInViewport();
	await expect(page.getByTestId('invoice-mobile-totals')).toHaveCount(0);
	await page.getByTestId('invoice-issue-date').scrollIntoViewIfNeeded();
	await expect(page.getByTestId('invoice-mobile-totals')).toBeInViewport();
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-pdf-view')).toBeVisible();
	const colour = (testid: string) => page.getByTestId(testid).evaluate((e) => getComputedStyle(e).backgroundColor);
	expect(await colour('invoice-pdf-view')).toBe(await colour('invoice-pdf-download'));
	expect(await colour('invoice-convert-invoice')).not.toBe(await colour('invoice-pdf-view'));
	expect(await colour('invoice-convert-delivery_note')).not.toBe(await colour('invoice-convert-invoice'));
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-line-quantity').fill('1');
	await page.getByTestId('invoice-line-price').fill('125,97');
	await page.getByTestId('invoice-save-finalize').click();
	await page.getByTestId('invoice-pay-add').click();
	await expect(page.getByTestId('payment-amount')).toHaveValue('149,90');
});

test('first number per year: 100 in every year, the running one goes on', async ({ page, context }) => {
	await bootstrap(page, context);
	const year = new Date().getFullYear();
	await page.goto('/invoice/masters');
	await page.getByTestId('series-toggle').click();
	await page.getByTestId('series-new').click();
	await page.getByTestId('series-name').fill('Rechnungen je Jahr');
	await page.getByTestId('series-format').fill('{YYYY}-{N:3}');
	await page.getByTestId('series-start').fill('100');
	await expect(page.getByTestId('series-example')).toHaveText(`${year}-100`);
	await page.getByTestId('series-next').fill('187');
	await expect(page.getByTestId('series-example')).toHaveText(`${year}-187`);
	await expectNoSeriousA11y(page);
	await page.getByTestId('series-save').click();
	const row = page.getByTestId('series-row').filter({ hasText: 'Rechnungen je Jahr' });
	await expect(row).toContainText(`${year}-187`);
	await row.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-start')).toHaveValue('100');
	await expect(page.getByTestId('series-next')).toHaveCount(0);
	await page.getByTestId('series-cancel').click();
	const type = page.getByTestId('type-row').filter({ hasText: 'Rechnungen' });
	await type.getByTestId('type-edit').click();
	await page.getByTestId('type-series').selectOption({ label: 'Rechnungen je Jahr' });
	await page.getByTestId('type-save').click();

	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-issue-date').fill(`${year + 1}-01-02`);
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung ${year + 1}-100`);
	await finalInvoiceNumber(page, `${year}-187`);
});
async function finalInvoiceNumber(page: Page, number: string) {
	await page.goto('/invoice/new?kind=invoice');
	await fillInvoice(page);
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Rechnung ${number}`);
}

for (const mode of ['light', 'dark'] as const) {
	test(`pictures and accessibility in ${mode}: every state on desktop, tablet and phone`, async ({ page, context }) => {
		test.setTimeout(180_000);
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		/** `overlay`: the window over the page is the subject, so the picture stays at screen size. */
		const both = async (name: string, overlay = false) => {
			for (const [suffix, width, height] of [['', 1280, 900], ['-tablet', 820, 1100], ['-handy', 390, 844]] as const) {
				await page.setViewportSize({ width, height });
				await noSidewaysScroll(page);
				await page.waitForLoadState('networkidle');
				await expectNoSeriousA11y(page);
				if (!shotDir) continue;
				await page.mouse.move(0, 0);
				if (!overlay) await page.evaluate(() => window.scrollTo(0, 0));
				const full = await page.evaluate(() => document.documentElement.scrollHeight);
				if (!overlay && full > height) await page.setViewportSize({ width, height: full });
				await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
				await page.waitForTimeout(150); // the grown page is laid out before the picture
				await page.screenshot({ path: `${shotDir}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
			}
			await page.setViewportSize({ width: 1280, height: 900 });
		};
		await page.goto('/invoice/new?kind=invoice');
		await expect(page.getByTestId('invoice-due')).toBeVisible();
		await both('rechnung-leer');
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-problems')).toBeVisible();
		await both('rechnung-pruefen');
		await fillInvoice(page);
		await page.getByTestId('invoice-buyer-reference').fill('04011000-1234512345-06');
		await expect(page.getByTestId('preview-gross')).toHaveText(euro('1.190,00 €'));
		await both('rechnung-neu');
		await term(page, 'Anderes Datum');
		await both('rechnung-anderes-datum');
		await term(page, '14 Tage');
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-finalize')).toBeVisible();
		await both('rechnung-entwurf');
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-xrechnung')).toBeVisible();
		await both('rechnung-offen');
		const invoice = page.url();
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-amount').fill('500');
		await both('zahlung', true);
		await page.getByTestId('payment-amount').fill('1200');
		await both('zahlung-zu-viel', true);
		await page.getByTestId('payment-amount').fill('500');
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-pay-said')).toBeVisible();
		await both('rechnung-teilweise');
		await page.getByTestId('invoice-pay-take-back').click();
		await both('zahlung-zuruecknehmen', true);
		await page.getByTestId('payment-take-back-cancel').click();
		await pay(page);
		await both('rechnung-bezahlt');
		await page.getByTestId('invoice-credit').click();
		await page.getByTestId('invoice-credit-dialog-confirm').click();
		await expect(page.getByTestId('invoice-credit-hint')).toBeVisible();
		await both('gutschrift-entwurf');
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('2');
		await expect(page.getByTestId('preview-gross')).toHaveText(/-238,00\s€/);
		await both('gutschrift-mengen');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-pdf-view')).toBeVisible();
		await expect(page.getByTestId('invoice-einvoice-info')).toBeVisible();
		await both('gutschrift-fertig');
		await page.goto(invoice);
		await expect(page.getByTestId('invoice-pay-credit')).toBeVisible();
		await both('rechnung-ueberzahlt');
		await page.goto('/invoice');
		await both('belege');
		await page.goto('/invoice/sender');
		await both('absender-zahlungsziel');
		await page.goto('/invoice/masters');
		await page.getByTestId('series-toggle').click();
		await page.getByTestId('series-new').click();
		await page.getByTestId('series-name').fill('Rechnungen je Jahr');
		await page.getByTestId('series-format').fill('{YYYY}-{N:3}');
		await page.getByTestId('series-start').fill('100');
		await both('nummernserie');
	});
}

for (const mode of ['light', 'dark'] as const) {
	test(`pictures in ${mode}: errors in place, lost answer, marked fields, loading, member`, async ({ page, context }) => {
		test.skip(!shotDir, 'only for pictures');
		test.setTimeout(180_000);
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		/** As it stands on the screen after the last tap: nothing is scrolled or enlarged. */
		const screen = async (name: string, sizes: readonly (readonly [string, number, number])[] = [['', 1280, 900], ['-tablet', 820, 1100], ['-handy', 390, 844]], at?: string) => {
			for (const [suffix, width, height] of sizes) {
				await page.setViewportSize({ width, height });
				if (at) await page.getByTestId(at).evaluate((e) => e.scrollIntoView({ block: 'center' }));
				await page.mouse.move(0, 0);
				await page.waitForTimeout(300);
				await page.screenshot({ path: `${shotDir}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
			}
		};
		const small = [['-375', 375, 667]] as const;
		await page.route('**/document-types*', () => {});
		await page.goto('/invoice/new?kind=invoice');
		await expect(page.getByTestId('invoice-form-loading')).toBeVisible();
		await screen('formular-laden');
		await page.unroute('**/document-types*');
		await page.goto('/invoice/new?kind=invoice');
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-problems')).toBeVisible();
		await screen('felder-fehlen', undefined, 'invoice-service');
		await finalInvoice(page);
		await pay(page, '1050');
		await expect(page.getByTestId('invoice-pay-entry')).toBeVisible();
		await page.setViewportSize({ width: 375, height: 667 });
		await screen('zahlung-ueber-1000', small, 'invoice-payments');
		await page.setViewportSize({ width: 1280, height: 900 });
		await loseAnswer(page, '**/payments');
		await page.getByTestId('invoice-pay-add').click();
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('payment-form').getByTestId('error-banner')).toBeVisible();
		await screen('zahlung-antwort-verloren');
		await page.unroute('**/payments');
		await page.getByTestId('payment-save').click();
		await expect(page.getByTestId('invoice-pay-entry')).toHaveCount(2);

		await page.setViewportSize({ width: 375, height: 667 });
		await page.getByTestId('invoice-credit').click();
		await page.getByTestId('invoice-credit-dialog-confirm').click();
		await page.getByTestId('invoice-edit').click();
		await page.getByTestId('invoice-line-quantity').fill('20');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('error-banner')).toBeVisible();
		await screen('gutschrift-zu-hoch', small);
		await screen('gutschrift-zu-hoch', undefined, 'error-banner');

		await page.setViewportSize({ width: 1280, height: 900 });
		await finalInvoice(page);
		const open = page.url();
		await helper(page, 'role', { role: 'member' });
		await page.goto(open);
		await expect(page.getByTestId('invoice-pay-who')).toBeVisible();
		await screen('mitglied-rechnung');
		await page.goto('/invoice/new?kind=invoice');
		await fillInvoice(page);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-finalize-who')).toBeVisible();
		await screen('mitglied-entwurf', undefined, 'invoice-finalize-who');
	});
}
