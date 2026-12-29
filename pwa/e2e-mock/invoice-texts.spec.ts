import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { chooseCustomer } from '../e2e/choose-customer';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Intro, headings, units, descriptions of several lines, service date and closing text of a document (card 694E14F5) against the
// mock backend. Synthetic data only. E2E_SCREENSHOT_DIR=<dir> writes every state light and dark, desktop (1280), tablet (820) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const address = { street: 'Hauptstraße 2', postal_code: '54321', city: 'Beispielort', country: 'DE' };
const INTRO = 'Vielen Dank für Ihren Auftrag. Wir berechnen Ihnen:';
const CLOSING = 'Wir freuen uns auf den nächsten Auftrag.';

test.use({ actionTimeout: 10_000 });
// pictures show dates as a German browser does
if (shotDir) test.use({ channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } as Record<string, string> } });
test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

const helper = async (page: Page, path: string, data: unknown = {}) => expect((await page.request.post(`/api/__mock/${path}`, { data })).status()).toBe(204);

async function bootstrap(page: Page, context: BrowserContext, sender: Record<string, unknown> = { header_text: INTRO, footer_text: CLOSING }) {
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
	await helper(page, 'invoice/sender', { vat_id: 'DE123456789', phone: '+49 30 1234567', email: 'rechnung@example.org', iban: 'DE89370400440532013000', ...sender });
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).exclude('iframe').withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}
const noSidewaysScroll = async (page: Page) => expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);

async function fillLine(page: Page, index: number, description: string, quantity: string, unit: string, price: string) {
	await page.getByTestId('invoice-line-description').nth(index).fill(description);
	await page.getByTestId('invoice-line-quantity').nth(index).fill(quantity);
	await page.getByTestId('invoice-line-unit').nth(index).selectOption(unit);
	await page.getByTestId('invoice-line-price').nth(index).fill(price);
}

/** Two groups of lines; the second heading is put in front of its line afterwards. */
async function fillGroups(page: Page) {
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await page.getByTestId('invoice-heading-add').click();
	await page.getByTestId('invoice-line-up').nth(1).click();
	await page.getByTestId('invoice-line-heading').fill('Gestaltung');
	await fillLine(page, 0, 'Katalog, 48 Seiten\nSatz und Bildbearbeitung\nzwei Korrekturläufe', '12,5', 'Std.', '80');
	await page.getByTestId('invoice-heading-add').click();
	await page.getByTestId('invoice-line-heading').nth(1).fill('Druck');
	await page.getByTestId('invoice-line-add').click();
	await fillLine(page, 1, 'Katalog drucken\nPapier 135 g/m²', '1000', 'Stk.', '1,20');
}

for (const [device, viewport] of [
	['desktop', { width: 1280, height: 900 }],
	['phone', { width: 390, height: 844 }]
] as const) {
	test(`whole way on ${device}: texts, headings, unit, description of several lines, service month, preview, finalize`, async ({ page, context }) => {
		test.slow();
		await bootstrap(page, context);
		await page.setViewportSize(viewport);
		await page.goto('/invoice/new?kind=invoice');

		// the texts of the company are suggestions, changed for this invoice only
		await expect(page.getByTestId('invoice-header-text')).toHaveValue(INTRO);
		await expect(page.getByTestId('invoice-footer-text')).toHaveValue(CLOSING);
		await page.getByTestId('invoice-header-text').fill('Vielen Dank für Ihren Auftrag vom 1. Dezember.');

		await fillGroups(page);
		await expect(page.getByTestId('preview-net')).toHaveText(/2\.200,00\s€/);

		// service date: a month instead of a day
		await page.getByTestId('invoice-service').getByText('Monat', { exact: true }).click();
		await page.getByTestId('invoice-service-month').selectOption('11');
		await page.getByTestId('invoice-service-year').selectOption('2026');
		await noSidewaysScroll(page);
		await expectNoSeriousA11y(page);
		await page.getByTestId('invoice-save').click();

		// the draft shows what will be printed
		await expect(page.getByTestId('invoice-detail-header-text')).toHaveText('Vielen Dank für Ihren Auftrag vom 1. Dezember.');
		await expect(page.getByTestId('invoice-detail-footer-text')).toHaveText(CLOSING);
		await expect(page.getByTestId('invoice-detail-meta')).toContainText('Leistungsdatum: November 2026');
		const rows = page.getByTestId('invoice-detail-lines').locator('tbody tr');
		await expect(rows).toHaveCount(4);
		await expect(rows.nth(0)).toHaveText('Gestaltung');
		await expect(rows.nth(1)).toContainText('zwei Korrekturläufe');
		await expect(rows.nth(1)).toContainText('12,5 Std.');
		await expect(rows.nth(2)).toHaveText('Druck');
		await expect(rows.nth(3)).toContainText('1.000 Stk.');
		await noSidewaysScroll(page);

		// preview of the PDF before a number is given
		await page.getByTestId('draft-preview-make').click();
		await expect(page.getByTestId('draft-preview-open')).toBeVisible();
		await expectNoSeriousA11y(page);

		// everything comes back into the form
		await page.getByTestId('invoice-edit').click();
		await expect(page.getByTestId('invoice-service-month')).toHaveValue('11');
		await expect(page.getByTestId('invoice-line-heading')).toHaveCount(2);
		await expect(page.getByTestId('invoice-line-heading').first()).toHaveValue('Gestaltung');
		await expect(page.getByTestId('invoice-line-description').first()).toHaveValue('Katalog, 48 Seiten\nSatz und Bildbearbeitung\nzwei Korrekturläufe');
		await expect(page.getByTestId('invoice-line-unit').first()).toHaveValue('Std.');
		await page.getByRole('link', { name: 'Abbrechen' }).click();
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
		await expect(page.getByTestId('draft-preview-make')).toHaveCount(0);

		// the next invoice starts with the text of the company again
		await page.goto('/invoice/new?kind=invoice');
		await expect(page.getByTestId('invoice-header-text')).toHaveValue(INTRO);
	});
}

