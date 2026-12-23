// Renders the PNG app icons from static/icons/icon.svg with headless Chromium. Run after changing the SVG and commit the result.
import { chromium } from '@playwright/test';
import { readFileSync, writeFileSync } from 'node:fs';

const dir = new URL('../static/icons/', import.meta.url);
const icon = readFileSync(new URL('icon.svg', dir), 'utf8');
// Maskable and iOS icons are cut to shape by the system: no rounded corners. The mark stays inside the 80 % safe zone.
const fullBleed = icon.replace('rx="44" fill', 'rx="0" fill');
const browser = await chromium.launch();
const page = await browser.newPage();
for (const [file, size, svg] of [
	['icon-192.png', 192, icon],
	['icon-512.png', 512, icon],
	['icon-mask.png', 512, fullBleed],
	['apple-180.png', 180, fullBleed]
]) {
	await page.setViewportSize({ width: size, height: size });
	await page.setContent(`<body style="margin:0">${svg.replace('width="512" height="512"', `width="${size}" height="${size}"`)}</body>`);
	writeFileSync(new URL(file, dir), await page.screenshot({ omitBackground: true }));
}
await browser.close();
