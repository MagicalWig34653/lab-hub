import { mkdirSync } from 'node:fs';
import type { Locator, Page } from '@playwright/test';

const dir = process.env.E2E_SCREENSHOT_DIR;

/** One picture per colour mode: the same state on a computer and on a phone, with a title, what to check and a frame around it. Only when E2E_SCREENSHOT_DIR is set. */
export async function clientAccessPicture(page: Page, name: string, title: string, check: string, mark: Locator) {
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	const before = page.viewportSize()!;
	await mark.evaluate((node) => (node.style.outline = '3px solid #e0002b'));
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode, reducedMotion: 'reduce' });
		const shots: string[] = [];
		for (const size of [{ width: 1180, height: 900 }, { width: 390, height: 844 }]) {
			await page.setViewportSize(size);
			await page.evaluate(() => window.scrollTo(0, 0));
			await page.evaluate(() => document.fonts.ready.then(() => undefined));
			// an open dialog sits in the middle of the window, a full-page picture would tear it apart
			const dialog = await page.locator('dialog[open]').count();
			shots.push((await page.screenshot({ fullPage: dialog === 0, animations: 'disabled' })).toString('base64'));
		}
		const sheet = await page.context().newPage();
		await sheet.setViewportSize({ width: 1720, height: 900 });
		await sheet.setContent(`<body style="margin:0;padding:24px;background:#e8eaed;color:#111;font:16px system-ui">
			<h1 style="margin:0 0 4px;font-size:26px">${title} (${mode === 'light' ? 'hell' : 'dunkel'})</h1>
			<p style="margin:0 0 16px;font-size:19px"><b>Hier prüfen:</b> ${check}</p>
			<div style="display:flex;gap:24px;align-items:flex-start">
				<figure style="margin:0"><figcaption style="margin-bottom:6px">Rechner</figcaption><img style="border:1px solid #888" width="1180" src="data:image/png;base64,${shots[0]}"></figure>
				<figure style="margin:0"><figcaption style="margin-bottom:6px">iPhone-Breite (390)</figcaption><img style="border:1px solid #888" width="390" src="data:image/png;base64,${shots[1]}"></figure>
			</div></body>`);
		await sheet.screenshot({ path: `${dir}/${name}-${mode === 'light' ? 'hell' : 'dunkel'}.png`, fullPage: true });
		await sheet.close();
	}
	await mark.evaluate((node) => (node.style.outline = ''));
	await page.setViewportSize(before);
	await page.emulateMedia({ colorScheme: 'light' });
}