test('an invoice without a service date is not finalized and says what is missing, in the form and in the draft', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await fillLine(page, 0, 'Katalog', '1', 'Stk.', '100');
	await page.getByTestId('invoice-save-finalize').click();
	await expect(page.getByTestId('invoice-problems')).toContainText('Bitte gib an, wann du geliefert oder geleistet hast (Tag oder Monat).');
	await expect(page.getByTestId('invoice-delivery-date')).toHaveAttribute('aria-invalid', 'true');

	// a draft may wait for the date; it names what is missing before any click
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-missing-service')).toContainText('Zum Abschließen fehlt noch das Leistungsdatum');
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
	await page.getByTestId('invoice-enter-service').click();
	await page.getByTestId('invoice-delivery-date').fill('2026-12-01');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-missing-service')).toHaveCount(0);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Rechnung RE-0001');
	await expect(page.getByTestId('invoice-detail-meta')).toContainText('Leistungsdatum: 01.12.2026');
});

test('day and month: switching keeps what was entered; an order needs no date', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	const service = page.getByTestId('invoice-service');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await service.getByText('Monat', { exact: true }).click();
	await expect(page.getByTestId('invoice-service-month')).toHaveValue('12');
	await expect(page.getByTestId('invoice-service-year')).toHaveValue('2026');
	await service.getByText('Tag', { exact: true }).click();
	await expect(page.getByTestId('invoice-delivery-date')).toHaveValue('2026-12-15');

	await page.goto('/invoice/new?kind=order_confirmation');
	await expect(page.getByTestId('invoice-header-text')).toHaveValue('');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await fillLine(page, 0, 'Katalog', '1', 'Stk.', '100');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText('Auftrag AB-0001');
});

test('lines are moved and removed by keyboard, the focus stays with the line', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await page.getByTestId('invoice-line-description').fill('Erste');
	await page.getByTestId('invoice-line-add').click();
	// a new line is typed into right away
	await expect(page.getByTestId('invoice-line-description').nth(1)).toBeFocused();
	await page.getByTestId('invoice-line-description').nth(1).fill('Zweite');
	await page.getByTestId('invoice-heading-add').click();
	await expect(page.getByTestId('invoice-line-heading')).toBeFocused();
	await page.getByTestId('invoice-line-heading').fill('Druck');

	const up = (n: number) => page.getByTestId('invoice-line-up').nth(n);
	await expect(up(0)).toBeDisabled();
	await up(2).focus();
	await page.keyboard.press('Enter');
	await expect(up(1)).toBeFocused();
	await page.keyboard.press('Enter');
	// at the top nothing goes further up: the focus stays in the line
	await expect(page.getByTestId('invoice-line-down').first()).toBeFocused();
	await expect(page.getByTestId('invoice-line').first().getByTestId('invoice-line-heading')).toHaveValue('Druck');
	await page.getByRole('button', { name: 'Position 1 entfernen' }).click();
	await expect(page.getByTestId('invoice-line-description')).toHaveValue('Zweite');
});

