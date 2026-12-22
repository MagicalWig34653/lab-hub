import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_INVITE_TOKEN, MOCK_SETUP_TOKEN } from '../mock/api';

// Master data UI for document types and number series (card 3E3CDA78) against the mock backend (mock/invoice.ts).
// A fresh tenant starts without types and series like the real backend (`/api/__mock/invoice/fresh`).
// E2E_SCREENSHOT_DIR=<dir> writes pictures light and dark, desktop (1280) and phone (390).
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

async function setUp(page: Page) {
	await page.goto('/invoice/masters');
	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);
}

/** The series list is folded away once types exist (the types table already names each series); open it for series work. */
async function openSeries(page: Page) {
	if (!(await page.getByTestId('series-new').isVisible())) await page.getByTestId('series-toggle').click();
	await expect(page.getByTestId('series-new')).toBeVisible();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

/** Whole page in one picture: the viewport grows to the page height, so the fixed sidebar reaches the bottom too. */
async function shot(page: Page, name: string, { settle = true }: { settle?: boolean } = {}) {
	if (!shotDir) return;
	if (settle) await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	await page.evaluate(() => window.scrollTo(0, 0));
	const size = page.viewportSize()!;
	const height = await page.evaluate(() => document.documentElement.scrollHeight);
	if (height > size.height) await page.setViewportSize({ width: size.width, height });
	await page.screenshot({ path: `${shotDir}/${name}.png`, animations: 'disabled' });
	if (height > size.height) await page.setViewportSize(size);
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
	await expect(page.getByTestId('invoice-masters-title')).toHaveText('Belegtypen und Serien');
	await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
	await expect(page.getByTestId('invoice-nav-masters')).toHaveAttribute('aria-current', 'page');
	await expectNoSeriousA11y(page);

	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('5 Belegtypen mit eigener Nummernserie angelegt.');
	await expect(page.getByTestId('invoice-masters-empty')).toHaveCount(0);
	await expect(page.getByTestId('invoice-setup')).toHaveCount(0);
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	// the types table names the series and its next number, so a second list is not needed at first sight
	await expect(page.getByTestId('type-row').filter({ hasText: 'Angebot' })).toContainText(`Angebote · nächste AN-${year}-0001`);
	await openSeries(page);
	await expect(page.getByTestId('series-row')).toHaveCount(5);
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

	// numbers are issued now: format locked with the reason, delete not offered
	await page.goto('/invoice/masters');
	await openSeries(page);
	const used = page.getByTestId('series-row').filter({ hasText: 'Angebote' });
	await expect(used).toContainText(`AN-${year}-0002`);
	await expect(used).toContainText('Nummern vergeben');
	await expect(used.getByTestId('series-delete')).toHaveCount(0);
	await used.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await expect(page.getByTestId('series-format-locked')).toHaveText(
		'Diese Serie hat schon Nummern vergeben. Das Muster bleibt fest und die Serie lässt sich nicht löschen, damit keine Nummer doppelt vorkommt oder fehlt. Für ein neues Muster lege eine neue Serie an.'
	);
});

test('missing types: the hint names them in one plain sentence, one or several', async ({ page, context }) => {
	await bootstrap(page, context);
	await setUp(page);
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const base = `/api/v1/tenants/${session.memberships[0].tenant_id}/invoice/document-types`;
	const { items } = (await (await context.request.get(base)).json()) as { items: { id: string; kind: string }[] };
	const remove = async (kind: string) => {
		const type = items.find((t) => t.kind === kind)!;
		expect((await context.request.delete(`${base}/${type.id}`, { headers: { 'X-CSRF-Token': session.csrf_token } })).ok()).toBeTruthy();
	};
	const hint = page.getByTestId('invoice-masters-missing').getByRole('paragraph');
	await remove('quote');
	await page.reload();
	await expect(hint).toHaveText('Angebot fehlt noch.');
	for (const kind of ['order_confirmation', 'delivery_note', 'credit_note']) await remove(kind);
	await page.reload();
	await expect(hint).toHaveText('Angebot, Auftrag, Lieferschein und Gutschrift fehlen noch.');
});

