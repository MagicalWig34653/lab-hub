import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { chooseCustomer } from '../e2e/choose-customer';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Pages "Kunden" and "Absenderdaten" and their place at the document (card 0CED3CEF, accepted concept) against the mock
// backend. Synthetic data only. E2E_SCREENSHOT_DIR=<dir> writes every state light and dark, desktop (1280) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const address = { street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' };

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
const helper = async (page: Page, path: string, data: unknown = {}) => expect((await page.request.post(`/api/__mock/${path}`, { data })).status()).toBe(204);
type Seed = { name: string } & Record<string, unknown>;
const contacts = (page: Page, list: Seed[], clear = true) => helper(page, 'contacts', { contacts: list, clear });
const many = (count: number, extra: Record<string, unknown> = {}): Seed[] => Array.from({ length: count }, (_, i) => ({ name: `Kunde ${String(i + 1).padStart(3, '0')}`, addresses: [address], ...extra }));

async function expectNoSeriousA11y(page: Page) {
	// A button that just changed its look fades from dark words to white ones (card 805C373A): measure the end of it.
	await page.waitForFunction(() => document.getAnimations().every((x) => x.playState !== 'running' || x.effect?.getTiming().iterations === Infinity));
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function draft(page: Page, kind: string, customer: string) {
	await page.goto(`/invoice/new?kind=${kind}`);
	await chooseCustomer(page, customer);
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
}
/** The invoice of this suite comes from an order; writing one directly: invoice-write.spec.ts. */
async function invoiceDraft(page: Page, customer: string) {
	await draft(page, 'order_confirmation', customer);
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
}

test('customers: empty page, first customer with checks, list, change, delete for good or only leave the customers', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, []);
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-nav-customers').click();
	await expect(page.getByTestId('customers-empty')).toContainText('Noch keine Kunden');
	await page.getByTestId('customer-new').click();

	// every wrong field is named, nothing typed is lost
	await page.getByTestId('customer-email').fill('info@');
	await page.getByTestId('customer-vat-id').fill('123');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-form')).toContainText('Bitte drei Felder prüfen.');
	await expect(page.getByTestId('customer-name-error')).toHaveText('Bitte trage den Firmennamen ein.');
	await expect(page.getByTestId('customer-name')).toBeFocused();
	await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.getByTestId('customer-street').fill('Hauptstraße 2');
	await page.getByTestId('customer-postal-code').fill('54321');
	await page.getByTestId('customer-city').fill('Beispielort');
	await page.getByTestId('customer-email').fill('info@example.org');
	await page.getByTestId('customer-vat-id').fill('DE123456789');
	await page.getByTestId('customer-save').click();
	await expect(page).toHaveURL(/\/invoice\/customers$/);
	await expect(page.getByTestId('customers-notice')).toContainText('Gespeichert.');
	const row = page.getByTestId('customer-row');
	await expect(row).toHaveCount(1);
	for (const text of ['Beispiel Verlag GmbH', 'Beispielort', 'info@example.org']) await expect(row).toContainText(text);

	// a person has first and last name; the same VAT ID is a hint, nothing is merged
	await page.getByTestId('customer-new').click();
	await page.getByTestId('customer-kind-person').click();
	await page.getByTestId('customer-first-name').fill('Kim');
	await page.getByTestId('customer-last-name').fill('Muster');
	await page.getByTestId('customer-vat-id').fill('DE 123456789');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-same-vat')).toContainText('Beispiel Verlag GmbH hat dieselbe USt-IdNr.');
	await expect(row).toHaveCount(2);

	// change: unsaved input is asked for before leaving
	await row.filter({ hasText: 'Beispiel Verlag' }).getByTestId('customer-edit').click();
	await expect(page.getByTestId('customer-title')).toHaveText('Beispiel Verlag GmbH');
	await page.getByTestId('customer-city').fill('Neustadt');
	await page.getByTestId('customer-back').click();
	await expect(page.getByTestId('leave')).toBeVisible();
	await page.getByTestId('leave-cancel').click();
	await expect(page.getByTestId('customer-city')).toHaveValue('Neustadt');
	await page.getByTestId('customer-save').click();
	await expect(row.filter({ hasText: 'Beispiel Verlag' })).toContainText('Neustadt');

	// delete: asks with the consequence, "Abbrechen" is the safe start
	await row.filter({ hasText: 'Kim Muster' }).getByTestId('customer-edit').click();
	await page.getByTestId('customer-delete').click();
	await expect(page.getByTestId('customer-delete-dialog')).toContainText('Alle Angaben zu diesem Kunden werden entfernt.');
	await expect(page.getByTestId('customer-delete-dialog-confirm')).toHaveText('Endgültig löschen');
	await expect(page.getByTestId('customer-delete-dialog-cancel')).toBeFocused();
	// the server deletes, its answer gets lost: the dialog says so, and the second try ends as the first one should have
	await page.route('**/contacts/*', async (route) => {
		if (route.request().method() !== 'DELETE') return route.fallback();
		await route.fetch();
		await route.abort('connectionreset');
	});
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customer-delete-dialog')).toContainText('Ob Kim Muster gelöscht wurde, ist unklar.');
	await page.unroute('**/contacts/*');
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customers-notice')).toHaveText('Kim Muster ist gelöscht.');
	await expect(row).toHaveCount(1);

	// a customer who is also a supplier only leaves the customers, the contact stays
	await contacts(page, [{ name: 'Doppel AG', is_supplier: true }], false);
	await page.reload();
	await row.filter({ hasText: 'Doppel AG' }).getByTestId('customer-edit').click();
	await page.getByTestId('customer-delete').click();
	await expect(page.getByTestId('customer-delete-dialog')).toContainText('Der Kontakt bleibt erhalten');
	await page.getByTestId('customer-delete-dialog-confirm').click();
	await expect(page.getByTestId('customers-notice')).toContainText('Doppel AG steht nicht mehr bei den Kunden.');
	await expect(row).toHaveCount(1);

	// ... and is offered again instead of a second entry with the same name
	await page.getByTestId('customer-new').click();
	await page.getByTestId('customer-name').fill('doppel ag');
	await page.getByTestId('customer-adopt').click();
	await expect(page.getByTestId('customer-adopted')).toBeVisible();
	await page.getByTestId('customer-save').click();
	await expect(row.filter({ hasText: /doppel ag/i })).toHaveCount(1);
	await page.getByTestId('customers-search').fill('nichts');
	await expect(page.getByTestId('customers-no-hit')).toContainText('Nichts passt zu Suche und Filter.');
	await page.getByTestId('customers-reset').click();
	await expect(row).toHaveCount(2);
});