test('texts of the company: without one the form leads to the sender data, there they are entered', async ({ page, context }) => {
	await bootstrap(page, context, {});
	await page.goto('/invoice/new?kind=invoice');
	await expect(page.getByTestId('invoice-header-text')).toHaveValue('');
	await page.getByTestId('invoice-texts-link').click();
	await expect(page).toHaveURL(/\/invoice\/sender$/);
	await page.getByTestId('sender-header-text').fill(INTRO);
	await page.getByTestId('sender-footer-text').fill(CLOSING);
	await page.getByTestId('sender-save').click();
	await expect(page.getByTestId('sender-status')).toBeVisible();
	await page.goto('/invoice/new?kind=invoice');
	await expect(page.getByTestId('invoice-header-text')).toHaveValue(INTRO);
	await expect(page.getByTestId('invoice-footer-text')).toHaveValue(CLOSING);
	await expect(page.getByTestId('invoice-texts-link')).toHaveCount(0);
	// suggestions are no input: leaving asks nothing
	await page.getByRole('link', { name: 'Abbrechen' }).click();
	await expect(page).toHaveURL(/\/invoice$/);

	// an emptied suggestion stays empty
	await page.goto('/invoice/new?kind=invoice');
	await page.getByTestId('invoice-header-text').fill('');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await fillLine(page, 0, 'Katalog', '1', 'Stk.', '100');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-footer-text')).toHaveText(CLOSING);
	await expect(page.getByTestId('invoice-detail-header-text')).toHaveCount(0);
});

test('preview of a draft: working, failed, made again', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=invoice');
	await chooseCustomer(page, 'Beispiel Verlag GmbH');
	await fillLine(page, 0, 'Katalog', '1', 'Stk.', '100');
	await page.getByTestId('invoice-save').click();
	const failed = { status: 409, contentType: 'application/problem+json', body: JSON.stringify({ code: 'render_failed', title: 'Fehler', status: 409 }) };
	await page.route('**/invoice/previews/*', (route) => route.fulfill(failed));
	await page.getByTestId('draft-preview-make').click();
	await expect(page.getByTestId('draft-preview-failed')).toHaveText('Die Vorschau konnte nicht erstellt werden.');
	await page.unroute('**/invoice/previews/*');
	await page.getByTestId('draft-preview-again').click();
	await expect(page.getByTestId('draft-preview-open')).toBeVisible();
});

for (const mode of ['light', 'dark'] as const) {
	test(`pictures and accessibility in ${mode}: every state on desktop, tablet and phone`, async ({ page, context }) => {
		test.setTimeout(180_000);
		await page.emulateMedia({ colorScheme: mode });
		await bootstrap(page, context);
		const both = async (name: string) => {
			for (const [suffix, width, height] of [['', 1280, 900], ['-tablet', 820, 1100], ['-handy', 390, 844]] as const) {
				await page.setViewportSize({ width, height });
				await noSidewaysScroll(page);
				await page.waitForTimeout(250); // an embedded PDF viewer never lets the network go idle
				await expectNoSeriousA11y(page);
				if (!shotDir) continue;
				await page.mouse.move(0, 0);
				await page.evaluate(() => window.scrollTo(0, 0));
				const full = await page.evaluate(() => document.documentElement.scrollHeight);
				if (full > height) await page.setViewportSize({ width, height: full });
				await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
				await page.waitForTimeout(150); // the grown page is laid out before the picture
				await page.screenshot({ path: `${shotDir}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
			}
			await page.setViewportSize({ width: 1280, height: 900 });
		};
		await page.goto('/invoice/new?kind=invoice');
		await expect(page.getByTestId('invoice-header-text')).toHaveValue(INTRO);
		await both('texte-leer');
		await page.getByTestId('invoice-save-finalize').click();
		await expect(page.getByTestId('invoice-problems')).toBeVisible();
		await both('texte-pruefen');
		await fillGroups(page);
		await expect(page.getByTestId('preview-net')).toHaveText(/2\.200,00\s€/);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-missing-service')).toBeVisible();
		await both('texte-ohne-leistungsdatum');
		await page.getByTestId('invoice-enter-service').click();
		await page.getByTestId('invoice-service').getByText('Monat', { exact: true }).click();
		await page.getByTestId('invoice-service-month').selectOption('11');
		await expect(page.getByTestId('preview-net')).toHaveText(/2\.200,00\s€/);
		await both('texte-bearbeiten');
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-saved')).toBeVisible();
		await both('texte-entwurf');
		await page.getByTestId('draft-preview-make').click();
		await expect(page.getByTestId('draft-preview-open')).toBeVisible();
		await both('texte-vorschau');
		await page.getByTestId('invoice-finalize').click();
		await expect(page.getByTestId('invoice-pdf-view')).toBeVisible();
		await both('texte-abgeschlossen');
		await page.goto('/invoice/sender');
		await expect(page.getByTestId('sender-header-text')).toHaveValue(INTRO);
		await both('texte-absender');
	});
}
