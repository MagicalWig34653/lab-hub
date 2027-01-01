import { spawn, type ChildProcess } from 'node:child_process';
import { openSync } from 'node:fs';
import { connect, createServer, type Socket } from 'node:net';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card DA824314 against the REAL backend and worker (scripts/e2e-dms-source-stall.sh): a mail server that stops answering ends the run at the
// deadline and the next run reads the mail box again; a worker killed on every attempt leaves no source without a next run. The mail server is
// GreenMail behind a local relay that can go silent. Pictures (light/dark, 1280, 820 and 390 px) go to E2E_SCREENSHOT_DIR when set.
const { E2E_SETUP_TOKEN: setupToken, E2E_APP_BIN: appBin, E2E_IMAP_PORT: imapPort, E2E_RELAY_PORT: relayPort, E2E_MAIL_PASSWORD: mailPassword } = process.env;
test.skip(!setupToken || !appBin || !imapPort || !relayPort || !mailPassword, 'needs a mail server, use scripts/e2e-dms-source-stall.sh');

let silent = true;
let connections = 0;
const sockets = new Set<Socket>();
const relay = createServer((client) => {
	connections += 1;
	sockets.add(client);
	client.on('error', () => {});
	client.on('close', () => sockets.delete(client));
	if (silent) return; // accepted, never answered
	const server = connect(Number(imapPort), '127.0.0.1');
	server.on('error', () => client.destroy());
	client.pipe(server).pipe(client);
});

let worker: ChildProcess | undefined;
function startWorker() {
	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.mail.poll', '--poll-ms', '300', '--lease-seconds', '6'], { env: process.env, stdio: ['ignore', log, log] });
}
async function killWorker() {
	const w = worker;
	if (!w || w.exitCode !== null || w.signalCode !== null) return;
	await new Promise<void>((done) => {
		w.once('exit', () => done());
		w.kill('SIGKILL');
	});
}

test.beforeAll(() => new Promise<void>((done) => void relay.listen(Number(relayPort), '127.0.0.1', done)));
test.afterAll(async () => {
	await killWorker();
	for (const s of sockets) s.destroy();
	relay.close();
});

async function shots(page: Page, name: string) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (!dir) return;
	for (const [width, height] of [[1280, 860], [820, 1180], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.waitForTimeout(600); // colours fade
			await page.screenshot({ path: `${dir}/stall-${name}-${scheme}-${width}.png`, fullPage: true });
		}
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('card DA824314: a stalled mail source is ended at the deadline and polled again', async ({ page, context }) => {
	test.setTimeout(420_000);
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
	await page.getByTestId('source-new-mail').click();
	await page.getByTestId('source-name').fill('Posteingang');
	await page.getByTestId('source-host').fill('localhost');
	await page.getByTestId('source-port').fill(relayPort!);
	await page.getByTestId('source-username').fill('intake');
	await page.getByTestId('source-password').fill(mailPassword!);
	// connecting and the preview need an answering server; it falls silent again before the first run
	silent = false;
	await page.getByTestId('source-connect').click();
	await expect(page.getByTestId('folder-preview-empty')).toBeVisible();
	silent = true;
	await page.getByTestId('source-save').click();
	const source = page.getByTestId('source-row');
	await expect(source).toHaveCount(1);

	const until = (check: () => Promise<void>) =>
		expect(async () => {
			await page.getByTestId('source-refresh').click();
			await check();
		}).toPass({ timeout: 90_000 });
	const answersAgain = async () => {
		silent = false;
		await page.getByTestId('source-run').click();
		await until(async () => {
			await expect(source.getByTestId('source-error')).toHaveCount(0, { timeout: 1000 });
			await expect(source.getByTestId('source-stats')).toBeVisible({ timeout: 1000 });
		});
	};

	// 1. the server accepts the connection and stays silent: the run ends at the session deadline
	startWorker();
	await until(() => expect(source.getByTestId('source-error')).toContainText('nicht rechtzeitig geantwortet', { timeout: 1000 }));
	await shots(page, '1-timeout');
	await page.goto('/dms/inbox');
	await expect(page.getByRole('main')).toContainText('Der Mailserver hat nicht rechtzeitig geantwortet.');
	await shots(page, '2-inbox');
	await page.goto('/dms/sources');

	// 2. the next run reads the mail box again
	await answersAgain();
	await shots(page, '3-read-again');

	// 3. the worker dies on all three attempts of one run: the source gets a new run and says what happened
	silent = true;
	const before = connections;
	await page.getByTestId('source-run').click();
	for (let attempt = 1; attempt <= 3; attempt++) {
		await expect.poll(() => connections, { timeout: 60_000 }).toBe(before + attempt);
		await killWorker();
		startWorker();
	}
	await until(() => expect(source.getByTestId('source-error')).toContainText('abgebrochen, ohne fertig zu werden', { timeout: 1000 }));
	await shots(page, '4-aborted');
	await answersAgain();
	await shots(page, '5-read-after-abort');
});
