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

test('LG-1 the default look is laboratory glass: orange actions with white text, glass ground, headings and brand mark', async ({ page, context }) => {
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
	await expect.poll(() => apply.evaluate((el) => getComputedStyle(el).backgroundColor)).toBe('rgb(207, 68, 0)');
	expect(await apply.evaluate((el) => getComputedStyle(el).color)).toBe('rgb(255, 255, 255)');

	// The active page is a tinted plate with a neutral edge: no coloured border, no side stripe.
	const active = '[data-testid="sidebar"] a[aria-current="page"]';
	const edge = await page.locator(active).first().evaluate((el) => {
		const s = getComputedStyle(el);
		return { left: s.borderLeftWidth, shadow: s.boxShadow };
	});
	expect(edge.left).toBe('0px');
	expect(edge.shadow).not.toContain('244, 130, 47');
	expect(edge.shadow).not.toContain('207, 68, 0');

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

async function docsWithData(page: Page, context: BrowserContext) {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Zweite Erinnerung', extraction: { kind: 'reminder', amount: '119.00' } } });
}

const css = (page: Page, testId: string, property: string) =>
	page.getByTestId(testId).first().evaluate((el, name) => getComputedStyle(el).getPropertyValue(name), property);

/** WCAG contrast of two computed colours, resolved through a canvas so that oklch and alpha values work too. */
const contrast = (page: Page, edge: string, ground: string) =>
	page.evaluate(
		([a, b]) => {
			const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!;
			const luminance = (colors: string[]) => {
				for (const c of colors) {
					ctx.fillStyle = c;
					ctx.fillRect(0, 0, 1, 1);
				}
				const [r, g, bl] = [...ctx.getImageData(0, 0, 1, 1).data].map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
				return 0.2126 * r + 0.7152 * g + 0.0722 * bl;
			};
			const [hi, lo] = [luminance([b, a]), luminance([b])].sort((x, y) => y - x);
			return (hi + 0.05) / (lo + 0.05);
		},
		[edge, ground]
	);

test('LG-4 the chosen time range is orange on a gliding plate; checkboxes fill up', async ({ page, context }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await docsWithData(page, context);
	await page.goto('/dms');
	await expect.poll(() => css(page, 'dms-preset-all', 'color')).toBe('rgb(160, 63, 0)');
	const offset = async () => {
		const [mark, button] = await Promise.all([page.getByTestId('dms-presets').locator('.glide-mark').boundingBox(), page.getByTestId('dms-preset-year').boundingBox()]);
		return Math.abs(mark!.x - button!.x);
	};
	await page.getByTestId('dms-preset-year').click();
	await expect.poll(offset).toBeLessThan(1);
	expect(await page.getByTestId('dms-presets').locator('.glide-mark').evaluate((el) => getComputedStyle(el).transitionDuration)).toContain('0.26s');
	await expect(page.locator('[data-testid="sidebar"] nav .glide-mark')).toBeAttached();
	await page.getByTestId('dms-preset-all').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
	expect(await css(page, 'dms-select-all', 'appearance')).toBe('none');
});

test('LG-5 document badges are neutral, "to review" is a warning badge, field edges are clearly visible', async ({ page, context }) => {
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		if (scheme === 'light') await docsWithData(page, context);
		await page.goto('/dms');
		const probe = await page.evaluate(() => {
			const el = document.createElement('div');
			document.body.append(el);
			const read = (value: string) => ((el.style.backgroundColor = value), getComputedStyle(el).backgroundColor);
			const colors = { neutral: read('var(--secondary)'), warning: read('var(--warning)'), ground: read('var(--background)'), card: read('var(--card)') };
			el.remove();
			return colors;
		});
		await expect.poll(() => css(page, 'kind-badge', 'background-color')).toBe(probe.neutral);
		expect(await css(page, 'dms-row-status', 'background-color')).toBe(probe.warning);
		const edge = await css(page, 'dms-filter-min', 'border-top-color');
		for (const ground of [probe.ground, probe.card]) expect(await contrast(page, edge, ground)).toBeGreaterThanOrEqual(3);
	}
});

test('LG-6 a question has two buttons of one shape on the card ground', async ({ page, context }) => {
	await docsWithData(page, context);
	await page.goto('/dms/tokens');
	await page.getByTestId('token-name').fill('Scanner');
	await page.getByTestId('token-create').click();
	await page.getByTestId('token-revoke').first().click();
	const radius = (id: string) => css(page, id, 'border-top-left-radius');
	expect(await radius('token-revoke-dialog-cancel')).toBe(await radius('token-revoke-dialog-confirm'));
	expect(await css(page, 'token-revoke-dialog', 'background-color')).not.toBe(await style(page, 'body', 'background-color'));
});

test('LG-7 a failed document list offers a retry and claims no count; loading shows placeholders', async ({ page, context }) => {
	await docsWithData(page, context);
	const list = /\/dms\/(documents|search)(\?.*)?$/;
	await page.route(list, (route) => route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"status":500,"code":"internal"}' }));
	await page.goto('/dms');
	await expect(page.getByTestId('dms-retry')).toHaveText('Erneut versuchen');
	await expect(page.getByTestId('dms-count')).toBeHidden();
	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.unroute(list);
	await page.route(list, async (route) => {
		await held;
		await route.continue();
	});
	await page.getByTestId('dms-retry').click();
	await expect(page.getByTestId('dms-skeleton')).toBeVisible();
	release();
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
});

test('LG-8 the plate stays under the chosen entry after the menu reflows; the chosen colour scheme is orange', async ({ page, context }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await docsWithData(page, context);
	const gap = async () => {
		const [mark, link] = await Promise.all([page.locator('[data-testid="sidebar"] nav .glide-mark').boundingBox(), page.locator('[data-testid="sidebar"] nav a[aria-current="page"]').boundingBox()]);
		return Math.abs(mark!.y - link!.y);
	};
	await page.goto('/dms/integrity');
	await expect.poll(gap).toBeLessThan(1);
	// an entry above grows without any attribute or child changing, like a label wrapping once the font arrives
	await page.addStyleTag({ content: '[data-testid="sidebar"] nav a[href="/dms/rules"] { padding-bottom: 30px !important; }' });
	await expect.poll(gap).toBeLessThan(1);
	await page.goto('/settings/appearance');
	await expect.poll(() => page.locator('main [role="radio"][aria-checked="true"]').first().evaluate((el) => getComputedStyle(el).color)).toBe('rgb(160, 63, 0)');
});

test('LG-9 a marked search hit is readable in light and dark', async ({ page, context }) => {
	await docsWithData(page, context);
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		await page.goto('/dms?q=seed');
		const mark = page.getByTestId('dms-snippet').locator('mark').first();
		await expect(mark).toBeVisible();
		const ratio = await mark.evaluate((el) => {
			// every background from the page down to the mark, painted on top of each other
			const layers: string[] = [];
			for (let node: Element | null = el; node; node = node.parentElement) layers.unshift(getComputedStyle(node).backgroundColor);
			const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true })!;
			const luminance = (colors: string[]) => {
				for (const c of ['#fff', ...colors]) {
					ctx.fillStyle = c;
					ctx.fillRect(0, 0, 1, 1);
				}
				const [r, g, b] = [...ctx.getImageData(0, 0, 1, 1).data].map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : ((v / 255 + 0.055) / 1.055) ** 2.4));
				return 0.2126 * r + 0.7152 * g + 0.0722 * b;
			};
			const [hi, lo] = [luminance([...layers, getComputedStyle(el).color]), luminance(layers)].sort((a, b) => b - a);
			return (hi + 0.05) / (lo + 0.05);
		});
		expect(ratio, scheme).toBeGreaterThanOrEqual(4.5);
	}
});