test('AK-F6m-2 own series: format check with example, start number locks the format, rename, deactivate, change format and delete', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/masters');
	// the empty page offers the standard set and the own way
	await page.getByTestId('masters-custom').click();
	await expect(page.getByTestId('series-form')).toBeVisible();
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

	// a start number above 1 fixes the format (backend: the counter is set), but no number is issued yet
	await expect(row).toContainText('Erste Nummer festgelegt');
	await expect(row).not.toContainText('Nummern vergeben');
	await expect(row.getByTestId('series-delete')).toHaveCount(0);
	await row.getByTestId('series-edit').click();
	await expect(page.getByTestId('series-format')).toBeDisabled();
	await expect(page.getByTestId('series-format-locked')).toContainText('erste Nummer schon festgelegt');
	await expect(page.getByTestId('series-format-locked')).not.toContainText('vergeben');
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
	await setUp(page);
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

async function memberPage(browser: import('@playwright/test').Browser) {
	const memberContext = await browser.newContext();
	const member = await memberContext.newPage();
	await addVirtualAuthenticator(memberContext, member);
	await member.goto(`/invite/${MOCK_INVITE_TOKEN}`);
	await member.getByLabel('Kennung').fill('mia');
	await member.getByLabel('Anzeigename').fill('Mia Muster');
	await member.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(member).toHaveURL(/\/dashboard$/);
	return { member, memberContext };
}

test('AK-F6m-4 without the manage permission the page is read only and says who may change it', async ({ page, context, browser }) => {
	await bootstrap(page, context);
	await setUp(page);

	const { member, memberContext } = await memberPage(browser);
	await member.goto('/invoice/masters');
	await expect(member.getByTestId('type-row')).toHaveCount(5);
	await expect(member.getByTestId('invoice-masters-readonly')).toBeVisible();
	await member.getByTestId('series-toggle').click();
	await expect(member.getByTestId('series-row')).toHaveCount(5);
	await expect(member.getByTestId('series-row').first()).toBeVisible();
	await expect(member.getByTestId('series-new')).toHaveCount(0);
	await expect(member.getByTestId('type-new')).toHaveCount(0);
	await expect(member.getByTestId('series-edit')).toHaveCount(0);
	await memberContext.close();
});

test('AK-F6m-7 loading, load error with retry and missing read permission each show their own state', async ({ page, context }) => {
	await bootstrap(page, context);
	await setUp(page);

	// loading: the answer is held back until the state was seen
	let release!: () => void;
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route('**/invoice/series*', async (route) => {
		await held;
		await route.continue();
	});
	await page.reload();
	await expect(page.getByTestId('invoice-masters-loading')).toBeVisible();
	release();
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	await expect(page.getByTestId('invoice-masters-loading')).toHaveCount(0);
	await page.unroute('**/invoice/series*');

	// load error: banner and retry, the retry loads the page
	let fail = true;
	await page.route('**/invoice/document-types*', async (route) => {
		if (!fail) return route.continue();
		await route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ code: 'internal_error', title: 'Fehler', status: 500 }) });
	});
	await page.reload();
	// the message says in plain words what did not load and that nothing is lost, no server jargon
	const loadError = page.getByTestId('invoice-masters-load-error');
	await expect(loadError).toContainText('Die Belegtypen und Nummernserien ließen sich gerade nicht laden');
	await expect(loadError).toContainText('nicht verloren');
	await expect(loadError).not.toContainText('Serverfehler');
	await expect(loadError.getByTestId('invoice-masters-retry')).toHaveText('Erneut versuchen');
	await expect(page.getByTestId('types-section')).toHaveCount(0);
	fail = false;
	await page.getByTestId('invoice-masters-retry').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	await expect(loadError).toHaveCount(0);
	await page.unroute('**/invoice/document-types*');

	// no read permission: the entry leaves the sidebar, the page says what is missing and whom to ask
	expect((await page.request.post('/api/__mock/invoice/deny-masters')).status()).toBe(204);
	await page.reload();
	await expect(page.getByTestId('invoice-masters-forbidden')).toContainText('fehlt dir die Berechtigung');
	await expect(page.getByTestId('invoice-masters-forbidden')).toContainText('Inhaber');
	await expect(page.getByTestId('invoice-nav-masters')).toHaveCount(0);
	await expect(page.getByTestId('types-section')).toHaveCount(0);
});

