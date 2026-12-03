import AxeBuilder from '@axe-core/playwright';
import { expect, test, type BrowserContext, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_INVITE_TOKEN, MOCK_SETUP_TOKEN } from '../mock/api';

// Master data UI for document types and number series (card 3E3CDA78) against the mock backend (mock/invoice.ts).
// A fresh tenant starts without types and series like the real backend (`/api/__mock/invoice/fresh`).
// E2E_SCREENSHOT_DIR=<dir> writes pictures light and dark, desktop and phone.
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const year = new Date().getFullYear();

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
	expect((await request.post('/api/__mock/invoice/fresh')).status()).toBe(204);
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
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	await page.evaluate(() => window.scrollTo(0, 0));
	await page.screenshot({ path: `${shotDir}/${name}.png`, animations: 'disabled', fullPage: true });
}

const noHorizontalScroll = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth);

test('AK-F6m-1 fresh tenant: the form points to the setup, the standard set creates all types, then a quote can be written', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.getByTestId('nav-invoice').click();
	// overview tells a fresh tenant what to do first
	await expect(page.getByTestId('invoice-setup-callout')).toBeVisible();
	await page.getByTestId('invoice-new-quote').click();
	await expect(page.getByTestId('invoice-no-type')).toBeVisible();
	await page.getByTestId('invoice-setup-link').click();
	await expect(page).toHaveURL(/\/invoice\/masters$/);
	await expect(page.getByTestId('invoice-masters-title')).toHaveText('Belegtypen und Nummernserien');
	await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
	await expect(page.getByTestId('invoice-nav-masters')).toHaveAttribute('aria-current', 'page');
	await expectNoSeriousA11y(page);

	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('5 Belegtypen mit eigener Nummernserie angelegt.');
	await expect(page.getByTestId('invoice-masters-empty')).toHaveCount(0);
	await expect(page.getByTestId('invoice-setup')).toHaveCount(0);
	await expect(page.getByTestId('series-row')).toHaveCount(5);
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	const quoteSeries = page.getByTestId('series-row').filter({ hasText: 'Angebote' });
	await expect(quoteSeries).toContainText('AN-{YYYY}-{N:4}');
	await expect(quoteSeries).toContainText(`AN-${year}-0001`);
	await expect(quoteSeries).toContainText('jedes Jahr neu');
	await expect(page.getByTestId('type-row').filter({ hasText: 'Gutschrift' })).toContainText('Gutschriften');

	// the quote form is usable now and its number comes from the series
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-setup-callout')).toHaveCount(0);
	await page.getByTestId('invoice-new-quote').click();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-line-description').fill('Beratung');
	await page.getByTestId('invoice-line-price').fill('80');
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-detail-title')).toHaveText(`Angebot AN-${year}-0001`);

	// the series is in use now: format locked with the reason, delete not offered
	await page.goto('/invoice/masters');
	const used = page.getByTestId('series-row').filter({ hasText: 'Angebote' });
	await expect(used).toContainText(`AN-${year}-0002`);
	await expect(used).toContainText('Nummern vergeben');
	await expect(used.getByTestId('series-delete')).toHaveCount(0);
	await used.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await expect(page.getByTestId('series-format-locked')).toBeVisible();
});

test('AK-F6m-2 own series: format check with example, start number locks the format, rename, deactivate, change format and delete', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/masters');
	await page.getByTestId('series-new').click();
	await page.getByTestId('series-name').fill('Exportrechnungen');
	await page.getByTestId('series-format').fill('EX-{JAHR}-{N}');
	await expect(page.getByTestId('series-format-error')).toContainText('{JAHR}');
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('series-form')).toBeVisible();
	await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
	await expect(page.getByTestId('series-format-error')).toHaveCount(0);
	await expect(page.getByTestId('series-example')).toHaveText(`EX-${year}-001`);
	await page.getByTestId('series-start').fill('5');
	await expect(page.getByTestId('series-example')).toHaveText(`EX-${year}-005`);
	await expectNoSeriousA11y(page);
	await page.getByTestId('series-save').click();
	const row = page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' });
	await expect(row).toContainText(`EX-${year}-005`);

	// a start number above 1 sets the counter (backend: the series counts as used), so the format is fixed from now on
	await expect(row).toContainText('Nummern vergeben');
	await expect(row.getByTestId('series-delete')).toHaveCount(0);
	await row.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await page.getByTestId('series-name').fill('Export');
	await page.getByTestId('series-active').uncheck();
	await page.getByTestId('series-save').click();
	await expect(page.getByTestId('series-row').filter({ hasText: 'Export' })).toContainText('inaktiv');

	// a series without numbers can still change its format and be deleted
	await page.getByTestId('series-new').click();
	await page.getByTestId('series-name').fill('Testserie');
	await page.getByTestId('series-format').fill('T-{N}');
	await page.getByTestId('series-save').click();
	const plain = page.getByTestId('series-row').filter({ hasText: 'Testserie' });
	await expect(plain).toContainText('läuft immer weiter');
	await plain.getByTestId('series-edit').click();
	await page.getByTestId('series-format').fill('T-{YYYY}-{MM}-{N:2}');
	await page.getByTestId('series-save').click();
	await expect(plain).toContainText('jeden Monat neu');
	await plain.getByTestId('series-delete').click();
	await expect(page.getByRole('dialog')).toContainText('Testserie');
	await page.getByRole('dialog').getByRole('button', { name: 'Nummernserie löschen' }).click();
	await expect(page.getByTestId('series-row').filter({ hasText: 'Testserie' })).toHaveCount(0);
});