test('customers: loading, failed, more than 200, deleted meanwhile', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, many(201));
	let release!: () => void;
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route('**/invoice/customers?*', async (route) => (await held, route.fulfill({ status: 500, body: '{}' })));
	await page.goto('/invoice/customers');
	await expect(page.getByTestId('customers-loading')).toBeVisible();
	release();
	await expect(page.getByTestId('customers-error')).toContainText('Die Kunden konnten nicht geladen werden.');
	await page.unroute('**/invoice/customers?*');
	await page.getByTestId('customers-error-retry').click();
	const rows = page.getByTestId('customer-row');
	await expect(rows).toHaveCount(50);
	for (const count of [100, 150, 200, 201]) {
		await page.getByTestId('customers-more').click();
		await expect(rows).toHaveCount(count);
	}
	await expect(page.getByTestId('customers-more')).toHaveCount(0);
	await expect(rows.last()).toContainText('Kunde 201');

	// someone else deleted the customer while the form was open: says so, the input stays to copy it
	await rows.last().getByTestId('customer-edit').click();
	await page.getByTestId('customer-city').fill('Neustadt');
	await contacts(page, []);
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-gone')).toContainText('gelöscht oder zusammengelegt');
	await expect(page.getByTestId('customer-gone')).toContainText('Deine Eingaben stehen noch da');
	await expect(page.getByTestId('customer-city')).toHaveValue('Neustadt');
	// saving cannot work any more
	await expect(page.getByTestId('customer-save')).toHaveCount(0);
});

/** The server does the work, the answer never arrives: exactly what a dropped connection does. Counts how often it was asked. */
async function loseAnswer(page: Page, glob: string, method: string) {
	const lost = { count: 0 };
	await page.route(glob, async (route) => {
		if (route.request().method() !== method) return route.fallback();
		lost.count++;
		await route.fetch();
		await route.abort('connectionreset');
	});
	return lost;
}

