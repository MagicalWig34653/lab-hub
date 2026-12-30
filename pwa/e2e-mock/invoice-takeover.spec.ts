import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { totalsZip, zip, type Store } from '../e2e/totals-store';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Page "Kunden übernehmen" (card 2197CF55) against the mock backend. Synthetic data only.
// E2E_SCREENSHOT_DIR=<dir> writes the states light and dark, desktop (1280), tablet (820) and phone (390).
const shotDir = process.env.E2E_SCREENSHOT_DIR;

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
const customer = (n: number, company: string) => ({ uniqueID: `c-${n}`, company, isClient: 1 });
const article = (n: number, title: string, extra = {}) => ({ uniqueID: `i-${n}`, title, price: 12.5, ...extra });
const choose = (page: Page, content: Store | Buffer) =>
	page.getByTestId('takeover-file').setInputFiles({ name: 'Beispiel.totalsdb3.zip', mimeType: 'application/zip', buffer: Buffer.isBuffer(content) ? content : totalsZip(content) });

async function shots(page: Page, name: string) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
	await page.setViewportSize({ width: 390, height: 844 });
	expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), `${name}: no sideways scrolling`).toBeLessThanOrEqual(0);
	for (const colorScheme of shotDir ? (['light', 'dark'] as const) : []) {
		await page.emulateMedia({ colorScheme });
		for (const [device, width, height] of [['handy', 390, 844], ['tablet', 820, 1180], ['rechner', 1280, 800]] as const) {
			await page.setViewportSize({ width, height });
			// the side bar slides in after the change of width
			await page.waitForTimeout(400);
			// as high as the page: a full-page picture would put the bar of the phone across the content
			await page.setViewportSize({ width, height: Math.max(height, await page.evaluate(() => document.documentElement.scrollHeight)) });
			await page.screenshot({ path: `${shotDir}/${name}-${device}-${colorScheme}.png`, fullPage: true, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('take over: preview first, tax rate for articles without one, then only new ones on repeating', async ({ page, context }) => {
	await bootstrap(page, context);
	await helper(page, 'contacts', { contacts: [{ name: 'Beispiel Verlag GmbH', addresses: [] }], clear: true });
	await page.goto('/invoice/customers');
	// one way in, also with customers in the list
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await expect(page.getByTestId('customers-take-over')).toHaveCount(1);
	await shots(page, 'uebernahme-einstieg-liste');
	await page.getByTestId('customers-take-over').click();
	await expect(page.getByTestId('takeover-how')).toContainText('Komprimieren');
	await expect(page.getByTestId('takeover-title')).toHaveText('Kunden übernehmen');
	await shots(page, 'uebernahme-datei');

	await choose(page, {
		Client: [customer(1, 'Birkenhof GmbH'), customer(2, ''), customer(3, 'Beispiel Verlag GmbH'), customer(4, 'Falsch AG')],
		ClientContact: [{ firstName: 'Kim', lastName: 'Muster', client: 2 }],
		Address: [{ zip: '12345', city: 'Beispielort', client: 1 }, { zip: '12345 Beispielort, Hinterhaus', client: 4 }],
		Item: [article(1, 'Brett', { tax: 19 }), article(2, 'Kleinteil')]
	});
	const preview = page.getByTestId('takeover-preview');
	await expect(preview).toContainText('Noch ist nichts gespeichert.');
	await expect(page.getByTestId('takeover-customers')).toHaveText(/2 neu\s*1 mit vorhandenen verbunden\s*1 nicht übernehmbar/);
	await expect(page.getByTestId('takeover-items')).toHaveText(/1 neu\s*1 nicht übernehmbar/);
	await expect(page.getByTestId('takeover-note-rejected')).toContainText('Falsch AG: Anschrift ungültig');
	// both groups that stay behind carry the word of the counters above
	await expect(page.getByTestId('takeover-note-rejected')).toContainText('Nicht übernehmbar: Angabe ungültig (1)');
	await expect(page.getByTestId('takeover-note-tax_rate_missing')).toContainText('Nicht übernehmbar: Artikel ohne Steuersatz (1)');
	await shots(page, 'uebernahme-vorschau');
	await page.getByTestId('takeover-tax').selectOption('19');
	await expect(page.getByTestId('takeover-items')).toHaveText(/2 neu/);
	await expect(page.getByTestId('takeover-note-tax_rate_missing')).toHaveCount(0);

	await page.getByTestId('takeover-take').click();
	await expect(page.getByTestId('takeover-done')).toContainText('Übernahme fertig');
	await expect(page.getByTestId('takeover-items-hint')).toContainText('Für Artikel gibt es hier noch keine Seite.');
	await expect(page.getByRole('heading', { name: 'Übernahme fertig' })).toBeFocused();
	await shots(page, 'uebernahme-fertig');
	await page.getByTestId('takeover-to-customers').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(3);

	// the same file again: nothing new, nothing twice; a newer file brings only the new customer
	await page.getByTestId('customers-take-over').click();
	await choose(page, { Client: [customer(1, 'Birkenhof GmbH')], Item: [article(1, 'Brett')] });
	await expect(page.getByTestId('takeover-nothing')).toBeVisible();
	await expect(page.getByTestId('takeover-take')).toHaveCount(0);
	await choose(page, { Client: [customer(1, 'Birkenhof GmbH'), customer(5, 'Neu dabei OHG')], Item: [article(3, 'Ohne Satz')] });
	await expect(page.getByTestId('takeover-customers')).toHaveText(/1 neu\s*1 schon übernommen/);
	await page.getByTestId('takeover-take').click();
	// the choice is gone on the last page, so the hint says how to get the article after all
	await expect(page.getByTestId('takeover-done')).toBeVisible();
	await page.getByTestId('takeover-note-tax_rate_missing').locator('summary').click();
	await expect(page.getByTestId('takeover-note-tax_rate_missing')).toContainText('Wähle dieselbe Datei noch einmal');
	await page.getByTestId('takeover-to-customers').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(4);
});

test('take over: foreign, empty and failing files are explained, nothing is written', async ({ page, context }) => {
	await bootstrap(page, context);
	await helper(page, 'contacts', { contacts: [], clear: true });
	await page.goto('/invoice/customers');
	await expect(page.getByTestId('customers-empty')).toBeVisible();
	await shots(page, 'uebernahme-einstieg-leer');
	await page.getByTestId('customers-take-over').click();
	const error = page.getByTestId('takeover-error');
	for (const foreign of [Buffer.from('Name;Ort\nBeispiel;Ort'), zip({ 'kunden.csv': Buffer.from('Name;Ort') })]) {
		await choose(page, foreign);
		await expect(error).toContainText('In dieser Datei ist keine Totals-Datenbank.');
	}
	await shots(page, 'uebernahme-falsche-datei');
	await choose(page, {});
	await expect(error).toContainText('keine Kunden und keine Artikel');
	await choose(page, { Client: Array.from({ length: 10_001 }, (_, n) => customer(n, `Kunde ${n}`)) });
	await expect(error).toContainText('höchstens 10.000');
	await expect(page.getByTestId('takeover-retry')).toHaveCount(0);

	const route = '**/invoice/takeover';
	await page.route(route, (r) => r.abort());
	await choose(page, { Client: [customer(1, 'Birkenhof GmbH')] });
	await expect(error).toContainText('Die Vorschau hat nicht geklappt. Es wurde nichts übernommen.');
	// one card: trying again is the main action
	await expect(page.getByTestId('takeover-choose')).toHaveCount(1);
	await expect(page.getByTestId('takeover-how')).toHaveCount(0);
	await shots(page, 'uebernahme-fehler');
	await page.unroute(route);
	await page.getByTestId('takeover-retry').click();
	await expect(page.getByTestId('takeover-customers')).toContainText('1 neu');

	// the preview stays when taking over fails
	await page.route(route, (r) => r.abort());
	await page.getByTestId('takeover-take').click();
	await expect(error).toContainText('Es wurde nichts gespeichert.');
	await page.unroute(route);
	await page.getByTestId('takeover-take').click();
	await expect(page.getByTestId('takeover-done')).toBeVisible();

	// someone who may only look does not see the way in, and the address leads to an explanation
	await helper(page, 'role', { role: 'tax_advisor' });
	await page.goto('/invoice/customers');
	await expect(page.getByTestId('customer-row')).toHaveCount(1);
	await expect(page.getByTestId('customers-take-over')).toHaveCount(0);
	await page.goto('/invoice/customers/import');
	await expect(page.getByTestId('invoice-no-access')).toBeVisible();
});
