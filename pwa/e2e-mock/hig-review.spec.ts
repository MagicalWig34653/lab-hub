import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Locator, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';
import { chooseCustomer } from '../e2e/choose-customer';

// Card 5E53F1F6: findings of the HIG review.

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
	for (const module of ['dms', 'invoice']) {
		await page.goto('/settings/modules');
		await page.getByTestId(`module-toggle-${module}`).click();
		await expect(page.getByTestId(`nav-${module}`)).toBeAttached();
	}
}

test('HIG-1 API token permissions are named in plain words, in the choice and in the list', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms/tokens');
	await expect(page.getByTestId('token-scope')).not.toContainText('dms.');
	for (const [value, name] of [['upload', 'Upload'], ['bridge', 'Bridge'], ['mcp', 'KI']]) {
		await page.getByTestId('token-scope').selectOption(value);
		await page.getByTestId('token-name').fill(name);
		await page.getByTestId('token-create').click();
		await expect(page.getByTestId('token-row').filter({ hasText: name })).toBeVisible();
	}
	await expect(page.getByTestId('tokens-table')).not.toContainText('dms.');
	await expect(page.getByTestId('token-row').filter({ hasText: 'Upload' })).toContainText('Dokumente hochladen');
	await expect(page.getByTestId('token-row').filter({ hasText: 'Bridge' })).toContainText('Scan-Bridge');
	await expect(page.getByTestId('token-row').filter({ hasText: 'KI' })).toContainText('KI-Client');
});

test('HIG-2 the tick after saving sits on the corner of the button, clear of its label', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms/tokens');
	await page.getByTestId('token-name').fill('Upload');
	const create = page.getByTestId('token-create');
	await create.click();
	await expect(create).toHaveAttribute('data-done', 'ok');
	const tick = await create.evaluate((el) => {
		const style = getComputedStyle(el, '::after');
		return { top: parseFloat(style.top), right: parseFloat(style.right) };
	});
	expect(tick.top).toBeLessThan(0);
	expect(tick.right).toBeLessThan(0);
});

test('HIG-3 on a phone the header shows the company in full next to the menu button', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.setViewportSize({ width: 360, height: 780 });
	for (const path of ['/dms/scanner', '/invoice/masters', '/settings/security']) {
		await page.goto(path);
		await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
		const company = page.getByTestId('tenant-switch').or(page.getByTestId('tenant-name'));
		await expect(company).toBeVisible();
		expect(await company.evaluate((el) => el.scrollWidth <= el.clientWidth), path).toBe(true);
		expect((await page.locator('header').boundingBox())!.height, path).toBeLessThanOrEqual(64);
	}
});

test('HIG-4 sources: only one of the two add buttons is the highlighted one', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms/sources');
	await expect(page.getByTestId('source-new-mail')).toHaveAttribute('data-variant', 'default');
	await expect(page.getByTestId('source-new-folder')).toHaveAttribute('data-variant', 'outline');
});

test('HIG-5 a new foreign order without a finalized order leads on to the documents', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice/foreign-orders/new');
	await page.getByTestId('fo-no-order-link').click();
	await expect(page).toHaveURL(/\/invoice$/);
});

test('HIG-6 on phone and tablet checkboxes and document links are at least 28 px to hit', async ({ page, context, request }) => {
	await bootstrap(page, context);
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Mietvertrag Muster' } })).status()).toBe(204);
	const height = (testid: string) => page.getByTestId(testid).first().evaluate((el) => (el.closest('label') ?? el).getBoundingClientRect().height);
	for (const width of [390, 820]) {
		await page.setViewportSize({ width, height: 900 });
		await page.goto('/dms');
		expect(await height('dms-row-select'), `select ${width}`).toBeGreaterThanOrEqual(28);
		expect((await page.getByRole('link', { name: 'Mietvertrag Muster', exact: true }).boundingBox())!.height, `title ${width}`).toBeGreaterThanOrEqual(28);
		await page.goto('/settings/documents');
		expect(await height('docset-ocr'), `ocr ${width}`).toBeGreaterThanOrEqual(28);
		await page.goto('/settings/backup');
		expect(await height('backup-part-base'), `backup ${width}`).toBeGreaterThanOrEqual(28);
	}
});