test('customer and sender data: saving that fails says so and keeps the input, trying again saves', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, []);
	const refuse = (glob: string) => page.route(glob, (route) => (route.request().method() === 'GET' ? route.fallback() : route.fulfill({ status: 500, body: '{}' })));

	await page.goto('/invoice/customers/new');
	await page.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.getByTestId('customer-city').fill('Beispielort');
	await refuse('**/contacts');
	await page.getByTestId('customer-save').click();
	const customer = page.getByTestId('customer-form');
	await expect(customer.getByTestId('error-banner')).toContainText('Nicht gespeichert.');
	await expect(customer.getByTestId('error-banner')).toContainText('Deine Eingaben stehen noch da.');
	await expect(page.getByTestId('customer-name')).toHaveValue('Beispiel Verlag GmbH');
	await expect(page.getByTestId('customer-city')).toHaveValue('Beispielort');
	await expect(page.getByTestId('customer-save')).toBeEnabled();
	await page.unroute('**/contacts');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(1);

	// changing a stored customer
	await page.getByTestId('customer-edit').click();
	await page.getByTestId('customer-city').fill('Neustadt');
	await refuse('**/contacts/*');
	await page.getByTestId('customer-save').click();
	await expect(customer.getByTestId('error-banner')).toContainText('Nicht gespeichert.');
	await expect(page.getByTestId('customer-city')).toHaveValue('Neustadt');
	await page.unroute('**/contacts/*');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toContainText('Neustadt');

	await page.goto('/invoice/sender');
	await page.getByTestId('sender-phone').fill('0123 456');
	await refuse('**/invoice/settings');
	await page.getByTestId('sender-save').click();
	const sender = page.getByTestId('sender-form');
	await expect(sender.getByTestId('error-banner')).toContainText('Nicht gespeichert.');
	await expect(page.getByTestId('sender-phone')).toHaveValue('0123 456');
	await expect(page.getByTestId('sender-status')).toHaveCount(0);
	await page.unroute('**/invoice/settings');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await page.reload();
	await expect(page.getByTestId('sender-phone')).toHaveValue('0123 456');
});

test('new customer: the answer gets lost, the page says it is unclear and saving again creates nothing twice', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, []);
	const fill = async (name: string) => {
		await page.getByTestId('customer-name').fill(name);
		await page.getByTestId('customer-city').fill('Beispielort');
	};
	const alert = page.getByTestId('customer-form').getByTestId('error-banner');

	// the same input again
	await page.goto('/invoice/customers/new');
	await fill('Beispiel Verlag GmbH');
	const lost = await loseAnswer(page, '**/contacts', 'POST');
	await page.getByTestId('customer-save').click();
	await expect(alert).toContainText('Ob gespeichert wurde, ist unklar.');
	await expect(alert).toContainText('nichts doppelt');
	await expect(alert).not.toContainText('Nicht gespeichert');
	await expect(page.getByTestId('customer-name')).toHaveValue('Beispiel Verlag GmbH');
	expect(lost.count).toBe(1);
	await page.unroute('**/contacts');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(1);

	// changed before saving again: still one entry, with the last input
	await page.getByTestId('customer-new').click();
	await fill('Beispiel Druk GmbH');
	await loseAnswer(page, '**/contacts', 'POST');
	await page.getByTestId('customer-save').click();
	await expect(alert).toContainText('Ob gespeichert wurde, ist unklar.');
	await page.unroute('**/contacts');
	await page.getByTestId('customer-name').fill('Beispiel Druck GmbH');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(2);
	await expect(page.getByTestId('customer-row').filter({ hasText: 'Beispiel Druck GmbH' })).toHaveCount(1);

	// the first request never arrived: the changed input is created, not the old one
	await page.getByTestId('customer-new').click();
	await fill('Muster eins');
	await page.route('**/contacts', (route) => (route.request().method() === 'POST' ? route.abort('connectionrefused') : route.fallback()));
	await page.getByTestId('customer-save').click();
	await expect(alert).toContainText('Ob gespeichert wurde, ist unklar.');
	await page.unroute('**/contacts');
	await page.getByTestId('customer-name').fill('Muster zwei');
	await page.getByTestId('customer-save').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(3);
	await expect(page.getByTestId('customer-row').filter({ hasText: 'Muster zwei' })).toHaveCount(1);
});

test('missing sender data: who may not enter them reads whom to ask, without a button that cannot work', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, [{ name: 'Beispiel Verlag GmbH', addresses: [address] }]);
	await invoiceDraft(page, 'Beispiel Verlag GmbH');
	await helper(page, 'invoice/no-sender');
	await helper(page, 'role', { role: 'member' });
	await page.reload();
	await expect(page.getByTestId('invoice-missing-sender')).toHaveText('Zum Abschließen fehlen die Absenderdaten. Bitte den Inhaber oder die Buchhaltung, sie einzutragen.');
	await expect(page.getByTestId('invoice-enter-sender')).toHaveCount(0);
});