test('AK-F6m-8 empty page shows one hint only, set up page keeps the series folded and the saved note in view', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/masters');
	await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
	// no promise the page cannot keep: the pattern is fixed once the first number is issued
	await expect(page.getByTestId('invoice-masters-empty')).not.toContainText('Namen und Muster');
	await expect(page.getByTestId('invoice-masters-empty')).toContainText('das Muster einer Serie nur, bis die erste Nummer vergeben ist');
	await expect(page.getByTestId('types-section')).toHaveCount(0);
	await expect(page.getByTestId('series-section')).toHaveCount(0);
	await expect(page.getByTestId('types-empty')).toHaveCount(0);
	await expect(page.getByTestId('series-empty')).toHaveCount(0);

	await page.getByTestId('invoice-setup').click();
	await expect(page.getByTestId('type-row')).toHaveCount(5);
	// a type whose name equals its kind does not repeat the kind
	await expect(page.getByTestId('type-row').filter({ hasText: 'Angebot' }).locator('td').first()).toHaveText('Angebot');
	await expect(page.getByTestId('series-new')).toBeHidden();
	await expect(page.getByTestId('series-toggle')).toContainText('Nummernserien (5)');
	await expect(page.getByTestId('types-table')).not.toContainText('aktiv');

	// phone: saving the last row keeps the confirmation on screen
	await page.setViewportSize({ width: 390, height: 844 });
	await page.getByTestId('invoice-masters-status-close').click();
	const last = page.getByTestId('type-row').last();
	await last.getByTestId('type-edit').click();
	await page.getByTestId('type-save').scrollIntoViewIfNeeded();
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('invoice-masters-status')).toHaveText('Gespeichert.');
	await expect(page.getByTestId('invoice-masters-status')).toBeInViewport();
	await expect(page.getByTestId('invoice-masters-to-documents')).toBeInViewport();
	expect(await noHorizontalScroll(page)).toBe(true);
});

test('AK-F6m-9 type form leads to a new series and back, the new series is preselected', async ({ page, context }) => {
	await bootstrap(page, context);
	await setUp(page);
	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Exportrechnung');
	await page.getByTestId('type-kind').selectOption({ label: 'Rechnung' });
	await expect(page.getByTestId('type-no-series')).toBeVisible();
	await page.getByTestId('type-series-new').click();
	await expect(page.getByTestId('type-form')).toHaveCount(0);
	await expect(page.getByTestId('series-form')).toBeVisible();
	await expect(page.getByTestId('series-name')).toBeFocused();
	await page.getByTestId('series-name').fill('Exportrechnungen');
	await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
	await page.getByTestId('series-save').click();
	// back in the type form with its draft and the new series chosen
	await expect(page.getByTestId('type-form')).toBeVisible();
	await expect(page.getByTestId('type-name')).toHaveValue('Exportrechnung');
	await expect(page.getByTestId('type-series').locator('option:checked')).toHaveText('Exportrechnungen');
	await page.getByTestId('type-save').click();
	await expect(page.getByTestId('type-row').filter({ hasText: 'Exportrechnung' })).toContainText(`Exportrechnungen · nächste EX-${year}-001`);

	// cancel in the series form also returns to the type draft
	await page.getByTestId('type-new').click();
	await page.getByTestId('type-name').fill('Proforma');
	await page.getByTestId('type-series-new').click();
	await page.getByTestId('series-cancel').click();
	await expect(page.getByTestId('type-name')).toHaveValue('Proforma');
});

test('AK-F6m-10 wording: no settings that do not exist, German group name in sidebar and breadcrumbs', async ({ page, context }) => {
	await bootstrap(page, context);
	await setUp(page);
	await openSeries(page);
	await page.getByTestId('series-new').click();
	await expect(page.getByTestId('series-format-help')).not.toContainText('{ABBR}');
	await expect(page.getByTestId('series-format-help')).not.toContainText('Einstellungen');
	await expect(page.getByTestId('breadcrumbs')).toContainText('Rechnungen');
	await expect(page.getByTestId('breadcrumbs')).not.toContainText('invoice');
	await expect(page.locator('#app-sidebar')).toContainText('Rechnungen');
});