test('HIG-7 one open suggestion is counted in the singular', async ({ page, context, request }) => {
	await bootstrap(page, context);
	const data = { count: 1, title: 'Rechnung Muster', extraction: { kind: 'invoice', amount: '10.00' }, suggest: true };
	expect((await request.post('/api/__mock/dms/seed', { data })).status()).toBe(204);
	await page.goto('/dms/review');
	await expect(page.getByTestId('review-count')).toHaveText('1 offener Vorschlag');
});

test('HIG-8 on phone and tablet the way back and the tag checkboxes of a document are at least 28 px to hit', async ({ page, context, request }) => {
	await bootstrap(page, context);
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Mietvertrag Muster' } })).status()).toBe(204);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms');
	await page.getByRole('link', { name: 'Mietvertrag Muster', exact: true }).click();
	expect((await page.getByTestId('dms-back').boundingBox())!.height).toBeGreaterThanOrEqual(28);
	const tag = page.locator('[data-testid^="dms-edit-tag-"]').first();
	expect(await tag.evaluate((el) => el.closest('label')!.getBoundingClientRect().height)).toBeGreaterThanOrEqual(28);
});

test('HIG-9 the inbox stays usable when several of its requests fail the same way, and says what to do', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route(/\/api\/v1\/tenants\/[^/]+\/dms\/(documents|suggestions|sources)\b/, (route) =>
		route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ status: 500, code: 'internal' }) })
	);
	await page.goto('/dms/inbox');
	await expect(page.getByRole('heading', { level: 1 })).toHaveText('Eingang');
	await expect(page.getByRole('alert').filter({ hasText: 'Bitte versuche es gleich noch einmal.' }).first()).toBeVisible();
	// the crash replaced the whole page with the status number
	await expect(page.getByRole('main')).toContainText('Hochladen');
});

test('HIG-10 the list of documents on a phone shows state, a localized amount and a singular count', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/invoice');
	await page.getByTestId('invoice-new-order_confirmation').click();
	await chooseCustomer(page, 'Muster GmbH');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill('Flyer A5');
	await page.getByTestId('invoice-line-price').fill('1000');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/invoice');
	await expect(page.getByTestId('invoice-count')).toHaveText('1 Beleg');
	await expect(page.getByTestId('invoice-row')).toContainText('1.190,00');
	await expect(page.getByTestId('invoice-state')).toBeInViewport({ ratio: 1 });
});

const SERVER_ERROR = { status: 500, contentType: 'application/problem+json', body: JSON.stringify({ status: 500, code: 'internal' }) };
/** Every data request of a page, but not the ones the shell needs to show the page at all. */
const PAGE_DATA = /\/api\/v1\/(tenants\/[^/]+\/(?!modules\b|members\b)[a-z]|system\/|auth\/api-tokens|me\/passkeys|auth\/sessions)/;
const EMPTY_TEXT = /Noch keine|Noch nichts|Alles erledigt|Keine |\b0 (Belege|Dokumente|offene)|Es gibt noch keine|Lade …/;

test('HIG-11 a page that cannot load says so, offers a retry and claims nothing about its content', async ({ page, context }) => {
	test.setTimeout(120_000);
	await bootstrap(page, context);
	const paths = [
		'/dms/inbox', '/dms/review', '/dms/duplicates', '/dms/trash', '/dms/rules', '/dms/masters', '/dms/sources', '/dms/tokens', '/dms/integrity', '/dms/exports', '/dms/imports',
		'/invoice', '/invoice/foreign-orders', '/invoice/foreign-orders/new', '/settings/security', '/settings/sessions', '/settings/devices', '/settings/members'
	];
	for (const path of paths) {
		// the members list is tenant data too, the other pages keep the list of memberships
		const data = path === '/settings/members' ? /\/api\/v1\/tenants\/[^/]+\/members/ : path === '/settings/devices' ? /\/api\/v1\/auth\/devices/ : PAGE_DATA;
		await page.route(data, (route) => route.fulfill(SERVER_ERROR));
		await page.goto(path);
		const retry = page.getByTestId('error-retry').first();
		await expect.soft(retry, path).toBeVisible();
		await expect.soft(page.getByRole('main'), path).not.toContainText(EMPTY_TEXT, { useInnerText: true });
		await expect.soft(page.getByRole('main').locator('table'), path).toHaveCount(0);
		await page.unroute(data);
		if (await retry.isVisible()) {
			await retry.click();
			await expect.soft(page.getByTestId('error-banner'), path).toHaveCount(0);
		}
	}
});