test('sender data: first entry, checks, gaps, hidden settings stay, the e-invoice requirement is saved with the form', async ({ page, context }) => {
	await bootstrap(page, context);
	await helper(page, 'invoice/no-sender');
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-nav-sender').click();
	await expect(page.getByTestId('sender-form')).toBeVisible();
	await expect(page.getByText('Noch nichts eingetragen.')).toBeVisible();
	await expect(page.getByTestId('sender-gaps')).toHaveCount(0);
	await page.getByTestId('sender-iban').fill('DE00 1234');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-sender-name-error')).toHaveText('Bitte trage den Namen deiner Firma ein.');
	await expect(page.getByTestId('sender-iban-error')).toHaveText('Diese IBAN stimmt nicht. Bitte auf Zahlendreher prüfen.');
	await page.getByTestId('sender-sender-name').fill('Beispiel Druck GmbH');
	await page.getByTestId('sender-iban').fill('DE02 1203 0000 0000 2020 51');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	await expect(page.getByTestId('sender-gaps')).toContainText('Anschrift (Straße, PLZ, Ort)');
	await expect(page.getByTestId('sender-gaps')).toContainText('Steuernummer oder USt-IdNr.');
	await page.getByTestId('sender-street').fill('Musterweg 1');
	await page.getByTestId('sender-postal-code').fill('12345');
	await page.getByTestId('sender-city').fill('Musterstadt');
	await page.getByTestId('sender-tax-number').fill('12/345/67890');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-gaps')).toHaveCount(0);

	// what the page does not show survives saving; the e-invoice requirement is switched off with the same save button
	await helper(page, 'invoice/sender', { require_einvoice: true, footer_text: 'Danke' });
	await page.reload();
	await expect(page.getByTestId('sender-iban')).toHaveValue(/2020\s?51$/);
	await page.getByTestId('sender-phone').fill('0123 456');
	await page.getByRole('checkbox', { name: 'Nur mit E-Rechnung abschließen' }).uncheck();
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toContainText('Gespeichert.');
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { memberships: { tenant_id: string }[] };
	const stored = await (await context.request.get(`/api/v1/tenants/${session.memberships[0].tenant_id}/invoice/settings`)).json();
	expect(stored).toMatchObject({ footer_text: 'Danke', require_einvoice: false, phone: '0123 456' });

	await page.getByTestId('sender-phone').fill('999');
	await page.getByTestId('invoice-nav-customers').click();
	await page.getByTestId('leave-confirm').click();
	await expect(page.getByTestId('customers-title')).toBeVisible();
	await page.route('**/invoice/settings', (route) => route.fulfill({ status: 500, body: '{}' }));
	await page.getByTestId('invoice-nav-sender').click();
	await expect(page.getByTestId('sender-error')).toContainText('Die Absenderdaten konnten nicht geladen werden.');
	await page.unroute('**/invoice/settings');
	await page.getByTestId('sender-error-retry').click();
	await expect(page.getByTestId('sender-form')).toBeVisible();
});

test('at the document: the first customer and the sender data are entered without leaving it, the gaps are asked before finalizing', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, []);
	await helper(page, 'invoice/no-sender');

	// new customer from the document: the lines typed so far stay
	await page.goto('/invoice/new?kind=order_confirmation');
	await expect(page.getByTestId('invoice-no-contacts')).toContainText('Noch keine Kunden.');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('120');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('customer-new-here').click();
	const sheet = page.getByTestId('customer-sheet');
	await sheet.getByTestId('customer-name').fill('Beispiel Verlag GmbH');
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('customer-sheet-leave')).toBeVisible();
	await page.getByTestId('customer-sheet-leave-cancel').click();
	await sheet.getByTestId('customer-save').click();
	await expect(sheet).toBeHidden();
	await expect(page.getByTestId('invoice-contact')).toContainText('Beispiel Verlag GmbH');
	await expect(page.getByTestId('invoice-line-description')).toHaveValue('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-save').click();

	// no sender data: said before the click, entered right here
	await expect(page.getByTestId('invoice-missing-sender')).toBeVisible();
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
	await page.getByTestId('invoice-enter-sender').click();
	await expect(page.getByTestId('sender-sender-name')).toBeFocused();
	await page.getByTestId('sender-sender-name').fill('Beispiel Druck GmbH');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('invoice-missing-sender')).toHaveCount(0);

	// an order is finalized without a question, the invoice made of it names what is missing
	await page.getByTestId('invoice-finalize').click();
	await page.getByTestId('invoice-convert-invoice').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Beispiel Verlag GmbH');
	await page.getByTestId('invoice-finalize').click();
	const gaps = page.getByTestId('invoice-gaps');
	await expect(gaps).toContainText('Auf der Rechnung fehlt noch etwas');
	await expect(page.getByTestId('invoice-gaps-confirm')).toHaveText('Trotzdem abschließen');
	await page.getByTestId('invoice-gap-tax').getByRole('button').click();
	await expect(page.getByTestId('sender-tax-number')).toBeFocused();
	await page.getByTestId('sender-tax-number').fill('12/345/67890');
	await page.getByTestId('sender-vat-id').fill('DE123456789');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('invoice-gap-tax')).toContainText('erledigt');
	await page.getByTestId('invoice-gap-address').getByRole('button').click();
	await page.getByTestId('sender-street').fill('Musterweg 1');
	await page.getByTestId('sender-postal-code').fill('12345');
	await page.getByTestId('sender-city').fill('Musterstadt');
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('invoice-gap-address')).toContainText('erledigt');
	await expect(page.getByTestId('invoice-gap-customer')).toContainText('Anschrift von Beispiel Verlag GmbH');
	await page.getByTestId('invoice-gap-customer').getByRole('button').click();
	await sheet.getByTestId('customer-street').fill('Hauptstraße 2');
	await sheet.getByTestId('customer-postal-code').fill('54321');
	await sheet.getByTestId('customer-city').fill('Beispielort');
	await sheet.getByTestId('customer-save').click();
	await expect(gaps).toContainText('Jetzt ist alles da');
	await page.getByTestId('invoice-gaps-confirm').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/^Rechnung RE-\S+$/);
	await expect(gaps).toBeHidden();
});