test('AK-F6m-11 new order without customers and finalize without sender data say what is missing', async ({ page, context }) => {
	await bootstrap(page, context);
	await setUp(page);

	await page.route('**/contacts?*', (route) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ items: [], next_cursor: null }) }));
	await page.getByTestId('nav-invoice').click();
	await page.getByTestId('invoice-new-order_confirmation').click();
	const noContacts = page.getByTestId('invoice-no-contacts');
	await expect(noContacts).toContainText('Noch keine Kunden');
	await expect(noContacts).toContainText('noch nicht anlegen');
	await expect(noContacts).toContainText('LAB hub');
	await expect(noContacts).not.toContainText('lab-hub');
	await expect(page.getByTestId('invoice-form')).toHaveCount(0);
	await page.unroute('**/contacts?*');

	await page.reload();
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-line-description').fill('Druck');
	await page.getByTestId('invoice-line-price').fill('10');
	await page.getByTestId('invoice-save').click();
	await page.route('**/finalize', (route) =>
		route.fulfill({
			status: 422,
			contentType: 'application/problem+json',
			body: JSON.stringify({ code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field: 'settings', code: 'required' }] })
		})
	);
	await page.getByTestId('invoice-finalize').click();
	const sender = page.getByTestId('invoice-missing-sender');
	await expect(sender).toContainText('Absenderdaten');
	await expect(sender).toContainText('noch nicht');
	// the button does not invite a second attempt that fails the same way
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
});

test('AK-F6m-12 overview without types, phone series cell, first number help, sender hint before finalize', async ({ page, context }) => {
	await bootstrap(page, context);
	// fresh tenant: the overview offers only the setup, the empty list does not ask for a quote yet
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-setup-callout')).toBeVisible();
	await expect(page.getByTestId('invoice-empty')).toHaveText('Noch keine Belege.');

	// phone: series name and next number on two lines, no separator dangling at the line end
	await setUp(page);
	const first = page.getByTestId('type-row').first();
	await expect(first.getByTestId('type-series-sep')).toBeVisible();
	await page.setViewportSize({ width: 390, height: 844 });
	await expect(first.getByTestId('type-series-sep')).toBeHidden();
	await page.setViewportSize({ width: 1280, height: 900 });

	// the first number help names both consequences and the way left
	await openSeries(page);
	await page.getByTestId('series-new').click();
	const help = page.locator('#series-start-help');
	await expect(help).toContainText('nicht mehr löschen');
	await expect(help).toContainText('inaktiv');
	await page.getByTestId('series-cancel').click();

	// without sender data the draft says so before any click, and finalize is locked
	expect((await page.request.post('/api/__mock/invoice/no-sender')).status()).toBe(204);
	await page.goto('/invoice/new?kind=quote');
	await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('invoice-line-description').fill('Druck');
	await page.getByTestId('invoice-line-price').fill('10');
	await page.getByTestId('invoice-save').click();
	const sender = page.getByTestId('invoice-missing-sender');
	await expect(sender).toContainText('Absenderdaten');
	await expect(sender).toContainText('LAB hub');
	await expect(sender).not.toContainText('lab-hub');
	await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
});

