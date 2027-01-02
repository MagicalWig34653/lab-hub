import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Page "Artikel" and "Artikel einfügen" at a document (card 3FC0EF22) against the mock backend. Synthetic data only.
// E2E_SCREENSHOT_DIR=<dir> writes the states light and dark, desktop (1280) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.use({ actionTimeout: 10_000, locale: 'de-DE' });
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
type Seed = Record<string, unknown>;
const seed = (page: Page, items: Seed[]) => helper(page, 'invoice/items', { items });
const board = { name: 'Brett Eiche', sku: 'B-1', unit: 'm', unit_price: '12.5000', tax_rate: '19.0000', description: 'Gehobelt, 24 mm' };
const advice = { name: 'Beratung', unit: 'Std.', unit_price: '119.0000', price_includes_tax: true, tax_rate: '19.0000' };

// each state is checked with axe and, for the review, pictured in six variants: more than the default time
test.describe.configure({ timeout: 90_000 });

async function shots(page: Page, name: string) {
	// the pointer stays where the last click was; a hover colour is not the state in the picture
	await page.mouse.move(0, 0);
	await page.waitForFunction(() => document.getAnimations().every((x) => x.playState !== 'running' || x.effect?.getTiming().iterations === Infinity));
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`), name).toEqual([]);
	await page.setViewportSize({ width: 390, height: 844 });
	expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), `${name}: no sideways scrolling`).toBeLessThanOrEqual(0);
	for (const colorScheme of shotDir ? (['light', 'dark'] as const) : []) {
		await page.emulateMedia({ colorScheme });
		for (const [device, width, height] of [['handy', 390, 844], ['tablet', 820, 1180], ['rechner', 1280, 800]] as const) {
			await page.setViewportSize({ width, height });
			await page.waitForTimeout(400);
			await page.screenshot({ path: `${shotDir}/${name}-${device}-${colorScheme}.png`, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('articles: empty, create with checks, search, change, delete', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-nav-items').click();
	await expect(page.getByTestId('items-empty')).toContainText('Noch keine Artikel');
	await shots(page, 'artikel-leer');
	await page.getByTestId('item-new').click();

	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-form')).toContainText('Bitte zwei Felder prüfen.');
	await expect(page.getByTestId('item-name')).toBeFocused();
	await shots(page, 'artikel-eingabe-fehlt');
	await expect(page.getByTestId('item-unit').locator('option').first()).toHaveText('ohne Einheit');
	await page.getByTestId('item-name').fill('Brett Eiche');
	await page.getByTestId('item-sku').fill('B-1');
	await page.getByTestId('item-price').fill('12,50');
	await page.getByTestId('item-unit').selectOption('m');
	// what is filled in by now is not named as wrong any more
	await expect(page.getByTestId('item-name-error')).toHaveCount(0);
	await expect(page.getByTestId('item-price-error')).toHaveCount(0);
	await shots(page, 'artikel-neu');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('items-notice')).toHaveText('Gespeichert.');
	await expect(page.getByTestId('item-row')).toHaveCount(1);
	await expect(page.getByTestId('item-row')).toContainText('12,50 € netto');
	await expect(page.getByTestId('item-row')).toContainText('19 %');
	await shots(page, 'artikel-gespeichert');
	await expect(page.getByTestId('items-list').getByRole('columnheader')).toContainText(['Nummer', 'Name', 'Einheit', 'Einzelpreis', 'USt']);

	// a second article with the same number is refused at the field
	await page.getByTestId('item-new').click();
	await page.getByTestId('item-name').fill('Latte');
	await page.getByTestId('item-sku').fill('b-1');
	await page.getByTestId('item-price').fill('2');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-sku-error')).toHaveText('Diese Nummer hat schon ein anderer Artikel.');
	await shots(page, 'artikel-nummer-vergeben');
	await page.getByTestId('item-sku').fill('L-1');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-row')).toHaveCount(2);
	await shots(page, 'artikel-liste');

	await page.getByTestId('items-search').fill('b-1');
	await expect(page.getByTestId('item-row')).toHaveCount(1);
	await shots(page, 'artikel-suche');
	await page.getByTestId('items-search').fill('nichts davon');
	await expect(page.getByTestId('items-no-hit')).toBeVisible();
	// what was saved a while ago is not what a search is about
	await expect(page.getByTestId('items-notice')).toHaveCount(0);
	await page.getByTestId('items-search').fill('');
	await expect(page.getByTestId('item-row')).toHaveCount(2);

	await page.getByRole('link', { name: 'Brett Eiche bearbeiten' }).click();
	await expect(page.getByTestId('item-price')).toHaveValue('12,50');
	await shots(page, 'artikel-aendern');
	await page.getByTestId('item-price').fill('14');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-row').filter({ hasText: 'Brett Eiche' })).toContainText('14,00 €');

	await page.getByRole('link', { name: 'Latte bearbeiten' }).click();
	await page.getByTestId('item-delete').click();
	await shots(page, 'artikel-loeschen');
	await page.getByTestId('item-delete-dialog-confirm').click();
	await expect(page.getByTestId('items-notice')).toHaveText('„Latte“ wurde gelöscht.');
	await shots(page, 'artikel-geloescht');
	await expect(page.getByTestId('item-row')).toHaveCount(1);
});

test('articles: loading, error and view-only', async ({ page, context }) => {
	await bootstrap(page, context);
	await seed(page, [board]);
	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route('**/api/v1/tenants/*/invoice/items*', async (route) => {
		await held;
		await route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"code":"internal","status":500,"title":"Fehler"}' });
	});
	await page.goto('/invoice/items');
	await expect(page.getByTestId('items-loading')).toBeAttached();
	await shots(page, 'artikel-laedt');
	release();
	await expect(page.getByTestId('items-error')).toContainText('Die Artikel konnten nicht geladen werden.');
	await shots(page, 'artikel-fehler');
	await page.unroute('**/api/v1/tenants/*/invoice/items*');
	await page.getByTestId('items-error').getByRole('button').click();
	await expect(page.getByTestId('item-row')).toHaveCount(1);

	await helper(page, 'role', { role: 'member' });
	await page.goto('/invoice/items');
	await expect(page.getByTestId('item-row')).toHaveCount(1);
	await expect(page.getByTestId('item-new')).toHaveCount(0);
	await shots(page, 'artikel-liste-nur-ansicht');
	await page.getByRole('link', { name: 'Brett Eiche ansehen' }).click();
	await expect(page.getByTestId('page-lead')).toHaveText('Anlegen und ändern dürfen nur Buchhaltung und Inhaber.');
	await expect(page.getByTestId('item-save')).toHaveCount(0);
	await expect(page.getByTestId('item-delete')).toHaveCount(0);
	await shots(page, 'artikel-nur-ansicht');
	await page.goto('/invoice/items/new');
	await expect(page.getByTestId('invoice-no-access')).toBeVisible();

	await helper(page, 'role', { role: 'owner' });
	await helper(page, 'invoice/deny-masters', { deny: true });
	await page.goto('/invoice/items');
	await expect(page.getByTestId('invoice-no-access')).toBeVisible();
	await shots(page, 'artikel-ohne-recht');
});

test('insert an article while writing a document', async ({ page, context }) => {
	await bootstrap(page, context);
	await helper(page, 'contacts', { contacts: [{ name: 'Beispiel Verlag GmbH', addresses: [] }], clear: true });
	await seed(page, [board, advice, { name: 'Altbestand', unit_price: '1.0000', tax_rate: '19.0000', active: false }]);
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-option')).toHaveCount(2);
	await shots(page, 'einfuegen-auswahl');
	await page.getByTestId('item-picker-search').fill('brett');
	await expect(page.getByTestId('item-option')).toHaveCount(1);
	await page.getByRole('button', { name: 'Brett Eiche einfügen' }).click();

	// the empty first line takes the article, the window stays open for the next one
	await expect(page.getByTestId('item-inserted')).toHaveText('„Brett Eiche“ eingefügt, jetzt 1× im Beleg.');
	await expect(page.getByTestId('invoice-line')).toHaveCount(1);
	await page.getByTestId('item-picker-search').fill('');
	// a gross price goes in without the tax, because the document counts net; the window says so before the click
	await expect(page.getByTestId('item-option').filter({ hasText: 'Beratung' })).toContainText('119,00 € brutto, im Beleg 100,00 € netto');
	// the line under the name is price and unit, as drawn; the number is for searching
	await expect(page.getByTestId('item-option').filter({ hasText: 'Brett Eiche' })).not.toContainText('B-1');
	await page.getByRole('button', { name: 'Beratung einfügen' }).click();
	await page.getByRole('button', { name: 'Beratung einfügen' }).click();
	await expect(page.getByTestId('item-inserted')).toHaveText('„Beratung“ eingefügt, jetzt 2× im Beleg.');
	await expect(page.getByTestId('item-option').filter({ hasText: 'Beratung' })).toContainText('2× im Beleg');
	await shots(page, 'einfuegen-auswahl-mehrfach');
	await page.getByRole('button', { name: 'Fertig' }).click();

	await expect(page.getByTestId('invoice-line')).toHaveCount(3);
	await expect(page.getByTestId('invoice-line-description').first()).toHaveValue('Brett Eiche\nGehobelt, 24 mm');
	await expect(page.getByTestId('invoice-line-price').first()).toHaveValue('12,5');
	await expect(page.getByTestId('invoice-line-unit').first()).toHaveValue('m');
	await expect(page.getByTestId('invoice-line-price').nth(1)).toHaveValue('100');
	await expect(page.getByTestId('invoice-line-quantity').nth(2)).toBeFocused();
	await shots(page, 'einfuegen-positionen');

	// a missing article is created in the window and goes straight into the document
	await page.getByTestId('invoice-item-insert').click();
	await page.getByTestId('item-picker-new').click();
	await expect(page.getByTestId('item-name')).toBeFocused();
	await page.getByTestId('item-picker-back').click();
	await expect(page.getByTestId('item-picker-new')).toBeFocused();
	await page.getByTestId('item-picker-new').click();
	await page.getByTestId('item-name').fill('Anfahrt');
	await page.getByTestId('item-picker-back').click();
	await page.getByTestId('item-picker-back-dialog-cancel').click();
	await expect(page.getByTestId('item-name')).toHaveValue('Anfahrt');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-price-error')).toBeVisible();
	await page.getByTestId('item-price').fill('0,60');
	await shots(page, 'einfuegen-neu');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-inserted')).toHaveText('„Anfahrt“ eingefügt, jetzt 1× im Beleg.');
	await page.getByRole('button', { name: 'Fertig' }).click();
	await expect(page.getByTestId('invoice-line')).toHaveCount(4);
	await expect(page.getByTestId('invoice-line-description').nth(3)).toHaveValue('Anfahrt');

	await page.getByTestId('invoice-contact').click();
	await page.getByTestId('customer-option').first().click();
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-detail-lines')).toContainText('Anfahrt');
	await expect(page.getByText('Dieser Kunde wurde gelöscht')).toHaveCount(0);
	await shots(page, 'angebot-gespeichert');

	// an article that stands in a document stays: the page says why and offers to stop offering it
	await page.goto('/invoice/items');
	await page.getByRole('link', { name: 'Brett Eiche bearbeiten' }).click();
	await page.getByTestId('item-delete').click();
	await page.getByTestId('item-delete-dialog-confirm').click();
	await expect(page.getByTestId('item-inuse')).toContainText('Der Artikel steht in Belegen und bleibt deshalb erhalten.');
});

test('insert: no articles yet', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-picker-empty')).toContainText('Noch keine Artikel');
	await expect(page.getByTestId('item-picker-new')).toBeVisible();
	await shots(page, 'einfuegen-leer');

	await helper(page, 'role', { role: 'member' });
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-picker-write')).toBeVisible();
	await shots(page, 'einfuegen-leer-ohne-recht');
	await helper(page, 'role', { role: 'owner' });
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-item-insert').click();

	// only hidden articles: the window says so instead of "none"
	await seed(page, [{ name: 'Altbestand', unit_price: '1.0000', tax_rate: '19.0000', active: false }]);
	await page.getByRole('button', { name: 'Fertig' }).click();
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-picker-empty')).toContainText('Wird nicht angeboten');
	await shots(page, 'einfuegen-abgeschaltet');

	// without the right to create articles there is still a way on: write the line yourself
	await helper(page, 'role', { role: 'member' });
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-picker-new')).toHaveCount(0);
	await shots(page, 'einfuegen-ohne-recht');
	await page.getByTestId('item-picker-write').click();
	await expect(page.getByTestId('item-sheet')).toBeHidden();
	await expect(page.getByTestId('invoice-line-description')).toBeFocused();
});

test('the other states: full list, failures at the page and in the window', async ({ page, context }) => {
	test.setTimeout(120_000);
	await bootstrap(page, context);
	const many = Array.from({ length: 12 }, (_, i) => ({ name: `Position ${i + 1}`, sku: `P-${i + 1}`, unit: 'Stk.', unit_price: '1234.5000', tax_rate: '19.0000' }));
	await seed(page, [{ name: 'Broschüre Sonderformat mit sehr langem Namen, Fadenheftung und geprägtem Umschlag', sku: 'BR-SONDERFORMAT-000000000001', unit: 'pauschal', unit_price: '4.7500', tax_rate: '7.0000' }, ...many]);
	await page.goto('/invoice/items');
	await expect(page.getByTestId('item-row')).toHaveCount(13);
	await shots(page, 'artikel-voll');
	await page.getByTestId('items-search').fill('xyz');
	await expect(page.getByTestId('items-no-hit')).toContainText('Nichts passt zu Suche und Filter.');
	await shots(page, 'artikel-kein-treffer');

	const one = '**/api/v1/tenants/*/invoice/items/*';
	const problem = (status: number, code: string) => ({ status, contentType: 'application/problem+json', body: JSON.stringify({ code, status, title: 'Fehler' }) });
	await page.getByTestId('items-search').fill('');
	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(one, async (route) => {
		await held;
		await route.fulfill(problem(500, 'internal_error'));
	});
	await page.getByRole('link', { name: 'Position 1 bearbeiten' }).click();
	await expect(page.getByTestId('item-loading')).toBeAttached();
	await shots(page, 'artikel-einzeln-laedt');
	release();
	await expect(page.getByTestId('item-error')).toContainText('Der Artikel konnte nicht geladen werden.');
	await shots(page, 'artikel-einzeln-fehler');
	await page.unroute(one);
	await page.getByTestId('item-error').getByRole('button').click();
	await expect(page.getByTestId('item-form')).toBeVisible();

	await page.route(one, (route) => (route.request().method() === 'PATCH' ? route.fulfill(problem(500, 'internal_error')) : route.request().method() === 'DELETE' ? route.fulfill(problem(409, 'conflict')) : route.fallback()));
	await page.getByTestId('item-price').fill('2');
	await page.getByTestId('item-save').click();
	await expect(page.getByTestId('item-form')).toContainText('Nicht gespeichert. Serverfehler. Bitte versuche es gleich noch einmal.');
	await shots(page, 'artikel-speichern-fehler');
	await page.getByTestId('item-delete').click();
	await page.getByTestId('item-delete-dialog-confirm').click();
	// the dialog closes, the page says why and offers the way out
	await expect(page.getByTestId('item-delete-dialog')).toBeHidden();
	await expect(page.getByTestId('item-inuse')).toContainText('Der Artikel steht in Belegen und bleibt deshalb erhalten.');
	// the failed save from before is not what this is about any more
	await expect(page.getByTestId('item-form')).not.toContainText('Nicht gespeichert.');
	await shots(page, 'artikel-loeschen-geht-nicht');
	await page.unroute(one);
	await page.getByTestId('item-inuse').getByRole('button', { name: 'Nicht mehr anbieten' }).click();
	await expect(page.getByTestId('items-notice')).toHaveText('Gespeichert.');
	await expect(page.getByTestId('item-row').filter({ has: page.getByRole('rowheader', { name: /^Position 1 / }) })).toContainText('Wird nicht angeboten');

	const list = '**/api/v1/tenants/*/invoice/items?*';
	await page.goto('/invoice/new?kind=quote');
	let open = () => {};
	const waiting = new Promise<void>((resolve) => (open = resolve));
	await page.route(list, async (route) => {
		await waiting;
		await route.fulfill(problem(500, 'internal_error'));
	});
	await page.getByTestId('invoice-item-insert').click();
	await expect(page.getByTestId('item-sheet')).toContainText('Artikel werden geladen');
	await shots(page, 'einfuegen-laedt');
	open();
	await expect(page.getByTestId('item-picker-error')).toBeVisible();
	await shots(page, 'einfuegen-fehler');
});
