import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-BR3, acceptance round 1 (B1 to B6): the scan page with STUBBED scan routes, so that every state can be held still.
// The real hub and bridge are covered by e2e/scan.spec.ts. All data is synthetic.
// SCAN_SHOT_DIR: pictures of the states at 390, 768 and 1280, light and dark.
const shotDir = process.env.SCAN_SHOT_DIR;

const caps = { sources: ['flatbed', 'adf'], resolutions: [75, 300], color_modes: ['color', 'gray'], formats: ['a4'] };
const scanner = (over: object = {}) => ({ id: 'dev-1', name: 'Büroscanner', bridge_name: 'Bridge Keller', online: true, busy: false, capabilities: caps, ...over });
const scanJob = (state: string, over: object = {}) => ({
	id: 'job-1', device_id: 'dev-1', state, pages: 3, source: 'adf', resolution: 300, color: 'color', format: 'a4', archive: true, created_at: '2026-12-05T10:00:00Z', ...over
});

type Hub = { devices: object[]; job: object; hold?: boolean; commands: string[] };

async function hub(page: Page, state: Partial<Hub> = {}): Promise<Hub> {
	const h: Hub = { devices: [scanner()], job: scanJob('waiting_for_page'), commands: [], ...state };
	await page.route('**/dms/scan/**', async (route) => {
		const url = new URL(route.request().url()).pathname;
		if (h.hold) return; // never answered: the loading state
		if (url.endsWith('/scan/devices')) return route.fulfill({ json: { items: h.devices } });
		const command = /\/(next-page|finish|cancel)$/.exec(url)?.[1];
		if (command) {
			h.commands.push(command);
			h.job = command === 'cancel' ? scanJob('cancelled') : { ...h.job, command: command.replace('-', '_') };
		}
		return route.fulfill({ status: url.endsWith('/scan/jobs') ? 201 : 200, json: h.job });
	});
	return h;
}

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function open(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await page.getByTestId('nav-dms').click();
	await page.getByTestId('dms-nav-scan').click();
	await expect(page.getByTestId('scan-title')).toBeVisible();
}