for (const mode of ['light', 'dark'] as const) {
	test(`AK-F6m-5 pictures and accessibility in ${mode}: every state on desktop and phone`, async ({ page, context, browser }) => {
		test.setTimeout(120_000);
		await page.emulateMedia({ colorScheme: mode });
		const both = async (name: string, options?: { settle?: boolean }) => {
			await page.setViewportSize({ width: 1280, height: 900 });
			await shot(page, `${name}-${mode}`, options);
			await page.setViewportSize({ width: 390, height: 844 });
			expect(await noHorizontalScroll(page)).toBe(true);
			await shot(page, `${name}-handy-${mode}`, options);
			await page.setViewportSize({ width: 1280, height: 900 });
		};
		await page.setViewportSize({ width: 1280, height: 900 });
		await bootstrap(page, context);

		// overview with the setup hint and the empty master data page
		await page.getByTestId('nav-invoice').click();
		await expect(page.getByTestId('invoice-setup-callout')).toBeVisible();
		await both('rechnungen-hinweis');
		await page.goto('/invoice/masters');
		await expect(page.getByTestId('invoice-masters-empty')).toBeVisible();
		await expectNoSeriousA11y(page);
		await both('stammdaten-leer');

		// set up, with the confirmation bar
		await page.getByTestId('invoice-setup').click();
		await expect(page.getByTestId('type-row')).toHaveCount(5);
		await expectNoSeriousA11y(page);
		await both('stammdaten-eingerichtet');
		await page.getByTestId('invoice-masters-status-close').click();

		// new series with a first number above 1 and its row afterwards
		await openSeries(page);
		await page.getByTestId('series-new').click();
		await page.getByTestId('series-name').fill('Exportrechnungen');
		await page.getByTestId('series-format').fill('EX-{YYYY}-{N:3}');
		await page.getByTestId('series-start').fill('5');
		await expectNoSeriousA11y(page);
		await both('stammdaten-serie-neu');
		await page.getByTestId('series-save').click();
		await expect(page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' })).toContainText('Erste Nummer festgelegt');
		await page.getByTestId('invoice-masters-status-close').click();
		await page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' }).getByTestId('series-edit').click();
		await both('stammdaten-serie-erste-nummer');
		await page.getByTestId('series-cancel').click();

		// new type without a series (with the way to a new series), edit a type, delete dialog
		await page.getByTestId('type-new').click();
		await page.getByTestId('type-name').fill('Proforma');
		await expect(page.getByTestId('type-no-series')).toBeVisible();
		await expectNoSeriousA11y(page);
		await both('stammdaten-typ-ohne-serie');
		await page.getByTestId('type-cancel').click();
		await page.getByTestId('type-row').filter({ hasText: 'Rechnung' }).first().getByTestId('type-edit').click();
		await expectNoSeriousA11y(page);
		await both('stammdaten-typ-bearbeiten');
		await page.getByTestId('type-cancel').click();
		await page.getByTestId('series-row').filter({ hasText: 'Exportrechnungen' }).getByTestId('series-edit').click();
		await page.getByTestId('series-cancel').click();
		await page.getByTestId('type-row').filter({ hasText: 'Lieferschein' }).getByTestId('type-delete').click();
		await expect(page.getByRole('dialog')).toBeVisible();
		await both('stammdaten-loeschen');
		await page.getByRole('dialog').getByRole('button', { name: 'Abbrechen' }).click();

		// loading and load error
		let release!: () => void;
		const held = new Promise<void>((resolve) => (release = resolve));
		await page.route('**/invoice/series*', async (route) => {
			await held;
			await route.continue();
		});
		await page.reload();
		await expect(page.getByTestId('invoice-masters-loading')).toBeVisible();
		await both('stammdaten-laden', { settle: false });
		release();
		await expect(page.getByTestId('type-row')).toHaveCount(5);
		await page.unroute('**/invoice/series*');
		await page.route('**/invoice/document-types*', (route) =>
			route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ code: 'internal_error', title: 'Fehler', status: 500 }) })
		);
		await page.reload();
		await expect(page.getByTestId('invoice-masters-load-error')).toBeVisible();
		await expect(page.getByTestId('invoice-masters-retry')).toBeVisible();
		await both('stammdaten-fehler');
		await page.unroute('**/invoice/document-types*');

		// new order without customers, finalize without sender data
		await page.route('**/contacts?*', (route) => route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ items: [], next_cursor: null }) }));
		await page.goto('/invoice/new?kind=order_confirmation');
		await expect(page.getByTestId('invoice-no-contacts')).toBeVisible();
		await expectNoSeriousA11y(page);
		await both('auftrag-ohne-kunden');
		await page.unroute('**/contacts?*');
		await page.reload();
		await page.getByTestId('invoice-contact').selectOption({ label: 'Muster GmbH' });
		await page.getByTestId('invoice-line-description').fill('Druck');
		await page.getByTestId('invoice-line-price').fill('10');
		expect((await page.request.post('/api/__mock/invoice/no-sender')).status()).toBe(204);
		await page.getByTestId('invoice-save').click();
		await expect(page.getByTestId('invoice-missing-sender')).toBeVisible();
		await expect(page.getByTestId('invoice-finalize')).toBeDisabled();
		await expectNoSeriousA11y(page);
		await both('auftrag-ohne-absender');

		// read only (member) and no read permission
		const { member, memberContext } = await memberPage(browser);
		await member.emulateMedia({ colorScheme: mode });
		await member.setViewportSize({ width: 1280, height: 900 });
		await member.goto('/invoice/masters');
		await expect(member.getByTestId('invoice-masters-readonly')).toBeVisible();
		await expectNoSeriousA11y(member);
		await shot(member, `stammdaten-nur-ansicht-${mode}`);
		await member.setViewportSize({ width: 390, height: 844 });
		await shot(member, `stammdaten-nur-ansicht-handy-${mode}`);
		await memberContext.close();
		expect((await page.request.post('/api/__mock/invoice/deny-masters')).status()).toBe(204);
		await page.goto('/invoice/masters');
		await expect(page.getByTestId('invoice-masters-forbidden')).toBeVisible();
		await expectNoSeriousA11y(page);
		await both('stammdaten-ohne-leserecht');
	});
}
