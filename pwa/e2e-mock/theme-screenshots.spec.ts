import AxeBuilder from '@axe-core/playwright';
import { writeFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Pictures and contrast check for WP-ST4 (AK-ST4-3), synthetic data only. The scheme comes from the system setting (no manual
// choice), so the pictures also show the default. Runs only with SCREENSHOT_DIR set:
//   VITE_MOCK=1 npm run build && SCREENSHOT_DIR=../docs/screenshots/st4 npx playwright test -c playwright.mock.config.ts e2e-mock/theme-screenshots.spec.ts
const dir = process.env.SCREENSHOT_DIR;

const devices = [
	{ suffix: '', viewport: { width: 1280, height: 800 } },
	{ suffix: '-handy', viewport: { width: 390, height: 844 } }
] as const;

test.skip(!dir, 'SCREENSHOT_DIR not set');

for (const device of devices) {
	for (const mode of ['light', 'dark'] as const) {
		test(`AK-ST4-3 pictures ${device.viewport.width} ${mode}`, async ({ page, context, request }) => {
			test.setTimeout(90_000);
			expect((await request.post('/api/__mock/reset')).status()).toBe(204);
			await page.setViewportSize(device.viewport);
			await page.emulateMedia({ colorScheme: mode });
			await addVirtualAuthenticator(context, page);
			const report: Record<string, string[]> = {};

			async function shot(name: string, contrast = true) {
				await page.waitForLoadState('networkidle');
				await page.mouse.move(0, 0);
				expect(await page.evaluate(() => document.documentElement.classList.contains('dark')), name).toBe(mode === 'dark');
				await page.screenshot({ path: `${dir}/${name}${device.suffix}-${mode}.png`, animations: 'disabled' });
				if (!contrast) return;
				const result = await new AxeBuilder({ page }).withRules(['color-contrast']).analyze();
				report[name] = result.violations.flatMap((v) => v.nodes.map((n) => `${n.target.join(' ')}: ${n.failureSummary}`));
			}

			// Before the app starts: only theme-init.js and the styles ran (no flash of the wrong scheme).
			await page.route('**/_app/**/*.js', (route) => route.abort());
			await page.goto('/login');
			await shot('vor-app-start', false);
			await page.unroute('**/_app/**/*.js');

			await page.goto('/login');
			await expect(page.getByTestId('login-passkey')).toBeVisible();
			await shot('anmeldung');

			await page.goto('/setup');
			await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
			await page.getByLabel('Kennung').fill('root');
			await page.getByLabel('Anzeigename').fill('Robin Beispiel');
			await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
			await expect(page).toHaveURL(/\/dashboard$/);
			await page.goto('/settings/modules');
			await page.getByTestId('module-toggle-dms').click();
			await expect(page.getByTestId('nav-dms')).toBeAttached();
			await request.post('/api/__mock/dms/seed', {
				data: { count: 1, title: 'Rechnung Musterversorger', extraction: { kind: 'invoice', amount: '119.00', due_date: '2000-01-15', reference: 'R-2026-014' }, suggest: true }
			});
			await request.post('/api/__mock/dms/seed', { data: { count: 1, title: 'Brief der Beispielstelle', extraction: { kind: 'letter', kind_certain: false } } });

			for (const [route, name] of [
				['/dashboard', 'uebersicht'],
				['/dms', 'dokumente'],
				['/dms/inbox', 'eingang'],
				['/settings/profile', 'profil'],
				['/settings/appearance', 'darstellung']
			]) {
				await page.goto(route);
				await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
				await shot(name);
			}
			await expect(page.getByTestId('theme-system')).toHaveAttribute('aria-checked', 'true');

			writeFileSync(`${dir}/kontrast${device.suffix}-${mode}.json`, JSON.stringify(report, null, 2) + '\n');
			expect(Object.values(report).flat()).toEqual([]);
		});
	}
}
