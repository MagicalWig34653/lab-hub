import { mkdirSync } from 'node:fs';
import AxeBuilder from '@axe-core/playwright';
import type { Page } from '@playwright/test';
import { expect, test } from '../e2e/systemprotokolle';
import { alreadySetUp } from './already-set-up';

// Card 2197CF55: with a slow connection the page is never blank; a placeholder stands there until the app has its first page.
const dir = process.env.SCREENSHOT_DIR;

/** Holds back every answer of the server until the returned function is called. */
async function hold(page: Page) {
	let release = () => {};
	const gate = new Promise<void>((resolve) => (release = resolve));
	await page.route('**/api/v1/**', async (route) => {
		await gate;
		await route.fallback();
	});
	return () => release();
}

async function pictures(page: Page, name: string) {
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [width, height] of [[1280, 900], [820, 1180], [390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode });
			await page.evaluate((dark) => document.documentElement.classList.toggle('dark', dark), mode === 'dark');
			await page.waitForTimeout(300);
			await page.screenshot({ path: `${dir}/${name}-${width}-${mode}.png` });
		}
	}
}

for (const [path, name, card] of [['/settings/companies', '13-loading', 2], ['/login', '14-loading-login', 1]] as const) {
	test(`a slow answer shows a placeholder on ${path}, not a blank page`, async ({ page }) => {
		await alreadySetUp(page);
		const release = await hold(page);
		await page.goto(path);
		const boot = page.getByTestId('boot');
		await expect(boot).toHaveCSS('opacity', '1');
		await expect(boot.getByRole('status')).toHaveText('LAB hub wird geladen');
		await expect(boot.locator('section > div:visible')).toHaveCount(card);
		const { violations } = await new AxeBuilder({ page }).analyze();
		expect(violations.map((v) => v.id)).toEqual([]);
		await pictures(page, name);
		release();
		await expect(page.getByRole('button', { name: /Passkey/ }).first()).toBeVisible();
		await expect(boot).toHaveCount(0);
	});
}
