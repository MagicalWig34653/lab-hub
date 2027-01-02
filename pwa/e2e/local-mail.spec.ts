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

async function pictures(page: Page, name: string, fullPage = true) {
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
			await page.screenshot({ path: `${dir}/local-mail-${name}-${width}-${colorScheme}.png`, fullPage });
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
	await page.getByTestId('source-connect').click();
}

async function startImport(page: Page, address: string) {
	await page.goto('/dms/imports');
	await page.getByTestId('import-kind-api').check();
	await page.getByTestId('import-base-url').fill(address);
	await page.getByTestId('import-token').fill('placeholder-token');
	await page.getByTestId('import-start').click();
	return page.getByTestId('import-form-error');
}

async function connectService(page: Page, address: string) {
	await page.goto('/settings/webhooks');
	await page.getByRole('button', { name: 'Dienst verbinden' }).first().click();
	const dialog = page.getByRole('dialog', { name: 'Dienst verbinden' });
	await dialog.getByLabel('Zieladresse').fill(address);
	await dialog.getByRole('checkbox', { name: 'Dokument eingeordnet' }).check();
	await dialog.getByRole('button', { name: 'Verbinden', exact: true }).click();
	return dialog;
}

test('mail from a server in the own network', async ({ context, page }) => {
	test.setTimeout(240_000);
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
		await expect(page.getByTestId('source-connect-error')).toContainText('Dieser Server steht im eigenen Netz. Verbindungen dorthin sind in diesem Hub gesperrt');
		await pictures(page, 'blocked');
		await expect(await startImport(page, `https://${host}`)).toHaveText('Diese Adresse liegt im eigenen Netz. Verbindungen dorthin sind in diesem Hub gesperrt. Frage die Person, die den Hub betreibt.');
		await pictures(page, 'blocked-import');
		await expect((await connectService(page, 'http://192.168.10.20:5678/hub')).getByText(/^Diese Adresse liegt im eigenen Netz/)).toBeVisible();
		await pictures(page, 'blocked-service', false);
		return;
	}

	// The hub itself is no device in the network: refused with the real reason, also without a setting.
	await openSourceForm(page, 'localhost');
	await expect(page.getByTestId('source-connect-error')).toContainText('Der Name zeigt auf den Hub selbst');
	await pictures(page, 'hub-itself');
	await expect(await startImport(page, 'https://localhost')).toContainText('Sie zeigt auf den Hub selbst');
	await pictures(page, 'hub-itself-import');
	await expect((await connectService(page, 'https://localhost/hub')).getByText(/Sie zeigt auf den Hub selbst/)).toBeVisible();
	await pictures(page, 'hub-itself-service', false);
	await expect((await connectService(page, 'http://93.184.216.34/hub')).getByText(/HTTPS nötig/)).toBeVisible();
	await pictures(page, 'plain-internet-service', false);
	await page.goto('/dms/sources');

	await openSourceForm(page, host);
	await expect(page.getByTestId('source-connection')).toContainText('Verbunden');
	// the mail may be older than today; the images setting keeps the proof that an embedded logo is no document
	await page.getByTestId('folder-older').click();
	await page.getByTestId('folder-images').click();
	await expect(page.getByTestId('folder-preview')).toContainText('Stromrechnung Januar');
	await pictures(page, 'connected');
	await page.getByTestId('source-save').click();
	await expect(page.getByTestId('source-saved')).toBeVisible();
	const row = page.getByTestId('source-row').filter({ hasText: 'Posteingang Büro' });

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