async function shots(page: Page, name: string) {
	if (!shotDir) return;
	const before = page.viewportSize()!;
	for (const [width, height] of [[1280, 900], [768, 1024], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)).toBe(true);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			await page.mouse.move(0, 0);
			await page.screenshot({ path: `${shotDir}/scan-${name}-${width}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize(before);
}

async function a11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
}

async function start(page: Page) {
	await page.getByTestId('scan-start').click();
	await expect(page.getByTestId('scan-status')).toBeVisible();
}

test('B1 cancel asks first, names the lost pages and is set apart from finishing', async ({ page, context }) => {
	const h = await hub(page);
	await open(page, context);
	await start(page);

	// set apart: its own block below the page commands, in the destructive colour
	const finish = (await page.getByTestId('scan-finish').boundingBox())!;
	const cancel = (await page.getByTestId('scan-cancel').boundingBox())!;
	expect(cancel.y - (finish.y + finish.height)).toBeGreaterThanOrEqual(24);
	await expect(page.getByTestId('scan-cancel')).toHaveClass(/text-destructive/);

	await page.getByTestId('scan-cancel').click();
	const dialog = page.getByTestId('scan-cancel-dialog');
	await expect(dialog).toContainText('3 gescannte Seiten werden verworfen');
	await a11y(page);
	await shots(page, 'abbrechen-rueckfrage');
	await page.getByTestId('scan-cancel-dialog-cancel').click();
	await expect(dialog).toBeHidden();
	expect(h.commands).toEqual([]);

	await page.getByTestId('scan-cancel').click();
	await page.getByTestId('scan-cancel-dialog-confirm').click();
	await expect(page.getByTestId('scan-status')).toHaveAttribute('data-state', 'cancelled');
	expect(h.commands).toEqual(['cancel']);
});

test('B1 the question closes by itself when the scan ends meanwhile', async ({ page, context }) => {
	const h = await hub(page);
	await open(page, context);
	await start(page);
	await page.getByTestId('scan-cancel').click();
	h.job = scanJob('done', { document_id: '00000000-0000-0000-0000-000000000001' });
	await expect(page.getByTestId('scan-cancel-dialog')).toBeHidden();
});

const failures: [string, RegExp][] = [
	['upload_rejected', /Verwaltung/],
	['upload_expired', /erneut/],
	['bridge_error', /Rechner, auf dem die Scan-Bridge läuft/],
	['something_new', /Verwaltung/]
];

test('B2 every error text names a next step', async ({ page, context }) => {
	const h = await hub(page);
	await open(page, context);
	for (const [code, step] of failures) {
		h.job = scanJob('failed', { error_code: code });
		await start(page);
		await expect(page.getByTestId('scan-failure')).toContainText(step);
		if (code === 'upload_rejected') await shots(page, 'fehler-abgewiesen');
		await page.getByTestId('scan-new').click();
	}
	await page.unroute('**/dms/scan/**');
	await page.route('**/dms/scan/devices', (route) => route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"code":"internal","title":"x","status":500}' }));
	await page.reload();
	await expect(page.getByTestId('scan-hint')).toContainText('Verwaltung');
	await shots(page, 'hub-fehler');
});

test('B3 the empty state leads to setting up a Scan-Bridge', async ({ page, context }) => {
	await hub(page, { devices: [] });
	await open(page, context);
	const setup = page.getByTestId('scan-setup');
	await expect(setup).toContainText('HUB_URL');
	await expect(setup).toContainText('HUB_TENANT_ID');
	await expect(setup).toContainText('HUB_TOKEN_FILE');
	await expect(page.getByTestId('dms-nav-scanner')).toHaveText('Netzwerkscanner & Teilen');
	await a11y(page);
	await shots(page, 'kein-scanner');
	await page.getByTestId('scan-setup-token').click();
	await expect(page.getByTestId('tokens-title')).toBeVisible();
	await expect(page.getByTestId('token-scope').locator('option')).toContainText(['Scan-Bridge']);
});

test('B4 loading, waiting, reading, transferring and cancelling are shown', async ({ page, context }) => {
	const h = await hub(page);
	await open(page, context);
	h.hold = true;
	await page.reload();
	await expect(page.getByTestId('scan-loading')).toBeVisible();
	await shots(page, 'laden');
	h.hold = false;
	await page.reload();
	for (const [name, job, text] of [
		['wartet', scanJob('queued', { pages: 0 }), 'Wartet auf die Scan-Bridge'],
		['liest', scanJob('scanning', { pages: 2 }), 'Der Scanner liest ein'],
		['uebertraegt', scanJob('uploading'), 'wird übertragen'],
		['bricht-ab', scanJob('scanning', { command: 'cancel' }), 'Wird abgebrochen']
	] as const) {
		h.job = job;
		await start(page);
		await expect(page.getByTestId('scan-status')).toContainText(text);
		await a11y(page);
		await shots(page, name);
		h.job = scanJob('failed', { error_code: 'scan_failed' });
		await page.getByTestId('scan-new').click();
	}
});

test('B5 a busy scanner can be taken over, with the time it frees itself', async ({ page, context }) => {
	await hub(page, { devices: [scanner({ busy: true, job_id: 'job-1' })] });
	await open(page, context);
	await expect(page.getByTestId('scan-device').locator('option')).toContainText(['belegt']);
	await expect(page.getByTestId('scan-busy')).toContainText('10 Minuten');
	await expect(page.getByTestId('scan-start')).toBeDisabled();
	await shots(page, 'belegt');
	await page.getByTestId('scan-take-over').click();
	await expect(page.getByTestId('scan-status')).toHaveAttribute('data-state', 'waiting_for_page');
	await expect(page.getByTestId('scan-cancel')).toBeVisible();
});

test('B6 keyboard focus follows every state change', async ({ page, context }) => {
	const h = await hub(page);
	await open(page, context);
	const heading = page.getByTestId('scan-job-title');
	await page.getByTestId('scan-start').press('Enter');
	await expect(heading).toBeFocused();
	await page.getByTestId('scan-next').press('Enter');
	await expect(heading).toBeFocused();
	h.job = scanJob('waiting_for_page', { pages: 4 });
	await expect(page.getByTestId('scan-finish')).toBeEnabled();
	await page.getByTestId('scan-finish').focus();
	h.job = scanJob('done', { document_id: '00000000-0000-0000-0000-000000000001' }); // arrives by polling, the focused button vanishes
	await expect(page.getByTestId('scan-open')).toBeVisible();
	await expect(heading).toBeFocused();
	await page.getByTestId('scan-new').press('Enter');
	await expect(page.getByTestId('scan-device')).toBeFocused();
	h.job = scanJob('waiting_for_page');
	await page.getByTestId('scan-start').press('Enter');
	await page.getByTestId('scan-cancel').press('Enter');
	await page.getByTestId('scan-cancel-dialog-confirm').press('Enter');
	await expect(heading).toBeFocused();
});
