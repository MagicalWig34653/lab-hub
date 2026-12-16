import { mkdirSync, readFileSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card E233DC79: before/after picture of the red confirm button (variant "destructive") in the retention question, 390 px, light.
// Runs only with SCREENSHOT_DIR set; PHASE=vorher|nachher takes the shot of the current build, PHASE=compose builds the picture:
//   VITE_MOCK=1 npm run build && SCREENSHOT_DIR=../docs/screenshots/destructive-kontrast PHASE=nachher npx playwright test -c playwright.mock.config.ts e2e-mock/destructive-contrast-evidence.spec.ts
const dir = process.env.SCREENSHOT_DIR;
const phase = process.env.PHASE;
test.skip(!dir || !phase, 'SCREENSHOT_DIR/PHASE not set');

test('Rückfrage "Aufbewahrung kürzen", 390 px, hell', async ({ page, context, request }) => {
	test.setTimeout(90_000);
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
	mkdirSync(dir!, { recursive: true });
	if (phase === 'compose') {
		const img = (n: string) => `data:image/png;base64,${readFileSync(`${dir}/${n}.png`).toString('base64')}`;
		await page.setViewportSize({ width: 860, height: 400 });
		await page.setContent(`<!doctype html><meta charset="utf-8"><style>
			body{margin:0;padding:20px;background:#f1f5f9;color:#0f172a;font:16px/1.4 -apple-system,Helvetica,Arial,sans-serif}
			h1{font-size:22px;margin:0 0 6px}.check{padding:10px 14px;background:#fff7ed;border-left:4px solid #e11d48;margin:0 0 16px}
			.row{display:flex;gap:24px}figure{margin:0;width:390px}figcaption{margin-bottom:6px}img{width:390px;border:1px solid #94a3b8;border-radius:6px;display:block}
			b.n{display:inline-block;min-width:1.6em;text-align:center;color:#fff;background:#0f172a;border-radius:999px;margin-right:4px}
		</style><h1>Roter Bestätigen-Knopf: Schrift besser lesbar</h1>
		<p class="check"><b>Hier prüfen:</b> Beschriftung des roten Knopfs „Ja, Standard kürzen“ (Handy, helle Ansicht) – nachher dunkleres Rot, Kontrast 4,30 → 4,81 zu 1.</p>
		<div class="row"><figure><figcaption><b class="n">1</b>Vorher (4,30 : 1)</figcaption><img src="${img('vorher')}"></figure>
		<figure><figcaption><b class="n">2</b>Nachher (4,81 : 1)</figcaption><img src="${img('nachher')}"></figure></div>`);
		await page.screenshot({ path: `${dir}/vorher-nachher.png`, fullPage: true });
		return;
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 390, height: 844 });
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('docop-retention').fill('6');
	await page.getByTestId('docop-save').click();
	const box = page.getByTestId('docop-shorter');
	await expect(box).toBeVisible();
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	await box.screenshot({ path: `${dir}/${phase}.png`, animations: 'disabled' });
});
