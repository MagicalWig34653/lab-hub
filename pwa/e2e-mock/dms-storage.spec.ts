import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Slow or unreachable document store (card 72787880): the user sees what is happening and why, never a finished-looking upload or
// "no preview". Synthetic data only. Pictures go to E2E_SCREENSHOT_DIR when set.

const PDF = (marker: string) => ({ name: 'Rechnung-Strom.pdf', mimeType: 'application/pdf', buffer: Buffer.from(`%PDF-1.4\n${marker}\nSynthetic\n%%EOF\n`) });
const DOWN = 'Der Dokumentenspeicher ist gerade nicht erreichbar.';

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

async function shot(page: Page, name: string) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (!dir) return;
	for (const [width, scheme] of [[1280, 'light'], [390, 'dark']] as const) {
		await page.setViewportSize({ width, height: width === 390 ? 844 : 800 });
		await page.emulateMedia({ colorScheme: scheme });
		await page.waitForTimeout(800); // layout and theme transitions are over
		await page.screenshot({ path: `${dir}/${name}-${width}-${scheme}.png` });
	}
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('upload: "storing" after the last byte, then the reason with a retry', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms');
	if ((await page.getByTestId('dms-add').getAttribute('aria-expanded')) === 'false') await page.getByTestId('dms-add').click();
	await page.getByTestId('dms-file-input').setInputFiles(PDF('MOCK-SLOW-STORE MOCK-STORAGE-DOWN'));
	const item = page.getByTestId('dms-upload-item');
	await expect(item).toContainText('Wird gespeichert …');
	await expect(item).not.toContainText('100 %');
	await shot(page, 'upload-storing');
	await expect(page.getByTestId('dms-upload-error')).toContainText(DOWN);
	await expect(item.getByRole('button', { name: 'Erneut versuchen' })).toBeVisible();
	await shot(page, 'upload-storage-down');
});

test('detail: loading state, then the reason with a retry that brings the preview', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/dms');
	if ((await page.getByTestId('dms-add').getAttribute('aria-expanded')) === 'false') await page.getByTestId('dms-add').click();
	await page.getByTestId('dms-file-input').setInputFiles(PDF('normal'));
	await expect(page.getByTestId('dms-upload-item')).toHaveAttribute('data-state', 'done');
	let down = true;
	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(/\/documents\/[^/]+\/file\?.*disposition=inline/, async (route) => {
		if (route.request().resourceType() !== 'fetch' || !down) return route.continue();
		await held;
		await route.fulfill({ status: 503, contentType: 'application/problem+json', body: JSON.stringify({ code: 'storage_unavailable', title: DOWN, status: 503 }) });
	});
	await page.getByTestId('dms-upload-item').getByRole('link', { name: 'Öffnen' }).click();
	await expect(page.getByTestId('dms-preview-loading')).toHaveText('Vorschau wird geladen …');
	await expect(page.getByTestId('dms-preview-none')).toHaveCount(0);
	await shot(page, 'preview-loading');
	release();
	await expect(page.getByTestId('dms-preview')).toContainText(DOWN);
	await shot(page, 'preview-storage-down');
	down = false;
	await page.getByTestId('dms-preview').getByRole('button', { name: 'Erneut versuchen' }).click();
	await expect(page.getByTestId('dms-preview-pdf')).toBeAttached();
});