test('LG-10 the API token page fits a phone without sideways scrolling', async ({ page, context }) => {
	await docsWithData(page, context);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/dms/tokens');
	await expect(page.getByTestId('token-scope')).toBeVisible();
	await expect.poll(() => page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
	const box = (await page.getByTestId('token-scope').boundingBox())!;
	expect(box.x + box.width).toBeLessThanOrEqual(390);
});

test('LG-11 operating motion: icon button, working button, choice dot, filter tint, field tick and crack, unfolding, closing question', async ({ page, context }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await docsWithData(page, context);
	const pseudo = (testId: string, part: string, property: string) =>
		page.getByTestId(testId).evaluate((el, [p, name]) => getComputedStyle(el, p).getPropertyValue(name), [part, property]);

	await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Datiert', doc_date: '2026-05-01' } });
	await page.goto('/dms?q=seed');
	const logout = page.locator('header [data-slot="button"][data-size="icon"]:visible').first();
	await logout.hover();
	await page.mouse.down();
	await expect.poll(() => logout.evaluate((el) => getComputedStyle(el).transform)).toBe('matrix(0.95, 0, 0, 0.95, 0, 0)');
	await page.mouse.move(0, 0);
	await page.mouse.up();
	const chip = page.locator('[data-testid^="dms-facet-"]').first();
	const tint = () => chip.evaluate((el) => getComputedStyle(el).backgroundSize);
	expect(await tint()).toBe('100% 0px');
	await chip.click();
	await expect.poll(tint).toBe('100% 100%');
	expect(await pseudo('dms-filters', '::details-content', 'transition-duration')).toContain('0.38s');

	await page.goto('/dms/imports');
	const radio = page.getByTestId('import-mode-dry_run');
	await radio.check();
	await expect.poll(() => radio.evaluate((el) => [getComputedStyle(el).appearance, getComputedStyle(el).backgroundSize].join(' '))).toBe('none 60% 60%');

	await page.goto('/dms/tokens');
	const name = page.getByTestId('token-name');
	const layers = () => name.evaluate((el) => getComputedStyle(el).backgroundSize.split(', '));
	await page.getByTestId('token-create').click();
	await expect.poll(async () => (await layers())[2]).toBe('16px 16px');
	await name.fill('Scanner');
	await name.focus();
	await expect.poll(async () => (await layers())[2]).toBe('0px 0px');

	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(/\/auth\/api-tokens$/, async (route) => {
		if (route.request().method() === 'POST') await held;
		await route.continue();
	});
	const create = page.getByTestId('token-create');
	await create.click();
	await expect(create).toHaveAttribute('aria-busy', 'true');
	expect(await css(page, 'token-create', 'animation-name')).toBe('liquid-rise');
	release();
	await expect(create).toHaveAttribute('data-done', 'ok');

	await page.getByTestId('token-revoke').first().click();
	expect(await css(page, 'token-revoke-dialog', 'transition-duration')).toContain('0.17s');
});

test('LG-12 a filtered-away row slides out to the right', async ({ page, context }) => {
	await page.addInitScript(() => {
		const seen: string[] = [];
		(window as unknown as { __moves: string[] }).__moves = seen;
		const animate = Element.prototype.animate;
		Element.prototype.animate = function (keyframes, options) {
			seen.push(`${this.getAttribute('data-testid')} ${JSON.stringify(keyframes)}`);
			return animate.call(this, keyframes, options);
		};
	});
	await docsWithData(page, context);
	await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Alte Rechnung', extraction: { kind: 'invoice', amount: '9000.00' } } });
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await page.getByTestId('dms-filters').locator('summary').click();
	await page.getByTestId('dms-filter-min').fill('5000');
	await page.getByTestId('dms-filter-min').press('Enter');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
	const moves = await page.evaluate(() => (window as unknown as { __moves: string[] }).__moves);
	expect(moves.filter((m) => m.startsWith('dms-row ') && /translate\((?!0px)[\d.]+px/.test(m)).length).toBeGreaterThan(0);
});

test('LG-13 the working motion runs on the button that was pressed, and a rejected save gets no tick', async ({ page, context }) => {
	await docsWithData(page, context);
	const hold = async (url: RegExp) => {
		let release = () => {};
		const held = new Promise<void>((resolve) => (release = resolve));
		await page.route(url, async (route) => {
			if (route.request().method() !== 'GET') await held;
			await route.continue();
		});
		return () => release();
	};

	await page.goto('/dms/masters');
	await page.getByTestId('masters-new').click();
	await page.getByTestId('masters-f-name').fill('Garantie');
	const releaseMaster = await hold(/\/dms\/types/);
	await page.getByTestId('masters-save').click();
	await expect(page.getByTestId('masters-save')).toHaveAttribute('aria-busy', 'true');
	releaseMaster();
	await expect(page.getByTestId('masters-saved')).toBeVisible();
	await expect(page.getByTestId('masters-new')).not.toHaveAttribute('data-done');

	await page.goto('/settings/backup');
	const releaseBackup = await hold(/\/backup/);
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-save')).toHaveAttribute('aria-busy', 'true');
	await expect(page.locator('[data-testid="backup-run"][aria-busy]')).toHaveCount(0);
	releaseBackup();
	await expect(page.getByTestId('backup-save')).toHaveAttribute('data-done', 'ok');
	// a save the server refuses: the liquid drains, no tick
	await page.route(/\/backup/, (route) => (route.request().method() === 'GET' ? route.continue() : route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"status":500,"code":"internal"}' })));
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-save')).toHaveAttribute('data-done', 'fail');
});

test('LG-ICON tab, home screen and app show the flat LAB hub symbol', async ({ page }) => {
	await page.goto('/login');
	// relative in the served page, absolute once the app has started
	await expect(page.locator('link[rel="icon"]')).toHaveAttribute('href', /\/icons\/icon\.svg$/);
	// Colour of one point of the 200 x 200 artwork, as the browser renders the file.
	const colorAt = (src: string, x: number, y: number) =>
		page.evaluate(
			async ([src, x, y]) => {
				const image = new Image();
				image.src = src as string;
				await image.decode();
				const canvas = document.createElement('canvas');
				canvas.width = canvas.height = 200;
				const context = canvas.getContext('2d')!;
				context.drawImage(image, 0, 0, 200, 200);
				return [...context.getImageData(x as number, y as number, 1, 1).data.slice(0, 3)].join(',');
			},
			[src, x, y]
		);
	const orange = '238,122,43';
	const paper = '246,239,230';
	const ink = '34,28,34';
	for (const file of ['icon.svg', 'icon-192.png', 'icon-512.png', 'icon-mask.png', 'apple-180.png']) {
		const src = `/icons/${file}`;
		expect(await colorAt(src, 100, 6), `${file} ground`).toBe(orange);
		expect(await colorAt(src, 100, 70), `${file} flask`).toBe(paper);
		expect(await colorAt(src, 100, 36), `${file} stopper`).toBe(ink);
	}
	// cut to shape by the system: no transparent corners
	for (const file of ['icon-mask.png', 'apple-180.png']) expect(await colorAt(`/icons/${file}`, 1, 1), file).toBe(orange);
});
