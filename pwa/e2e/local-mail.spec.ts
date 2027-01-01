import { spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, openSync } from 'node:fs';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 7B6E2581, real backend, worker and IMAP server with a private address (scripts/e2e-local-mail.sh).
// E2E_LOCAL_MAIL=allowed: nothing is set, the mail arrives. E2E_LOCAL_MAIL=blocked: DMS_ALLOW_INTERNAL_TARGETS=false refuses the server.
const setupToken = process.env.E2E_SETUP_TOKEN;
const mode = process.env.E2E_LOCAL_MAIL;
const host = process.env.E2E_MAIL_HOST!;
test.skip(!setupToken || !mode, 'E2E_SETUP_TOKEN/E2E_LOCAL_MAIL not set: needs scripts/e2e-local-mail.sh');

let worker: ChildProcess | undefined;
test.afterAll(() => void worker?.kill('SIGTERM'));

async function pictures(page: Page, name: string) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [width, height] of [[1280, 900], [390, 844]]) {
		await page.setViewportSize({ width, height });
		for (const colorScheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme });
			// The sticky header would cover a message that was scrolled into view.
			await page.evaluate(() => { (document.activeElement as HTMLElement | null)?.blur(); window.scrollTo(0, 0); });
			await page.waitForTimeout(600); // colours fade
			await page.screenshot({ path: `${dir}/local-mail-${name}-${width}-${colorScheme}.png`, fullPage: true });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

async function openSourceForm(page: Page, server: string) {
	await page.getByTestId('source-new-mail').click();
	await page.getByTestId('source-name').fill('Posteingang Büro');
	await page.getByTestId('source-host').fill(server);
	await page.getByTestId('source-username').fill(process.env.E2E_MAIL_USER!);
	await page.getByTestId('source-password').fill(process.env.E2E_MAIL_PASSWORD!);
	await page.getByTestId('source-save').click();
}

test('mail from a server in the own network', async ({ context, page }) => {
	test.setTimeout(120_000);
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Mara Muster');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
	await page.goto('/dms/sources');

	if (mode === 'blocked') {
		await openSourceForm(page, host);
		await expect(page.getByText(/der Betreiber hat Geräte im eigenen Netz gesperrt/)).toBeVisible();
		await pictures(page, 'blocked');
		return;
	}

	// The hub itself is no device in the network: refused with the real reason, also without a setting.
	await openSourceForm(page, 'localhost');
	await expect(page.getByText(/Der Name zeigt auf den Hub selbst/)).toBeVisible();
	await page.getByTestId('source-cancel').click();

	await openSourceForm(page, host);
	await expect(page.getByTestId('source-saved')).toBeVisible();
	const row = page.getByTestId('source-row').filter({ hasText: 'Posteingang Büro' });
	await row.getByTestId('source-test').click();
	await expect(row.getByTestId('source-test-result')).toHaveAttribute('data-ok', 'true', { timeout: 30_000 });
	await expect(row.getByTestId('source-test-result')).toContainText('ungelesene Nachrichten: 1');
	await pictures(page, 'connected');

	const log = openSync(`${process.env.TMPDIR ?? '/tmp'}/labhub-e2e-local-mail-worker.log`, 'a');
	worker = spawn(process.env.E2E_APP_BIN!, ['worker', '--kinds', 'dms.mail.poll', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });
	const queued = page.waitForResponse((r) => r.request().method() === 'POST' && r.url().endsWith('/run'));
	await row.getByTestId('source-run').click();
	expect((await queued).status()).toBe(202);
	await expect(async () => {
		await page.getByTestId('source-refresh').click();
		await expect(row).toHaveAttribute('data-status', 'ok', { timeout: 1_000 });
	}).toPass({ timeout: 45_000 });
	await page.goto('/dms');
	await expect(page.getByText(/stromrechnung[- ]januar/i).first()).toBeVisible();
	await expect(page.getByText(/signatur[- ]logo/i)).toHaveCount(0);
	await pictures(page, 'document');
});
