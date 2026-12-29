import { mkdirSync } from 'node:fs';
import { expect, type Locator, type Page } from '@playwright/test';

const shotDir = process.env.E2E_SCREENSHOT_DIR;

export async function webhookPictures(page: Page, state: string, mask: Locator[] = []) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	const initial = page.viewportSize()!;
	for (const [width, height] of [[1280, 900], [820, 900], [390, 844]]) {
		await page.setViewportSize({ width, height });
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			if (mode === 'dark') await expect(page.locator('html')).toHaveClass(/\bdark\b/);
			else await expect(page.locator('html')).not.toHaveClass(/\bdark\b/);
			await page.evaluate(() => document.fonts.ready.then(() => undefined));
			const { scrollWidth, clientWidth } = await page.evaluate(() => ({
				scrollWidth: document.documentElement.scrollWidth,
				clientWidth: document.documentElement.clientWidth
			}));
			expect(scrollWidth).toBeLessThanOrEqual(clientWidth);
			await page.screenshot({ path: `${shotDir}/webhooks-${state}-${width}-${mode}.png`, fullPage: true, animations: 'disabled', mask, maskColor: '#6c7f82' });
		}
	}
	await page.setViewportSize(initial);
	await page.emulateMedia({ colorScheme: 'light' });
}