test('HIG-12 when the workspace cannot load, no page claims a missing permission or keeps loading', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route(/\/api\/v1\/tenants\/[^/]+(\/modules)?$/, (route) => route.fulfill(SERVER_ERROR));
	for (const path of ['/settings/members', '/settings/documents', '/settings/modules', '/dms/inbox', '/invoice']) {
		await page.goto(path);
		await expect.soft(page.getByRole('button', { name: 'Erneut versuchen' }), path).toBeVisible();
		await expect.soft(page.getByRole('main'), path).not.toContainText(/fehlt die Berechtigung|Lade …/);
	}
});

test('HIG-13 loading shows placeholders and no count of something not yet known', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route(PAGE_DATA, () => new Promise<void>(() => {}));
	for (const path of ['/invoice', '/dms/review', '/dms/inbox', '/dms/tokens']) {
		await page.goto(path);
		await expect.soft(page.getByTestId('skeleton').or(page.getByTestId('invoice-loading')), path).toBeVisible();
		await expect.soft(page.getByRole('main'), path).not.toContainText(/0 offene/, { useInnerText: true });
	}
});

/** WCAG contrast of an element's text on the first opaque background behind it. */
const contrast = (el: Element) => {
	const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!;
	const rgb = (color: string) => {
		ctx.clearRect(0, 0, 1, 1);
		ctx.fillStyle = color;
		ctx.fillRect(0, 0, 1, 1);
		return ctx.getImageData(0, 0, 1, 1).data;
	};
	const luminance = (c: Uint8ClampedArray) =>
		[c[0], c[1], c[2]].map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4)).reduce((sum, v, i) => sum + v * [0.2126, 0.7152, 0.0722][i], 0);
	let node: Element | null = el;
	while (node && rgb(getComputedStyle(node).backgroundColor)[3] < 250) node = node.parentElement;
	const a = luminance(rgb(getComputedStyle(el).color));
	const b = luminance(rgb(getComputedStyle(node ?? document.body).backgroundColor));
	return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
};

test('HIG-14 the way to the documents from an empty foreign order form is readable', async ({ page, context }) => {
	await bootstrap(page, context);
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		await page.goto('/invoice/foreign-orders/new');
		expect(await page.getByTestId('fo-no-order-link').evaluate(contrast), scheme).toBeGreaterThanOrEqual(4.5);
	}
});

test('HIG-15 links and filter boxes on phone and tablet are at least 28 px high', async ({ page, context }) => {
	await bootstrap(page, context);
	const data = { count: 1, title: 'Rechnung Muster', extraction: { kind: 'invoice', amount: '119.00', due_date: '2026-12-26', reference: 'R-1' } };
	expect((await page.request.post('/api/__mock/dms/seed', { data })).status()).toBe(204);
	await page.setViewportSize({ width: 820, height: 1180 });
	const tall = async (name: string, locator: Locator) => expect.soft((await locator.boundingBox())?.height ?? 0, name).toBeGreaterThanOrEqual(28);
	await page.goto('/dms/inbox');
	await tall('inbox document', page.getByTestId('inbox-recent-item').first().getByRole('link'));
	await page.goto('/dms/tokens');
	await tall('tokens to scanner', page.getByTestId('tokens-to-scanner'));
	await page.goto('/invoice/foreign-orders/new');
	await tall('to documents', page.getByTestId('fo-no-order-link'));
	await page.goto('/dms');

	await tall('filter box', page.locator('label').filter({ hasText: 'Papierkorb' }).first());
	await page.goto('/invoice');
	await page.getByTestId('invoice-new-order_confirmation').click();
	await chooseCustomer(page, 'Muster GmbH');
	await page.getByTestId('invoice-delivery-date').fill('2026-12-15');
	await page.getByTestId('invoice-line-description').fill('Flyer A5');
	await page.getByTestId('invoice-line-price').fill('1000');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-finalize')).toBeVisible();
	await page.goto('/invoice');
	await tall('invoice number', page.getByTestId('invoice-open').first());
});

