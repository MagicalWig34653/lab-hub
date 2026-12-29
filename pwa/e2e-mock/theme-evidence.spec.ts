import { mkdirSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Locator, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';
import { alreadySetUp } from './already-set-up';

// Self-explaining pictures for WP-ST4 (acceptance f-b8be906a): each file is one composite with a title, numbered panels and a
// "Hier prüfen" line, so it can be judged without the inventory. Synthetic data only. Runs only with SCREENSHOT_DIR set:
//   VITE_MOCK=1 npm run build && SCREENSHOT_DIR=../docs/screenshots/st4 npx playwright test -c playwright.mock.config.ts e2e-mock/theme-evidence.spec.ts
const dir = process.env.SCREENSHOT_DIR;
test.skip(!dir, 'SCREENSHOT_DIR not set');

const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };
type Panel = { label: string; png: Buffer };

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
	mkdirSync(dir!, { recursive: true });
});

const isDark = (page: Page) => page.evaluate(() => document.documentElement.classList.contains('dark'));

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

/** Screenshot of the real app; `mark` gets a red frame (drawn on top, the page itself is unchanged). */
async function capture(page: Page, mark?: Locator): Promise<Buffer> {
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	let cleanup = async () => {};
	if (mark) {
		await mark.scrollIntoViewIfNeeded();
		const box = await mark.boundingBox();
		expect(box, 'marked element is visible').not.toBeNull();
		await page.evaluate((b) => {
			const frame = document.createElement('div');
			frame.id = '__evidence-mark';
			Object.assign(frame.style, {
				position: 'fixed', left: `${b.x - 5}px`, top: `${b.y - 5}px`, width: `${b.width + 10}px`, height: `${b.height + 10}px`,
				border: '3px solid #e11d48', borderRadius: '10px', zIndex: '2147483647', pointerEvents: 'none'
			});
			document.body.appendChild(frame);
		}, box!);
		cleanup = async () => page.evaluate(() => document.getElementById('__evidence-mark')?.remove());
	}
	const png = await page.screenshot({ animations: 'disabled' });
	await cleanup();
	return png;
}

/** Renders title, panels and the "Hier prüfen" line into one PNG (plain HTML on about:blank, no app involved). */
async function compose(context: BrowserContext, file: string, title: string, check: string, panels: Panel[], panelWidth: number) {
	// Desktop pictures are stacked at full width (readable), phone pictures side by side.
	const stacked = panelWidth >= 1000;
	const sheet = await context.newPage();
	const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
	const cells = panels
		.map(
			(p, i) => `<figure><figcaption><b>${i + 1}</b> ${esc(p.label)}</figcaption>
			<img src="data:image/png;base64,${p.png.toString('base64')}" width="${panelWidth}"></figure>`
		)
		.join('');
	await sheet.setViewportSize({ width: (stacked ? 1 : panels.length) * (panelWidth + 24) + 24, height: 400 });
	await sheet.setContent(`<!doctype html><html><head><meta charset="utf-8"><style>
		body { margin: 0; padding: 20px 12px; background: #f1f5f9; color: #0f172a; font: 16px/1.4 -apple-system, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }
		h1 { font-size: 22px; margin: 0 12px 6px; }
		.check { margin: 0 12px 16px; padding: 10px 14px; background: #fff7ed; border-left: 4px solid #e11d48; font-size: 17px; }
		.row { display: flex; align-items: flex-start; flex-direction: ${stacked ? 'column' : 'row'}; gap: ${stacked ? 20 : 0}px; }
		figure { margin: 0 12px; width: ${panelWidth}px; }
		figcaption { min-height: ${stacked ? 0 : 3.2}em; margin-bottom: 6px; font-size: 15px; }
		figcaption b { display: inline-block; min-width: 1.6em; padding: 0 4px; margin-right: 4px; text-align: center; color: #fff; background: #0f172a; border-radius: 999px; }
		img { display: block; border: 1px solid #94a3b8; border-radius: 6px; }
	</style></head><body><h1>${esc(title)}</h1><p class="check"><b>Hier prüfen:</b> ${esc(check)}</p><div class="row">${cells}</div></body></html>`);
	await sheet.screenshot({ path: `${dir}/${file}`, fullPage: true });
	await sheet.close();
}

