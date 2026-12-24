import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { execFileSync } from 'node:child_process';

// WP-BR3 (AK-BR3-1 to -3) against the REAL hub and the REAL bridge container with SANE (`test` backend, eSCL fake).
// Runs only through `E2E_PWA=1 scripts/e2e-scan-bridge-sane.sh`, which starts the stack, seeds a synthetic owner session
// and passes it in. The only stubbed responses are the two states the real stack cannot show without a second setup:
// "no scanner at all" and "hub answers 500".
const sessionToken = process.env.E2E_SESSION;
const bridge = process.env.E2E_BRIDGE_CONTAINER;
const shotDir = process.env.E2E_SCREENSHOT_DIR;
const viewerToken = process.env.E2E_VIEWER_SESSION;

test.skip(!sessionToken || !bridge, 'E2E_SESSION/E2E_BRIDGE_CONTAINER not set: run via E2E_PWA=1 scripts/e2e-scan-bridge-sane.sh');

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

/** Light and dark, desktop 1280, tablet 768 and phone 390, whole page, without horizontal scrolling. */
async function shots(page: Page, name: string) {
	if (!shotDir) return;
	for (const [width, height] of [[1280, 900], [768, 1024], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			await page.mouse.move(0, 0);
			await page.evaluate(() => window.scrollTo(0, 0));
			const full = await page.evaluate(() => document.documentElement.scrollHeight);
			if (full > height) await page.setViewportSize({ width, height: full });
			await page.screenshot({ path: `${shotDir}/scan-${name}-${width}-${mode}.png`, animations: 'disabled' });
			if (full > height) await page.setViewportSize({ width, height });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

async function choose(page: Page, device: RegExp, source: string, resolution: string, color: string) {
	const option = page.getByTestId('scan-device').locator('option').filter({ hasText: device }).first();
	await page.getByTestId('scan-device').selectOption((await option.getAttribute('value'))!);
	await page.getByTestId('scan-source').selectOption(source);
	await page.getByTestId('scan-resolution').selectOption(resolution);
	await page.getByTestId('scan-color').selectOption(color);
}

const state = (page: Page, value: string) => expect(page.getByTestId('scan-status')).toHaveAttribute('data-state', value, { timeout: 90_000 });

test('AK-BR3 real hub and bridge: choose, start, next page, finish, cancel, offline', async ({ browser, baseURL }) => {
	test.setTimeout(420_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
	await context.addCookies([{ name: 'lh_session', value: sessionToken!, url: baseURL! }]);
	const page = await context.newPage();

	// states without a scanner and with a failing hub
	await page.route('**/dms/scan/devices', (route) => route.fulfill({ json: { items: [] } }));
	await page.goto('/dms/scan');
	await expect(page.getByTestId('scan-empty')).toContainText('Scan-Bridge');
	await expect(page.getByTestId('scan-upload')).toHaveAttribute('href', '/dms');
	await shots(page, 'kein-scanner');
	await page.unroute('**/dms/scan/devices');
	await page.route('**/dms/scan/devices', (route) => route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"code":"internal","title":"x","status":500}' }));
	await page.reload();
	await expect(page.getByTestId('error-banner')).toBeVisible();
	await expect(page.getByTestId('scan-empty')).toHaveCount(0);
	await expect(page.getByTestId('scan-retry')).toBeVisible();
	await shots(page, 'hub-fehler');
	await page.unroute('**/dms/scan/devices');
	await page.getByTestId('scan-retry').click();
	await expect(page.getByTestId('scan-start')).toBeVisible();
	await expect(page.getByTestId('error-banner')).toHaveCount(0);

	// AK-BR3-1: the sidebar leads to the page, device/source/resolution/colour are selectable
	await page.goto('/dms');
	await page.getByTestId('dms-nav-scan').click();
	await expect(page.getByTestId('scan-start')).toBeEnabled();
	await expect(page.getByTestId('scan-device').locator('option')).toHaveCount(3);
	await expect(page.getByTestId('scan-bridge')).toContainText('E2E Bridge');
	await choose(page, /frontend-tester/, 'adf', '75', 'gray');
	await expectNoSeriousA11y(page);
	await shots(page, 'bereit');

	// start -> 10 pages from the feeder -> next page -> 20 -> finish -> document
	await page.getByTestId('scan-start').click();
	await state(page, 'waiting_for_page');
	await expect(page.getByTestId('scan-pages')).toHaveText('10 Seiten gescannt');
	await expectNoSeriousA11y(page);
	await shots(page, 'naechste-seite');

	// B5: a second browser sees the busy scanner and can take the scan over
	const other = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
	await other.addCookies([{ name: 'lh_session', value: sessionToken!, url: baseURL! }]);
	const second = await other.newPage();
	await second.goto('/dms/scan');
	await choose(second, /frontend-tester.*belegt/, 'adf', '75', 'gray');
	await expect(second.getByTestId('scan-start')).toBeDisabled();
	await shots(second, 'belegt');
	await second.getByTestId('scan-take-over').click();
	await state(second, 'waiting_for_page');
	await expect(second.getByTestId('scan-pages')).toHaveText('10 Seiten gescannt');
	await other.close();

	// B4: without the right dms.scan.use the page says so
	const viewer = await browser.newContext({ viewport: { width: 1280, height: 900 }, locale: 'de-DE' });
	await viewer.addCookies([{ name: 'lh_session', value: viewerToken!, url: baseURL! }]);
	const denied = await viewer.newPage();
	await denied.goto('/dms/scan');
	await expect(denied.getByTestId('dms-forbidden')).toBeVisible();
	await shots(denied, 'ohne-rechte');
	await viewer.close();
	await page.reload(); // a reload keeps control of the running scan
	await state(page, 'waiting_for_page');
	await page.getByTestId('scan-next').click();
	await expect(page.getByTestId('scan-pages')).toHaveText('20 Seiten gescannt', { timeout: 90_000 });
	await state(page, 'waiting_for_page');
	await page.getByTestId('scan-finish').click();
	await state(page, 'done');
	await expect(page.getByTestId('scan-pages')).toHaveText('20 Seiten gescannt');
	await shots(page, 'fertig');
	await page.getByTestId('scan-open').click();
	await expect(page).toHaveURL(/\/dms\/[0-9a-f-]{36}$/);
	await page.goBack();

	// cancel on the eSCL device: no document, a new scan is possible
	await expect(page.getByTestId('scan-start')).toBeEnabled();
	await choose(page, /eSCL/, 'flatbed', '75', 'gray');
	await page.getByTestId('scan-start').click();
	await state(page, 'waiting_for_page');
	await expect(page.getByTestId('scan-pages')).toHaveText('1 Seite gescannt');
	await page.getByTestId('scan-cancel').click();
	await expect(page.getByTestId('scan-cancel-dialog')).toContainText('1 gescannte Seite wird verworfen');
	await shots(page, 'abbrechen-rueckfrage-echt');
	await page.getByTestId('scan-cancel-dialog-confirm').click();
	await expect(page.getByTestId('scan-job-title')).toBeFocused(); // B6
	await state(page, 'cancelled');
	await expect(page.getByTestId('scan-pages')).toHaveCount(0); // nothing was kept
	await shots(page, 'abgebrochen');
	await page.getByTestId('scan-new').click();
	await expect(page.getByTestId('scan-start')).toBeEnabled();

	// AK-BR3-2: the bridge dies during a scan -> understandable failure, offline visible, start locked
	await choose(page, /eSCL/, 'flatbed', '75', 'gray');
	await page.getByTestId('scan-start').click();
	await state(page, 'waiting_for_page');
	execFileSync('docker', ['kill', bridge!]);
	await state(page, 'failed');
	await expect(page.getByTestId('scan-failure')).toContainText('Verbindung zur Scan-Bridge');
	await expect(page.getByTestId('scan-pages')).toHaveCount(0);
	await shots(page, 'verbindung-verloren');
	await page.getByTestId('scan-new').click();
	await expect(page.getByTestId('scan-offline')).toBeVisible({ timeout: 90_000 });
	await expect(page.getByTestId('scan-start')).toBeDisabled();
	await expectNoSeriousA11y(page);
	await shots(page, 'bridge-offline');

	// B3: the token page creates a Scan-Bridge token on the real hub
	await page.goto('/dms/tokens');
	await page.getByTestId('token-name').fill('Bridge aus der Oberfläche');
	await page.getByTestId('token-scope').selectOption('bridge');
	await page.getByTestId('token-create').click();
	await expect(page.getByTestId('token-fresh')).toBeVisible();
	await expect(page.getByTestId('token-row').filter({ hasText: 'Bridge aus der Oberfläche' })).toContainText('Scan-Bridge: scannen und hochladen');
});