test('HIG-16 singular counts, and no keyboard hint or cut-off search hint on a phone', async ({ page, context }) => {
	await bootstrap(page, context);
	const data = { count: 1, title: 'Rechnung Muster', extraction: { kind: 'invoice', amount: '119.00', due_date: '2026-12-26', reference: 'R-1' }, suggest: true };
	expect((await page.request.post('/api/__mock/dms/seed', { data })).status()).toBe(204);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms');
	await expect.soft(page.getByRole('main')).not.toContainText('1 Dokumente');
	const cut = await page.getByRole('searchbox').evaluate((input: HTMLInputElement) => {
		const ctx = document.createElement('canvas').getContext('2d')!;
		const style = getComputedStyle(input);
		ctx.font = `${style.fontSize} ${style.fontFamily}`;
		return ctx.measureText(input.placeholder).width - (input.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight));
	});
	expect.soft(cut, 'placeholder overflow in px').toBeLessThanOrEqual(0);
	await page.goto('/dms/review');
	await expect.soft(page.getByTestId('review-shortcuts')).toBeHidden();
});

test('HIG-17 a document, the security page and the bin keep a way on', async ({ page, context }) => {
	await bootstrap(page, context);
	expect((await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Altes Angebot', trashed: true } })).status()).toBe(204);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms/trash');
	expect((await page.getByTestId('trash-doc-title').boundingBox())?.height ?? 0).toBeGreaterThanOrEqual(28);
	await page.route(/\/api\/v1\/me\/(recovery-codes|account-events)/, (route) => route.fulfill(SERVER_ERROR));
	await page.goto('/settings/security');
	await expect.soft(page.getByRole('main')).not.toContainText('Lade …', { useInnerText: true });
	await expect.soft(page.getByTestId('account-events').getByTestId('error-retry')).toBeVisible();
	await page.route(/\/api\/v1\/tenants\/[^/]+\/invoice\/documents\//, (route) => route.fulfill(SERVER_ERROR));
	await page.goto('/invoice/11111111-1111-4111-8111-111111111111');
	await expect.soft(page.getByTestId('error-retry')).toBeVisible();
});

test('HIG-18 the two documents of a duplicate hint are at least 28 px to hit on a phone', async ({ page, context }) => {
	await bootstrap(page, context);
	const id = '11111111-1111-4111-8111-111111111111';
	const hint = { id, document_id: id, document_title: 'Rechnung', duplicate_of: id, duplicate_of_title: 'Rechnung (Kopie)', method: 'text_hash', score: 0.98, state: 'open', created_at: '2026-12-20T10:00:00Z' };
	await page.route(/\/api\/v1\/tenants\/[^/]+\/dms\/duplicates/, (route) => route.fulfill({ json: { items: [hint], next_cursor: null, total: 1 } }));
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms/duplicates');
	for (const link of ['duplicate-a', 'duplicate-b']) expect((await page.getByTestId(link).boundingBox())?.height ?? 0, link).toBeGreaterThanOrEqual(28);
});

test('HIG-19 the general error page shows no status number and offers a retry', async ({ page }) => {
	await page.goto('/there-is-no-such-page');
	await expect(page.getByTestId('error-retry')).toBeVisible();
	await expect(page.getByRole('alert')).not.toContainText('404');
});