test('Beleg vor App-Start: ohne und mit theme-init.js, System dunkel', async ({ page, context }) => {
	test.setTimeout(60_000);
	await alreadySetUp(page);
	await page.emulateMedia({ colorScheme: 'dark' });
	for (const [viewport, suffix, width] of [[PHONE, '-handy', 390], [DESKTOP, '', 1280]] as const) {
		await page.setViewportSize(viewport);
		// What the first moment would look like without the early script: the stylesheet alone knows no system setting.
		await page.route('**/_app/**/*.js', (route) => route.abort());
		await page.route('**/theme-init.js', (route) => route.abort());
		await page.goto('/login');
		expect(await isDark(page)).toBe(false);
		const without = await capture(page);
		await page.unroute('**/theme-init.js');
		await page.goto('/login');
		expect(await isDark(page)).toBe(true);
		const withInit = await capture(page);
		await page.unroute('**/_app/**/*.js');
		await page.goto('/login');
		await expect(page.getByTestId('login-passkey')).toBeVisible();
		expect(await isDark(page)).toBe(true);
		const started = await capture(page);
		await compose(
			context,
			`beleg-vor-app-start${suffix}.png`,
			`Anmeldeseite beim Öffnen, ${viewport.width} px, Gerät steht auf „dunkel“`,
			'Bild 2 (erster Moment, bevor die App läuft) ist schon so dunkel wie Bild 3 (App fertig), es blitzt nichts Weißes auf. Bild 1 und 2 sind nachgestellt, indem die App angehalten wurde; Bild 1 zusätzlich ohne das neue Vorab-Farbskript.',
			[
				{ label: 'Vergleich ohne Vorab-Farbskript: erster Moment weiß (das wäre das Aufblitzen)', png: without },
				{ label: 'Jetzt (nachgestellt: App angehalten, nur Vorab-Farbskript gelaufen): Fläche schon dunkel', png: withInit },
				{ label: 'Kurz danach: App ist geladen, dunkel', png: started }
			],
			width
		);
	}
});

test('Beleg vor App-Start: gespeicherte Wahl „Dunkel“ gegen helles System', async ({ page, context }) => {
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize(PHONE);
	await bootstrap(page, context);
	await page.goto('/settings/appearance');
	await page.getByTestId('theme-dark').click();
	await expect.poll(() => isDark(page)).toBe(true);
	await page.route('**/_app/**/*.js', (route) => route.abort());
	await page.route('**/theme-init.js', (route) => route.abort());
	await page.goto('/settings/appearance');
	expect(await isDark(page)).toBe(false);
	const without = await capture(page);
	await page.unroute('**/theme-init.js');
	await page.goto('/settings/appearance');
	expect(await isDark(page)).toBe(true);
	const withInit = await capture(page);
	await page.unroute('**/_app/**/*.js');
	await page.goto('/settings/appearance');
	await expect(page.getByTestId('theme-dark')).toHaveAttribute('aria-checked', 'true');
	const started = await capture(page, page.getByTestId('theme-dark'));
	await compose(
		context,
		'beleg-vor-app-start-wahl-dunkel-handy.png',
		'Seite „Darstellung“ beim Öffnen, 390 px, Gerät hell, in der App „Dunkel“ gewählt',
		'Obwohl das Gerät hell ist, ist die App nach der Wahl „Dunkel“ schon im ersten Moment dunkel (Bild 2), nicht erst nach dem Laden (Bild 3). Bild 1 und 2 sind nachgestellt, indem die App angehalten wurde; Bild 1 zusätzlich ohne das neue Vorab-Farbskript.',
		[
			{ label: 'Vergleich ohne Vorab-Farbskript: erster Moment weiß (das wäre das Aufblitzen)', png: without },
			{ label: 'Jetzt (nachgestellt: App angehalten, nur Vorab-Farbskript gelaufen): Fläche schon dunkel', png: withInit },
			{ label: 'App geladen, „Dunkel“ ist gewählt (rot umrandet)', png: started }
		],
		390
	);
});