test('EE2A0E7B: warn about the missing sender VAT ID before finalizing without a buyer reference', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, [{ name: 'Beispiel Verlag GmbH', addresses: [address] }]);
	await helper(page, 'invoice/sender', { vat_id: null });
	await draft(page, 'invoice', 'Beispiel Verlag GmbH');
	const dialog = page.getByTestId('invoice-gaps');
	const finalize = page.getByTestId('invoice-finalize');
	await finalize.click();
	await expect(dialog).toBeVisible();
	await expect(dialog).toContainText('Ohne E-Rechnung abschließen?');
	await expect(dialog).toContainText('In deinen Absenderdaten fehlt die USt-IdNr.');
	await expect(dialog.getByTestId('invoice-gaps-cancel')).toBeFocused();
	await dialog.getByTestId('invoice-gaps-cancel').click();
	await expect(finalize).toBeVisible();

	await finalize.click();
	await dialog.getByRole('button', { name: 'USt-IdNr. eintragen' }).click();
	await expect(page.getByTestId('sender-vat-id')).toBeFocused();
	await page.getByTestId('sender-vat-id').fill('DE123456789');
	await page.getByTestId('sender-save').click();
	await expect(dialog).toBeHidden();
	await finalize.click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/^Rechnung RE-\S+$/);
	await expect(dialog).toBeHidden();

	await helper(page, 'invoice/sender', { vat_id: null });
	await draft(page, 'invoice', 'Beispiel Verlag GmbH');
	await finalize.click();
	await dialog.getByTestId('invoice-gaps-confirm').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(/^Rechnung RE-\S+$/);
	await expect(page.getByTestId('invoice-einvoice-info')).toContainText('Dieses PDF enthält keine E-Rechnung');
});

test('at the document: any contact can be chosen, also the last of 260; a further contact becomes a customer when saved', async ({ page, context }) => {
	await bootstrap(page, context);
	await contacts(page, [...many(260), { name: 'Papier Beispiel KG', is_customer: false, is_correspondent: true, addresses: [address] }]);
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-contact').click();
	await expect(page.getByTestId('customer-options-more-customer')).toBeVisible();
	await page.getByTestId('customer-search').fill('Kunde 260');
	await expect(page.getByTestId('customer-option')).toHaveCount(1);
	await page.getByTestId('customer-option').click();
	await expect(page.getByTestId('invoice-contact')).toContainText('Kunde 260');
	await page.getByTestId('invoice-line-description').fill('Druck');
	await page.getByTestId('invoice-line-price').fill('10');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Kunde 260');
	await page.getByTestId('invoice-edit').click();
	await expect(page.getByTestId('invoice-contact')).toContainText('Kunde 260');

	await page.goto('/invoice/customers');
	await page.getByTestId('customers-search').fill('Papier');
	await expect(page.getByTestId('customers-no-hit')).toBeVisible();
	await draft(page, 'quote', 'Papier Beispiel KG');
	await page.goto('/invoice/customers');
	await page.getByTestId('customers-search').fill('Papier');
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await expect(page.getByTestId('customer-row')).toContainText('Papier Beispiel KG');

	// deleted after the draft was written: the draft asks for another customer instead of failing at the end
	await draft(page, 'quote', 'Kunde 001');
	const url = page.url();
	await contacts(page, [{ name: 'Neu GmbH' }]);
	await page.goto(url);
	await expect(page.getByTestId('invoice-customer-gone')).toBeVisible();
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
	await page.getByTestId('invoice-customer-gone').getByRole('link').click();
	await expect(page.getByTestId('invoice-contact-gone')).toBeVisible();
	await chooseCustomer(page, 'Neu GmbH');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeEnabled();
});

