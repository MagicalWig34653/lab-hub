import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 703A0C3B: the laboratory glass look with the LAB orange, against the mock backend.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

const style = (page: Page, selector: string, property: string) =>
	page.locator(selector).first().evaluate((el, name) => getComputedStyle(el).getPropertyValue(name), property);

test('LG-1 the default look is laboratory glass: orange actions with dark text, glass ground, headings and brand mark', async ({ page, context }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await bootstrap(page, context);
	await expect.poll(() => style(page, 'body', 'background-color')).toBe('oklch(0.9385 0.0064 197.05)');
	expect(await style(page, 'h1', 'font-family')).toContain('National Park');
	await expect(page.getByTestId('brand-mark').first()).toHaveAttribute('src', '/icons/icon.svg');

	// docs carry a small blue mark in the menu
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	const mark = () => page.locator('[data-module="dms"] > button > span').first().evaluate((el) => getComputedStyle(el, '::before').backgroundColor);
	await expect.poll(mark).toBe('rgb(31, 92, 158)');

	await page.goto('/settings/appearance');
	const apply = page.getByTestId('accent-custom-apply');
	await expect.poll(() => apply.evaluate((el) => getComputedStyle(el).backgroundColor)).toBe('rgb(244, 130, 47)');
	expect(await apply.evaluate((el) => getComputedStyle(el).color)).toBe('rgb(36, 16, 3)');

	// The active page is a tinted plate with a neutral edge: no coloured border, no side stripe.
	const active = '[data-testid="sidebar"] a[aria-current="page"]';
	const edge = await page.locator(active).first().evaluate((el) => {
		const s = getComputedStyle(el);
		return { left: s.borderLeftWidth, shadow: s.boxShadow };
	});
	expect(edge.left).toBe('0px');
	expect(edge.shadow).not.toContain('244, 130, 47');

	// The glass layer of the floating sidebar follows the rounded corners of its plate.
	const radii = await page.getByTestId('sidebar').evaluate((el) => {
		const plate = el.classList.contains('glass-sidebar') ? el : el.querySelector('.glass-sidebar')!;
		return [getComputedStyle(plate).borderTopLeftRadius, getComputedStyle(plate, '::before').borderTopLeftRadius];
	});
	expect(radii[1]).toBe(radii[0]);

	// A select sits on the same card ground as the text fields beside it, not on the page ground.
	await page.goto('/dms');
	const background = (testId: string) => page.getByTestId(testId).evaluate((el) => getComputedStyle(el).backgroundColor);
	await expect(page.getByTestId('dms-filter-kind')).toBeVisible();
	expect(await background('dms-filter-kind')).not.toBe(await style(page, 'body', 'background-color'));
});

test('LG-2 on phone and small tablet the language choice is in the profile, not in the header', async ({ page, context }) => {
	await bootstrap(page, context);
	for (const width of [390, 700]) {
		await page.setViewportSize({ width, height: 844 });
		await page.goto('/dashboard');
		await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
		await expect(page.locator('header').getByTestId('language-switch')).toBeHidden();
		await page.goto('/settings/profile');
		await expect(page.locator('main').getByTestId('language-switch')).toBeVisible();
	}
	await page.setViewportSize({ width: 1280, height: 800 });
	await expect(page.locator('header').getByTestId('language-switch')).toBeVisible();
});

test('LG-3 operating motion comes from the catalogue and is off with reduced motion', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/appearance');
	const apply = page.getByTestId('accent-custom-apply');
	const duration = () => apply.evaluate((el) => getComputedStyle(el).transitionDuration);
	expect(await duration()).toContain('0.09s');
	await page.emulateMedia({ reducedMotion: 'reduce' });
	await expect.poll(duration).toBe('0s');
});