for (const [choice, system, label] of [
	['light', 'dark', 'Hell'],
	['dark', 'light', 'Dunkel']
] as const) {
	test(`Beleg Wahl bleibt: „${label}“ gegen System ${system}, 1280 und 390 px`, async ({ page, context }) => {
		test.setTimeout(60_000);
		await page.emulateMedia({ colorScheme: system });
		await bootstrap(page, context);
		for (const [viewport, suffix, width] of [[PHONE, '-handy', 390], [DESKTOP, '', 1280]] as const) {
			await page.setViewportSize(viewport);
			await page.goto('/settings/appearance');
			await page.getByTestId('theme-system').click();
			await expect.poll(() => isDark(page)).toBe(system === 'dark');
			const before = await capture(page, page.getByTestId('theme-system'));
			await page.getByTestId(`theme-${choice}`).click();
			await expect.poll(() => isDark(page)).toBe(choice === 'dark');
			const chosen = await capture(page, page.getByTestId(`theme-${choice}`));
			await page.reload();
			await expect(page.getByTestId(`theme-${choice}`)).toHaveAttribute('aria-checked', 'true');
			expect(await isDark(page)).toBe(choice === 'dark');
			const reloaded = await capture(page, page.getByTestId(`theme-${choice}`));
			const systemWord = system === 'dark' ? 'dunkel' : 'hell';
			await compose(
				context,
				`beleg-wahl-${label.toLowerCase()}-bleibt${suffix}.png`,
				`Seite „Darstellung“, ${viewport.width} px, Gerät steht auf „${systemWord}“`,
				`Nach dem Neuladen (Bild 3) ist „${label}“ weiterhin gewählt und die App bleibt ${label.toLowerCase()}, obwohl das Gerät ${systemWord} ist.`,
				[
					{ label: `Vorher: „System“ gewählt, App folgt dem Gerät (${systemWord})`, png: before },
					{ label: `„${label}“ angetippt: App wechselt sofort`, png: chosen },
					{ label: `Seite neu geladen: „${label}“ ist noch gewählt`, png: reloaded }
				],
				width
			);
		}
	});
}

for (const mode of ['light', 'dark'] as const) {
	test(`Beleg Handy-Weg zur Darstellung, System ${mode}`, async ({ page, context }) => {
		await page.emulateMedia({ colorScheme: mode });
		await page.setViewportSize(PHONE);
		await bootstrap(page, context);
		// with the module "Dokumente" switched on, its open group pushes the settings list below the fold
		await page.goto('/settings/modules');
		await page.getByTestId('module-toggle-dms').click();
		await expect(page.getByTestId('nav-dms')).toBeAttached();
		await page.goto('/dms');
		await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
		await expect(page.getByTestId('header-appearance')).toBeHidden();
		const start = await capture(page, page.getByTestId('menu-toggle'));
		await page.getByTestId('menu-toggle').click();
		await expect(page.getByTestId('sidebar')).toBeInViewport();
		const menu = await capture(page, page.getByTestId('drawer-settings'));
		await page.getByTestId('drawer-settings').click();
		await expect(page).toHaveURL(/\/dms$/);
		await expect(page.getByTestId('settings-tab-appearance')).toBeInViewport();
		await page.waitForTimeout(400); // smooth scroll settles
		const list = await capture(page, page.getByTestId('settings-tab-appearance'));
		await page.getByTestId('settings-tab-appearance').click();
		await expect(page).toHaveURL(/\/settings\/appearance$/);
		await expect(page.getByTestId('theme-system')).toBeVisible();
		const target = await capture(page, page.getByRole('radiogroup').first());
		await compose(
			context,
			`beleg-handy-weg-${mode}.png`,
			`Weg zur Einstellung Hell/Dunkel auf dem Handy (390 px, Gerät ${mode === 'dark' ? 'dunkel' : 'hell'})`,
			'Drei Antipp-Schritte bis zur Wahl (jeweils rot umrandet). „Einstellungen“ gibt es im Menü nur einmal; der Knopf bleibt auf der Seite und zeigt die Liste mit „Darstellung“. In Bild 4 die drei Felder „System / Hell / Dunkel“.',
			[
				{ label: 'Seite „Dokumente“: Menü-Knopf ☰ oben links', png: start },
				{ label: 'Menü offen: unten „Einstellungen“ antippen', png: menu },
				{ label: 'Liste der Einstellungen: „Darstellung“', png: list },
				{ label: 'Seite „Darstellung“: Hell oder Dunkel', png: target }
			],
			390
		);
	});
}