test('rights: members write customers but do not delete, the tax advisor only looks, viewers see neither page', async ({ page, context }) => {
	await bootstrap(page, context);
	const as = async (role: string, path: string) => {
		await helper(page, 'role', { role });
		await page.goto(path);
	};
	await as('member', '/invoice/customers');
	await page.getByTestId('customer-row').first().getByTestId('customer-edit').click();
	await expect(page.getByTestId('customer-save')).toBeVisible();
	await expect(page.getByTestId('customer-delete')).toHaveCount(0);
	await page.goto('/invoice/sender');
	await expect(page.getByTestId('sender-readonly')).toHaveText('Nur Ansicht: Absenderdaten ändern dürfen Inhaber und Buchhaltung.');
	await expect(page.getByTestId('sender-save')).toHaveCount(0);
	await as('accountant', '/invoice/sender');
	await expect(page.getByTestId('sender-save')).toBeVisible();
	await as('tax_advisor', '/invoice/customers');
	await expect(page.getByTestId('customer-new')).toHaveCount(0);
	await page.getByTestId('customer-row').first().getByTestId('customer-edit').click();
	await expect(page.getByTestId('customer-readonly')).toBeVisible();
	await expect(page.getByTestId('customer-save')).toHaveCount(0);
	for (const path of ['/invoice/customers', '/invoice/customers/new', '/invoice/sender']) {
		await as('customer_viewer', path);
		await expect(page.getByTestId('customers-list').or(page.getByTestId('customer-form')).or(page.getByTestId('sender-form'))).toHaveCount(0);
	}
});

/** One state as pictures on desktop and phone, each checked for accessibility and sideways scrolling. */
const pictures = (page: Page, mode: string) => {
	/** `overlay`: the window over the page is the subject, so the picture stays at screen size. */
	return async (name: string, { overlay = false, settle = true } = {}) => {
		for (const [suffix, width, height] of [['', 1280, 900], ['-handy', 390, 844]] as const) {
			await page.setViewportSize({ width, height });
			expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
			// no button of a dialog is cut off at its edge
			const cutOff = await page.evaluate(() =>
				[...document.querySelectorAll('dialog[open]')].flatMap((dialog) => {
					const edge = dialog.getBoundingClientRect();
					return [...dialog.querySelectorAll('button')].filter((b) => b.getBoundingClientRect().left < edge.left || b.getBoundingClientRect().right > edge.right).map((b) => b.textContent?.trim());
				})
			);
			expect(cutOff).toEqual([]);
			if (settle) await page.waitForLoadState('networkidle');
			await expectNoSeriousA11y(page);
			if (!shotDir) continue;
			await page.mouse.move(0, 0);
			if (!overlay) await page.evaluate(() => window.scrollTo(0, 0));
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (!overlay && full > height) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
		}
		await page.setViewportSize({ width: 1280, height: 900 });
	};
};