test('AK-F6m-3 document types: create with kind and series, warning without series, type in use cannot be deleted', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	await page.reload();
	await expect(page.getByTestId('type-row')).toHaveCount(5);

	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Rechnung Ausland');
	await page.getByTestId('type-kind').selectOption({ label: 'Rechnung' });
	await page.getByTestId('type-series').selectOption({ label: 'Rechnungen' });
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Rechnung Ausland' })).toContainText('Rechnungen');
	// a save without a setup in this visit offers the way to the documents too (phone and desktop alike)
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('Gespeichert.');
	await expect(page.getByTestId('invoice-masters-to-documents')).toHaveAttribute('href', '/invoice');

	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Proforma');
	await page.getByTestId('type-kind').selectOption({ label: 'Rechnung' });
	await expect(page.getByTestId('type-no-series')).toBeVisible();
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Proforma' })).toContainText('keine Nummernserie');

	// a type with documents stays: the error says why and what to do instead
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-new-order_confirmation').click();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-line-description').fill('Druck');
	await page.getByTestId('invoice-line-price').fill('10');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
	await page.goto('/invoice/masters');
	await page.getByTestId('type-row').filter({ hasText: 'Auftrag' }).getByTestId('type-delete').click();
	await page.getByRole('dialog').getByRole('button', { name: 'Belegtyp löschen' }).click();
	await expect(page.getByRole('dialog')).toContainText('wird von Belegen verwendet');
});

test('AK-F6m-4 without the manage permission the page is read only and says who may change it', async ({ page, context, browser }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);

	const memberContext = await browser.newContext();
	const member = await memberContext.newPage();
	await addVirtualAuthenticator(memberContext, member);
	await member.goto(`/invite/${MOCK_INVITE_TOKEN}`);
	await member.getByLabel('Kennung').fill('mia');
	await member.getByLabel('Anzeigename').fill('Mia Muster');
	await member.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(member).toHaveURL(/\/dashboard$/);
	await member.goto('/invoice/masters');
	await expect(member.getByTestId('series-row')).toHaveCount(5);
	await expect(member.getByTestId('invoice-masters-readonly')).toBeVisible();
	await expect(member.getByTestId('series-new')).toHaveCount(0);
	await expect(member.getByTestId('type-new')).toHaveCount(0);
	await expect(member.getByTestId('series-edit')).toHaveCount(0);
	await memberContext.close();
});

for (const mode of ['light', 'dark'] as const) {
	test(`AK-F6m-5 pictures and accessibility in ${mode}: empty, set up, series form, phone`, async ({ page, context }) => {
		await page.emulateMedia({ colorScheme: mode });
		await page.setViewportSize({ width: 1280, height: 900 });
		await bootstrap(page, context);
		await page.goto('/invoice/masters');
		await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
		await expectNoSeriousA11y(page);
		await shot(page, `stammdaten-leer-${mode}`);
		await page.getByTestId('invoice-setup').click();
		await expect(page.getByTestId('type-row')).toHaveCount(5);
		await expectNoSeriousA11y(page);
		await shot(page, `stammdaten-eingerichtet-${mode}`);
		await page.getByTestId('series-new').click();
		await page.getByTestId('series-name').fill('Exportrechnungen');
		await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
		await expectNoSeriousA11y(page);
		await shot(page, `stammdaten-serie-neu-${mode}`);
		await page.setViewportSize({ width: 390, height: 844 });
		expect(await noHorizontalScroll(page)).toBe(true);
		await shot(page, `stammdaten-serie-neu-handy-${mode}`);
		await page.getByTestId('series-cancel').click();
		expect(await noHorizontalScroll(page)).toBe(true);
		await shot(page, `stammdaten-eingerichtet-handy-${mode}`);
	});
}
