import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_RECOVERY_CODE, MOCK_SETUP_TOKEN } from '../mock/api';

// Card 150CC483: with no recovery code left the start page says so (not "few left") and leads to creating new ones.
// Pictures (light/dark, 390/1280 px) with SCREENSHOT_DIR set.
const dir = process.env.SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

test('zero recovery codes get their own warning that leads to creating new ones', async ({ page, context }) => {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	const hint = page.getByTestId('recovery-hint');
	await expect(hint).toContainText('Nur noch wenige Recovery-Codes');

	// The mock account holds one code: using it for an emergency sign-in leaves none.
	await page.getByTestId('logout').click();
	await page.goto('/recover');
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Recovery-Code').fill(MOCK_RECOVERY_CODE);
	await page.getByRole('button', { name: 'Anmelden' }).click();
	await page.getByTestId('recovery-add-passkey').click();

	await expect(page.getByTestId('kpi-recovery')).toContainText('0');
	await expect(hint).toContainText('Keine Recovery-Codes mehr übrig');
	await expect(hint).not.toContainText('wenige');
	await expect(hint).not.toContainText('nur noch');

	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		// Load in that scheme: right after a live switch, colour transitions are still running and axe reads mixed colours.
		await page.reload();
		await expect(hint).toBeVisible();
		for (const width of [1280, 390]) {
			await page.setViewportSize({ width, height: width === 390 ? 844 : 800 });
			expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
			if (dir) await page.screenshot({ path: `${dir}/zero-${scheme}-${width}.png` });
		}
		const axe = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
		expect(axe.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
	}
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.emulateMedia({ colorScheme: 'light' });

	await hint.getByRole('link', { name: 'Recovery-Codes erzeugen' }).click();
	await expect(page).toHaveURL(/\/settings\/security$/);
	await page.getByRole('button', { name: 'Codes erzeugen' }).click();
	await expect(page.getByText('Nur jetzt sichtbar')).toBeVisible();
	if (dir) await page.screenshot({ path: `${dir}/created.png` });
	await page.getByLabel('Ich habe die Codes sicher gespeichert.').check();
	await page.getByRole('button', { name: 'Fertig' }).click();
	await page.goto('/dashboard');
	await expect(page.getByTestId('kpi-recovery')).not.toContainText('–');
	await expect(hint).toHaveCount(0);
	if (dir) await page.screenshot({ path: `${dir}/after-create.png` });
});