for (const mode of ['light', 'dark'] as const) {
	test(`pictures and accessibility in ${mode}: every state on desktop and phone`, async ({ page, context }) => {
		test.setTimeout(180_000);
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		const both = pictures(page, mode);
		const failing = async (glob: string, path: string, name: string, loading: string, failed: string) => {
			let release!: () => void;
			const held = new Promise<void>((resolve) => (release = resolve));
			await page.route(glob, async (route) => (await held, route.fulfill({ status: 500, body: '{}' })));
			await page.goto(path);
			await expect(page.getByTestId(loading)).toBeVisible();
			await both(`${name}-laden`, { settle: false });
			release();
			await expect(page.getByTestId(failed)).toBeVisible();
			await both(`${name}-fehler`);
			await page.unroute(glob);
		};

		// customers
		await contacts(page, []);
		await page.goto('/invoice/customers');
		await expect(page.getByTestId('customers-empty')).toBeVisible();
		await both('kunden-leer');
		await contacts(page, [
			{ name: 'Beispiel Verlag GmbH', vat_id: 'DE123456789', addresses: [address], emails: [{ email: 'einkauf@verlag.example' }] },
			{ name: 'Café Musterstück', addresses: [{ ...address, city: 'Musterstadt' }], emails: [{ email: 'hallo@cafe.example' }] },
			{ name: 'Kim Muster', kind: 'person', first_name: 'Kim', last_name: 'Muster', addresses: [address] },
			{ name: 'Internationale Fachbuchhandlung für Gestaltung und Typografie Beispielhausen GmbH & Co. KG', is_supplier: true, addresses: [{ ...address, city: 'Beispielhausen an der Musterach' }], emails: [{ email: 'rechnungseingang.zentrale@fachbuchhandlung-beispielhausen.example' }] },
			{ name: 'Papier Beispiel KG', is_customer: false, is_correspondent: true },
			...many(50)
		]);
		await page.goto('/invoice/customers');
		await expect(page.getByTestId('customer-row')).toHaveCount(50);
		await both('kunden-liste');
		await page.getByTestId('customers-search').fill('Unbekannt');
		await expect(page.getByTestId('customers-no-hit')).toBeVisible();
		await both('kunden-kein-treffer');
		await page.getByTestId('customers-search').fill('Verlag');
		await expect(page.getByTestId('customer-row')).toHaveCount(1);
		await page.getByTestId('customer-row').getByTestId('customer-edit').click();
		await expect(page.getByTestId('customer-form')).toBeVisible();
		await both('kunde-bearbeiten');
		await page.getByTestId('customer-delete').click();
		await both('kunde-loeschen', { overlay: true });
		await page.getByTestId('customer-delete-dialog-cancel').click();
		await page.getByTestId('customer-city').fill('Neustadt');
		await page.getByTestId('customer-back').click();
		await both('kunde-verlassen', { overlay: true });
		await page.getByTestId('leave-confirm').click();
		await page.goto('/invoice/customers/new');
		await page.getByTestId('customer-email').fill('info@');
		await page.getByTestId('customer-save').click();
		await expect(page.getByTestId('customer-name-error')).toBeVisible();
		await both('kunde-neu-pruefen');
		await page.getByTestId('customer-name').fill('Papier Beispiel KG');
		await expect(page.getByTestId('customer-known')).toBeVisible();
		await both('kunde-schon-als-kontakt');
		await failing('**/invoice/customers?*', '/invoice/customers', 'kunden', 'customers-loading', 'customers-error');

		// sender data
		await helper(page, 'invoice/no-sender');
		await page.goto('/invoice/sender');
		await expect(page.getByTestId('sender-form')).toBeVisible();
		await both('absender-leer');
		await page.getByTestId('sender-iban').fill('DE00 1234');
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('sender-iban-error')).toBeVisible();
		await both('absender-pruefen');
		await page.getByTestId('sender-sender-name').fill('Beispiel Druck GmbH');
		await page.getByTestId('sender-iban').fill('DE02 1203 0000 0000 2020 51');
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('sender-gaps')).toBeVisible();
		await both('absender-luecken');
		await helper(page, 'invoice/sender', { require_einvoice: true });
		await page.reload();
		await expect(page.getByRole('checkbox', { name: 'Nur mit E-Rechnung abschließen' })).toBeChecked();
		await both('absender-pflicht');
		await failing('**/invoice/settings', '/invoice/sender', 'absender', 'sender-loading', 'sender-error');

		// at the document
		await page.goto('/invoice/new?kind=order_confirmation');
		await page.getByTestId('invoice-contact').click();
		await expect(page.getByTestId('customer-option').first()).toBeVisible();
		await both('beleg-kunde-waehlen');
		await page.getByTestId('customer-new-here').click();
		await page.getByTestId('customer-name').fill('Neuer Beispielkunde GmbH');
		await both('beleg-kunde-neu', { overlay: true });
		await page.getByTestId('customer-save').click();
		await expect(page.getByTestId('customer-sheet')).toBeHidden();
		await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
		await page.getByTestId('invoice-line-price').fill('120');
		await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
		await page.getByTestId('invoice-save').click();
		await page.getByTestId('invoice-finalize').click();
		await page.getByTestId('invoice-convert-invoice').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung');
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-gaps')).toBeVisible();
		await both('beleg-luecken', { overlay: true });
		await page.getByTestId('invoice-gap-tax').getByRole('button').click();
		await expect(page.getByTestId('sender-sheet')).toBeVisible();
		await both('beleg-absender-eintragen', { overlay: true });
		await page.getByTestId('sender-tax-number').fill('12/345/67890');
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('invoice-gap-done')).toBeVisible();
		await both('beleg-luecken-erledigt', { overlay: true });
		await helper(page, 'invoice/no-sender');
		await page.reload();
		await expect(page.getByTestId('invoice-missing-sender')).toBeVisible();
		await both('beleg-ohne-absender');
		const url = page.url();
		await contacts(page, []);
		await page.goto(url);
		await expect(page.getByTestId('invoice-customer-gone')).toBeVisible();
		await both('beleg-kunde-geloescht');
		await page.goto('/invoice/new?kind=quote');
		await expect(page.getByTestId('invoice-no-contacts')).toBeVisible();
		await both('beleg-ohne-kunden');

		// only looking, and no access
		await contacts(page, [{ name: 'Beispiel Verlag GmbH', addresses: [address] }]);
		await helper(page, 'invoice/sender', { sender_name: 'Beispiel Druck GmbH' });
		await helper(page, 'role', { role: 'tax_advisor' });
		await page.goto('/invoice/customers');
		await page.getByTestId('customer-row').getByTestId('customer-edit').click();
		await expect(page.getByTestId('customer-readonly')).toBeVisible();
		await both('kunde-nur-ansicht');
		await page.goto('/invoice/sender');
		await expect(page.getByTestId('sender-readonly')).toBeVisible();
		await both('absender-nur-ansicht');
		await helper(page, 'invoice/deny-masters');
		await page.reload();
		await expect(page.getByTestId('invoice-no-access')).toBeVisible();
		await both('absender-ohne-recht');
	});

	test(`pictures and accessibility in ${mode}: saving fails, no answer, customer gone, same VAT ID, person, sender data of others, all filled in`, async ({ page, context }) => {
		test.setTimeout(180_000);
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		const both = pictures(page, mode);
		const answer = (glob: string, how: 'refuse' | 'lose') =>
			page.route(glob, (route) => (route.request().method() === 'GET' ? route.fallback() : how === 'refuse' ? route.fulfill({ status: 500, body: '{}' }) : route.abort('connectionreset')));
		const alert = page.getByTestId('error-banner');
		const verlag = { name: 'Beispiel Verlag GmbH', vat_id: 'DE123456789', addresses: [address], emails: [{ email: 'einkauf@verlag.example' }] };

		// saving fails, or nobody knows whether it did
		await contacts(page, [verlag]);
		await page.goto('/invoice/customers/new');
		for (const [field, value] of Object.entries({ name: 'Café Musterstück', street: 'Marktplatz 3', 'postal-code': '12345', city: 'Musterstadt', email: 'hallo@cafe.example' })) await page.getByTestId(`customer-${field}`).fill(value);
		await answer('**/contacts', 'refuse');
		await page.getByTestId('customer-save').click();
		await expect(alert).toContainText('Nicht gespeichert.');
		await both('kunde-nicht-gespeichert');
		await page.unroute('**/contacts');
		await answer('**/contacts', 'lose');
		await page.getByTestId('customer-save').click();
		await expect(alert).toContainText('unklar');
		await both('kunde-speichern-unklar');
		await page.unroute('**/contacts');
		await page.getByTestId('customer-save').click();
		await expect(page.getByTestId('customers-notice')).toBeVisible();
		await page.goto('/invoice/sender');
		await page.getByTestId('sender-phone').fill('0123 456');
		await answer('**/invoice/settings', 'refuse');
		await page.getByTestId('sender-save').click();
		await expect(alert).toContainText('Nicht gespeichert.');
		await both('absender-nicht-gespeichert');
		await page.unroute('**/invoice/settings');
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('sender-status')).toBeVisible();

		// a person, and the VAT ID of somebody else
		await page.goto('/invoice/customers/new');
		await page.getByTestId('customer-kind-person').click();
		for (const [field, value] of Object.entries({ 'first-name': 'Kim', 'last-name': 'Muster', street: 'Hauptstraße 2', 'postal-code': '54321', city: 'Beispielort', 'vat-id': 'DE123456789' })) await page.getByTestId(`customer-${field}`).fill(value);
		await both('kunde-person');
		await page.getByTestId('customer-save').click();
		await expect(page.getByTestId('customer-same-vat')).toBeVisible();
		await both('kunde-gleiche-ustid');

		// somebody else deleted the customer while the form was open
		await page.getByTestId('customer-row').filter({ hasText: 'Café' }).getByTestId('customer-edit').click();
		await page.getByTestId('customer-city').fill('Neustadt');
		await contacts(page, [verlag]);
		await page.getByTestId('customer-save').click();
		await expect(page.getByTestId('customer-gone')).toBeVisible();
		await both('kunde-inzwischen-weg');
		await page.getByTestId('customer-gone').getByRole('link').click();

		// at the invoice: every gap is filled in; sender data missing for somebody who may not enter them
		await helper(page, 'invoice/sender', { tax_number: null, vat_id: null });
		await invoiceDraft(page, 'Beispiel Verlag GmbH');
		await page.getByTestId('invoice-finalize').click();
		await page.getByTestId('invoice-gap-tax').getByRole('button').click();
		await page.getByTestId('sender-tax-number').fill('12/345/67890');
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('invoice-gaps')).toContainText('Jetzt ist alles da');
		await both('beleg-alles-ergaenzt', { overlay: true });
		await helper(page, 'invoice/no-sender');
		await helper(page, 'role', { role: 'member' });
		await page.reload();
		await expect(page.getByTestId('invoice-missing-sender')).toBeVisible();
		await both('beleg-ohne-absender-ohne-recht');
	});
}
