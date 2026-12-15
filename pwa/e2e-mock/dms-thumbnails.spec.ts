import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-PA4 against the mock backend: the document list shows thumbnails (role `thumbnail` via the file route), a placeholder without one,
// light and dark at 390 and 1280 px. Synthetic data only. Pictures go to E2E_SCREENSHOT_DIR when set.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: Parameters<typeof addVirtualAuthenticator>[0]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
}

test('list: thumbnails for processed PDFs, placeholder otherwise, light and dark (AK-PA4-3)', async ({ page, context, request }, testInfo) => {
	await bootstrap(page, context);
	for (const [title, extra] of [
		['Rechnung Alpha', { extraction: { kind: 'invoice', amount: '119.00', reference: 'R-ALPHA' } }],
		['Vertrag Gamma', { extraction: { kind: 'contract', amount: '30.00' } }],
		['Brief Delta', {}],
		['Mail Epsilon', { mail: true }]
	] as const) {
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title, ...extra } })).status()).toBe(204);
	}

	for (const width of [1280, 390]) {
		await page.setViewportSize({ width, height: width === 390 ? 844 : 800 });
		await page.goto('/dms');
		// the mail seed also files its PDF attachment as a document: 5 rows, only the mail has no thumbnail
		await expect(page.getByTestId('dms-row')).toHaveCount(5);
		await expect(page.getByTestId('dms-row-thumb')).toHaveCount(5);
		const images = page.getByTestId('dms-row-thumb-img');
		await expect(images).toHaveCount(4);
		// every image really loaded (the file route answered with an image)
		await expect.poll(() => images.evaluateAll((els) => els.every((el) => (el as HTMLImageElement).complete && (el as HTMLImageElement).naturalWidth > 0))).toBe(true);
		const mail = page.getByTestId('dms-row').filter({ hasText: 'Mail Epsilon (Mail)' });
		await expect(mail.getByTestId('dms-row-thumb')).toBeVisible();
		await expect(mail.getByTestId('dms-row-thumb-img')).toHaveCount(0);
		// decorative: empty alt text, the title link names the document
		await expect(images.first()).toHaveAttribute('alt', '');
		// no horizontal page scroll on the phone
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);

		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			const dir = process.env.E2E_SCREENSHOT_DIR;
			const file = `pa4-list-${scheme}-${width}.png`;
			await page.screenshot({ path: dir ? `${dir}/${file}` : testInfo.outputPath(file), fullPage: true });
		}
		await page.emulateMedia({ colorScheme: 'light' });
	}

	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
});

test('file route: thumbnail only with the read right (AK-PA4-3)', async ({ page, context, request }) => {
	await bootstrap(page, context);
	expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Rechnung Alpha' } })).status()).toBe(204);
	await page.goto('/dms');
	const src = await page.getByTestId('dms-row-thumb-img').first().getAttribute('src');
	expect(src).toContain('role=thumbnail');
	const ok = await page.request.get(src!);
	expect(ok.status()).toBe(200);
	expect(ok.headers()['content-type']).toContain('image/');
	// without a session: no thumbnail
	const anonymous = await request.get(src!, { headers: { cookie: '' } });
	expect([401, 403]).toContain(anonymous.status());
});
