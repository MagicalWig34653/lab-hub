import AxeBuilder from '@axe-core/playwright';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import type { Locator, Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 2769FC47 against the REAL backend, worker and an IMAP server (scripts/e2e-dms-mail.sh, GreenMail): an admin chooses that only the text of marked
// mails comes in as a PDF, and marks a mail that was read long ago. Its text arrives once, and the mail stays as it was. Synthetic mails only.
const run = promisify(execFile);
const { E2E_SETUP_TOKEN: setupToken, E2E_APP_BIN: appBin, E2E_IMAP_PORT: imapPort, E2E_SMTP_PORT: smtpPort, E2E_MAIL_PASSWORD: mailPassword } = process.env;
test.skip(!setupToken || !appBin || !imapPort || !smtpPort || !mailPassword, 'needs a mail server, use scripts/e2e-dms-mail.sh');

const MARKED = 'Bestellung 4711 bestätigt';
const OTHER = 'Newsletter im Dezember';

let worker: ChildProcess | undefined;
test.afterAll(async () => {
	const w = worker;
	if (!w || w.exitCode !== null) return;
	await new Promise<void>((done) => {
		w.once('exit', () => done());
		w.kill('SIGTERM');
		setTimeout(() => w.kill('SIGKILL'), 5000).unref();
	});
});

async function sendMail(id: string, from: string, subject: string, text: string) {
	const encoded = `=?utf-8?B?${Buffer.from(subject).toString('base64')}?=`;
	const mail = [
		`From: ${from}`, 'To: intake@example.org', `Subject: ${encoded}`, `Message-ID: <${id}@example.org>`, 'Date: Thu, 10 Dec 2026 10:00:00 +0100', 'MIME-Version: 1.0',
		'Content-Type: text/plain; charset=utf-8', 'Content-Transfer-Encoding: 8bit', '', text, ''
	].join('\r\n');
	const dir = mkdtempSync(join(tmpdir(), 'labhub-mail-'));
	try {
		writeFileSync(join(dir, 'mail.eml'), mail);
		await run('curl', ['-fsS', '--max-time', '20', '--mail-from', 'sender@example.org', '--mail-rcpt', 'intake@example.org', '--upload-file', join(dir, 'mail.eml'), `smtp://127.0.0.1:${smtpPort}`]);
	} finally {
		rmSync(dir, { recursive: true });
	}
}

/** One IMAP command in a folder, as the mail program of the person would send it. */
async function imap(command: string, folder = '') {
	return (await run('curl', ['-fsSk', '--max-time', '20', '--user', `intake:${mailPassword}`, '-X', command, `imaps://127.0.0.1:${imapPort}/${folder}`])).stdout;
}
const flags = async () => (await imap('FETCH 1:* (FLAGS)', 'INBOX')).split('\n').filter((l) => l.includes('FLAGS')).map((l) => l.replace('\\Recent', '').replace(/\s+/g, ' ').trim());

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string, focus?: Locator) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	for (const [width, height] of [[1280, 860], [820, 1100], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.waitForTimeout(600); // colours fade
			if (focus) await focus.evaluate((el) => el.scrollIntoView({ block: el.clientHeight > innerHeight - 160 ? 'start' : 'center' }));
			else await page.evaluate(() => window.scrollTo(0, 0));
			if (dir) await page.screenshot({ path: `${dir}/mail-rules-${name}-${scheme}-${width}.png` });
			await expectNoSeriousA11y(page);
		}
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), `${name}: no sideways scrolling at ${width} px`).toBe(true);
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('card 2769FC47: only the text of marked mails comes in, also for a mail that was read before', async ({ page, context }) => {
	test.setTimeout(300_000);
	await sendMail('order', 'Muster Shop <shop@example.org>', MARKED, 'Guten Tag,\r\n\r\nvielen Dank für die Bestellung.\r\n\r\nBestellnummer: 4711\r\nSumme: 48,90 EUR\r\n\r\nFreundliche Grüße\r\nMuster Shop');
	await sendMail('news', 'Muster Shop <news@example.org>', OTHER, 'Neues aus dem Laden.');
	for (const folder of ['B&APw-ro', 'Belege', 'Archiv']) await imap(`CREATE "${folder}"`);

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

	// 1. the form: never, then by rule; folders and colours come from the mail server
	await page.goto('/dms/sources');
	await page.getByTestId('source-new-mail').click();
	const section = page.getByTestId('source-body');
	const sentence = page.getByTestId('rule-sentence');
	await expect(sentence).toHaveText('Der Mailtext wird nie aufgenommen.');
	await shots(page, 'form-never', section);
	await page.getByTestId('source-body-rules').click();
	await shots(page, 'form-no-connection', section);
	await page.getByTestId('source-name').fill('Posteingang');
	await page.getByTestId('source-host').fill('localhost');
	await page.getByTestId('source-port').fill(imapPort!);
	await page.getByTestId('source-username').fill('intake');
	await page.getByTestId('source-password').fill('falsch');
	await page.getByTestId('source-keep-mail').selectOption('never');
	await page.getByTestId('rule-folders-load').click();
	await expect(page.getByTestId('rule-folders-state')).toContainText('Die Ordner konnten nicht geladen werden.');
	await shots(page, 'form-load-error', section);
	await page.getByTestId('source-password').fill(mailPassword!);
	// the answer is held back long enough to look at the placeholder
	let answer = () => {};
	const held = new Promise<void>((resolve) => (answer = resolve));
	await page.route('**/dms/sources/mail-folders', async (route) => (await held, await route.continue()));
	await page.getByTestId('rule-folders-load').click();
	await expect(page.getByTestId('rule-skeleton')).toBeVisible();
	await shots(page, 'form-loading', section);
	answer();
	await expect(page.getByTestId('rule-folders-state'), 'folders are there').toHaveText('');
	const condition = (n: number) => page.getByTestId('rule-condition').nth(n);
	await page.getByTestId('rule-add').click();
	await condition(0).getByTestId('rule-type').selectOption('folder');
	await expect(condition(0).getByTestId('rule-value').locator('option')).toHaveText(['Posteingang', 'Archiv', 'Belege', 'Büro']);
	await condition(0).getByTestId('rule-value').selectOption('Büro');
	await page.getByTestId('rule-add').click();
	await condition(1).getByTestId('rule-type').selectOption('flag');
	await condition(1).getByTestId('rule-value').selectOption('orange');
	await expect(sentence).toHaveText('Der Mailtext wird aufgenommen, wenn die Mail im Ordner „Büro“ liegt oder orange markiert ist.');
	await shots(page, 'form-two-conditions', section);
	await condition(0).getByTestId('rule-remove').click();
	await condition(0).getByTestId('rule-value').selectOption('any');
	await expect(sentence).toHaveText('Der Mailtext wird aufgenommen, wenn die Mail markiert ist.');
	await shots(page, 'form-marked', section);
	await page.getByTestId('source-save').click();
	const source = page.getByTestId('source-row');
	await expect(source.getByTestId('source-body-state')).toHaveText('Der Mailtext wird aufgenommen, wenn die Mail markiert ist.');

	// a mail marked after saving but before the first fetch stays out; the list says so until then
	const waiting = source.getByTestId('source-rule-waiting');
	await expect(waiting).toHaveText('Der erste Abruf steht noch aus. Mails, die bis dahin schon passen, bleiben draußen.');
	await shots(page, 'source-waiting');
	await imap('STORE 2 +FLAGS (\\Flagged)', 'INBOX');

	// 2. the worker reads both mails; no text comes in
	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.mail.poll', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });
	const stats = async (text: string) =>
		expect(async () => {
			await page.getByTestId('source-refresh').click();
			await expect(source.getByTestId('source-stats')).toContainText(text, { timeout: 1000 });
		}).toPass({ timeout: 60_000 });
	await stats('Nachrichten: 2');
	await expect(waiting, 'the first fetch is done').toHaveCount(0);
	for (const line of await flags()) expect(line, 'read by now').toContain('\\Seen');
	await page.goto('/dms');
	const empty = page.getByTestId('dms-empty').getByText('Noch keine Dokumente.');
	await expect(empty, 'the empty list, not the loading one').toBeVisible();
	await expect(page.getByTestId('dms-row')).toHaveCount(0);
	await shots(page, 'documents-before', empty);

	// 3. the person marks the read mail orange in Apple Mail; the next run takes its text in
	await imap('STORE 1 +FLAGS (\\Flagged $MailFlagBit0)', 'INBOX');
	const before = await flags();
	expect(before[0]).toContain('\\Flagged');
	await page.goto('/dms/sources');
	await source.getByTestId('source-run').click();
	await stats('aufgenommen: 1');
	await shots(page, 'source-list');
	expect(await flags(), 'neither read state nor mark nor place changed').toEqual(before);
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);
	await expect(page.getByTestId('dms-row')).toContainText(MARKED);
	await shots(page, 'documents-after', page.getByTestId('dms-row'));
	await page.getByTestId('dms-row').getByRole('link').first().dblclick();
	await expect(page.getByRole('heading', { name: MARKED }).first()).toBeVisible();
	const [download] = await Promise.all([page.waitForEvent('download'), page.getByRole('link', { name: 'Original herunterladen' }).click()]);
	const pdf = readFileSync(await download.path());
	expect(pdf.subarray(0, 5).toString()).toBe('%PDF-');
	expect(pdf.includes('Bestellnummer: 4711'), 'the PDF holds the text of the mail').toBe(true);
	if (process.env.E2E_SCREENSHOT_DIR) writeFileSync(join(process.env.E2E_SCREENSHOT_DIR, 'mail-rules-text.pdf'), pdf);

	// 4. another run finds nothing new
	await page.goto('/dms/sources');
	await source.getByTestId('source-run').click();
	await stats('Nachrichten: 0');
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);

	// 5. editing shows the rule again, with the folders of the server
	await page.goto('/dms/sources');
	await source.getByTestId('source-edit').click();
	await expect(condition(0).getByTestId('rule-value')).toHaveValue('any');
	await expect(page.getByTestId('rule-colors')).toContainText('Apple Mail und Thunderbird');
});
