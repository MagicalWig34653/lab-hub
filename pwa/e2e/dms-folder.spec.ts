import AxeBuilder from '@axe-core/playwright';
import { spawn, type ChildProcess } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, openSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 41210BBA against the REAL backend and worker: missing permissions in the consume folder are named at the source and one
// blocked file does not hold up the others. Needs a non-root user (permission bits). Runs on a fresh database:
// E2E_FOLDER=1 E2E_SPEC=e2e/dms-folder.spec.ts scripts/e2e-dms-ocr-failure.sh. Synthetic files only.
const { E2E_SETUP_TOKEN: setupToken, E2E_APP_BIN: appBin, E2E_SCREENSHOT_DIR: shotDir } = process.env;
test.skip(!setupToken || !appBin || !process.env.E2E_FOLDER, 'E2E_SETUP_TOKEN/E2E_APP_BIN/E2E_FOLDER not set');

let worker: ChildProcess | undefined;
const root = mkdtempSync(join(tmpdir(), 'labhub-consume-'));
test.afterAll(() => {
	worker?.kill('SIGTERM');
});

const pdf = (name: string) => `%PDF-1.4\n% synthetic ${name}\n%%EOF\n`;

async function shots(page: Page, name: string) {
	for (const [width, height] of [[1280, 860], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.waitForTimeout(600); // colours fade
			await page.getByTestId('source-row').evaluate((el) => el.scrollIntoView({ block: 'end' }));
			if (shotDir) await page.screenshot({ path: `${shotDir}/folder-${name}-${scheme}-${width}.png` });
			const { violations } = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa']).analyze();
			expect(violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
		}
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth)).toBe(true);
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('card 41210BBA: the consume folder names missing permissions and takes in the other files', async ({ page, context }) => {
	test.setTimeout(420_000);
	if (shotDir) mkdirSync(shotDir, { recursive: true });
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Inhaber Test');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	await page.goto('/dms/sources');
	await page.getByTestId('source-new-folder').click();
	await page.getByTestId('source-name').fill('Scanner-Ordner');
	await page.getByTestId('source-path').fill('eingang');
	await page.getByTestId('source-interval').fill('10');
	await page.getByTestId('source-stable').fill('0');
	const serverPath = await page.getByTestId('server-path').innerText();
	const dir = join(root, serverPath);
	mkdirSync(dir, { recursive: true });
	writeFileSync(join(dir, 'a-gesperrt.pdf'), pdf('locked'), { mode: 0o000 });
	writeFileSync(join(dir, 'b-lieferschein.pdf'), pdf('delivery note'));
	await page.getByTestId('source-save').click();
	const source = page.getByTestId('source-row');
	await expect(source).toBeVisible();

	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.folder.scan', '--poll-ms', '300'], { env: { ...process.env, DMS_FOLDER_ROOT: root }, stdio: ['ignore', log, log] });
	const runUntil = async (code: string) => {
		await expect(async () => {
			await source.getByTestId('source-run').click({ timeout: 2000 });
			await page.waitForTimeout(1500);
			await page.getByTestId('source-refresh').click();
			await expect(source.getByTestId('source-error')).toHaveAttribute('data-code', code, { timeout: 1000 });
		}).toPass({ timeout: 90_000 });
	};

	// 1. one file may not be read: it is named, the other one arrives
	await runUntil('file_not_readable');
	await expect(source.getByTestId('source-error')).toContainText('darf der Hub nicht lesen');
	expect(readdirSync(join(dir, 'processed'))).toContain('b-lieferschein.pdf');
	await shots(page, 'file-not-readable');

	// 2. the whole folder may not be read: an error, not an empty folder
	chmodSync(dir, 0o000);
	await runUntil('folder_not_readable');
	await expect(source.getByTestId('source-error')).toContainText('darf diesen Ordner nicht lesen');
	await shots(page, 'folder-not-readable');

	// 3. files can be read but not moved away: taken in, and said
	chmodSync(dir, 0o755);
	chmodSync(join(dir, 'a-gesperrt.pdf'), 0o644);
	chmodSync(join(dir, 'processed'), 0o555);
	await runUntil('file_not_movable');
	await expect(source.getByTestId('source-error')).toContainText('nicht verschieben');
	await shots(page, 'file-not-movable');
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	chmodSync(join(dir, 'processed'), 0o755);
});
