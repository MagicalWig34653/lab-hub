import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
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

test('HIG-3 on a phone the header shows long page names in full', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.setViewportSize({ width: 390, height: 844 });
	for (const path of ['/dms/scanner', '/invoice/masters', '/settings/security']) {
		await page.goto(path);
		const title = page.getByTestId('header-title');
		await expect(title).toBeVisible();
		expect(await title.evaluate((el) => el.scrollWidth <= el.clientWidth && el.scrollHeight <= el.clientHeight + 1), path).toBe(true);
		expect((await page.locator('header').boundingBox())!.height, path).toBeLessThanOrEqual(64);
		// the tenant choice keeps its width, the title gives way
		expect((await page.getByTestId('tenant-switch').boundingBox())!.width, path).toBeGreaterThanOrEqual(147);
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
	await expect(page.getByTestId('inbox-attention')).toBeVisible();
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
