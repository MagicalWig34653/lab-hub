import AxeBuilder from '@axe-core/playwright';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, mkdtempSync, openSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 96C2AA27 against the REAL backend, worker and a Dovecot IMAP server with rawlog (scripts/e2e-dms-mailbox.sh): a mailbox with
// per-folder settings, set up in the UI. The rawlog proves that a mail from before the date boundary is never fetched. The mailbox is
// changed and inspected with doveadm, which writes no rawlog, so every logged command comes from the hub. Synthetic mails only.
const run = promisify(execFile);
const { E2E_SETUP_TOKEN: setupToken, E2E_APP_BIN: appBin, E2E_IMAP_PORT: imapPort, E2E_MAIL_PASSWORD: mailPassword, E2E_MAIL_CONTAINER: mailServer } = process.env;
test.skip(!setupToken || !appBin || !imapPort || !mailPassword || !mailServer, 'needs a mail server, use scripts/e2e-dms-mailbox.sh');

const OLD = { id: 'old@example.org', subject: 'Altbestand Mietvertrag 2025', body: 'Kennzeichen-Altbestand-77123', file: 'altbestand-2025.pdf' };
const NEW = { id: 'power@example.org', subject: 'Stromrechnung Dezember', body: 'Anbei die Rechnung.', file: 'Stromrechnung-Dezember.pdf' };
const NEWS = { id: 'news@example.org', subject: 'Neues aus dem Laden', body: 'Im Januar haben wir neue Ware.', file: '' };
const RECEIPT = { id: 'receipt@example.org', subject: 'Quittung Büromaterial', body: 'Vielen Dank für den Einkauf.', file: 'Quittung-Buero.pdf' };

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

const curl = (...args: string[]) => run('curl', ['-fsSk', '--max-time', '20', '--user', `intake:${mailPassword}`, ...args]);
const inServer = async (...args: string[]) => (await run('docker', ['exec', mailServer!, ...args], { maxBuffer: 32 * 1024 * 1024 })).stdout;

/** APPEND into a folder; curl stores the mail as already read. */
async function deliver(folder: string, mail: typeof OLD, date: string) {
	const word = (text: string) => (/^[\x20-\x7e]*$/.test(text) ? text : `=?utf-8?B?${Buffer.from(text).toString('base64')}?=`);
	const lines = ['From: Muster Werke <post@example.org>', 'To: intake@example.org', `Subject: ${word(mail.subject)}`, `Message-ID: <${mail.id}>`, `Date: ${date}`, 'MIME-Version: 1.0'];
	const text = ['Content-Type: text/plain; charset=utf-8', 'Content-Transfer-Encoding: 8bit', '', mail.body];
	if (mail.file) {
		const pdf = Buffer.from(`%PDF-1.4\n% synthetic ${mail.id}\n%%EOF\n`).toString('base64');
		lines.push('Content-Type: multipart/mixed; boundary="part"', '', '--part', ...text, '', '--part', `Content-Type: application/pdf; name="${mail.file}"`,
			`Content-Disposition: attachment; filename="${mail.file}"`, 'Content-Transfer-Encoding: base64', '', pdf, '--part--', '');
	} else lines.push(...text, '');
	const dir = mkdtempSync(join(tmpdir(), 'labhub-mail-'));
	try {
		writeFileSync(join(dir, 'mail.eml'), lines.join('\r\n'));
		await curl('-T', join(dir, 'mail.eml'), `imaps://127.0.0.1:${imapPort}/${folder}`);
	} finally {
		rmSync(dir, { recursive: true });
	}
}

const byId = (folder: string, mail: typeof OLD) => ['mailbox', folder, 'header', 'message-id', mail.id];
async function field(name: 'uid' | 'flags', folder: string, mail: typeof OLD) {
	const out = await inServer('doveadm', 'fetch', '-u', 'intake', name, ...byId(folder, mail));
	const found = new RegExp(`^${name}: ?(.*)$`, 'm').exec(out);
	expect(found, `${mail.subject} is in ${folder}`).not.toBeNull();
	return found![1].split(/\s+/).filter((v) => v && v !== '\\Recent').sort();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (dir) mkdirSync(dir, { recursive: true });
	for (const [device, width, height] of [['desktop', 1440, 900], ['iphone', 390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.evaluate(() => { (document.activeElement as HTMLElement | null)?.blur(); window.scrollTo(0, 0); });
			await page.waitForTimeout(600); // colours fade
			if (dir) await page.screenshot({ path: `${dir}/mailbox-${name}-${device}-${scheme}.png`, fullPage: true });
			await expectNoSeriousA11y(page);
		}
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), `${name}: no sideways scrolling at ${width} px`).toBe(true);
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

/** The client commands of one rawlog file, with the folder that was open for each. */
function commands(log: string) {
	let folder = '';
	return log.split(/\r?\n/).map((raw) => {
		const line = raw.replace(/^\d+\.\d+ /, '');
		const opened = /^\S+ (?:SELECT|EXAMINE) "?([^"]*)"?$/i.exec(line);
		if (opened) folder = opened[1];
		return { folder, line };
	});
}
const inSet = (set: string, uid: number) =>
	set.split(',').some((part) => {
		const [a, b = a] = part.split(':').map((v) => (v === '*' ? Infinity : Number(v)));
		return uid >= Math.min(a, b) && uid <= Math.max(a, b);
	});

test('card 96C2AA27: a mailbox with folders, and a mail from before the date is never fetched', async ({ page, context }) => {
	test.setTimeout(420_000);
	for (const folder of ['Archiv', 'Belege', 'B&APw-ro']) await curl('-X', `CREATE "${folder}"`, `imaps://127.0.0.1:${imapPort}/`);
	await deliver('INBOX', OLD, 'Wed, 15 Jan 2025 10:00:00 +0100');
	await deliver('INBOX', NEW, 'Thu, 10 Dec 2026 10:00:00 +0100');
	await deliver('INBOX', NEWS, 'Fri, 11 Dec 2026 10:00:00 +0100');
	await deliver('Belege', RECEIPT, 'Sat, 12 Dec 2026 10:00:00 +0100');
	await inServer('doveadm', 'flags', 'remove', '-u', 'intake', '\\Seen', ...byId('Belege', RECEIPT));
	const oldUid = Number((await field('uid', 'INBOX', OLD))[0]);
	const newUid = Number((await field('uid', 'INBOX', NEW))[0]);
	const before = { old: await field('flags', 'INBOX', OLD), new: await field('flags', 'INBOX', NEW), receipt: await field('flags', 'Belege', RECEIPT) };
	expect(before.new, 'read long ago').toContain('\\Seen');
	expect(before.receipt).not.toContain('\\Seen');
	await inServer('sh', '-c', 'rm -f /tmp/rawlog/*'); // the seeding logged in as well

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

	// 1. connect the mailbox
	await page.goto('/dms/sources');
	await page.getByTestId('source-new-mail').click();
	await page.getByTestId('source-name').fill('Büro-Postfach');
	await page.getByTestId('source-host').fill('localhost');
	await page.getByTestId('source-port').fill(imapPort!);
	await page.getByTestId('source-username').fill('intake');
	await page.getByTestId('source-password').fill(mailPassword!);
	await shots(page, 'connect');
	await page.getByTestId('source-connect').click();
	await expect(page.getByTestId('source-connection')).toContainText('Verbunden');

	// 2. folders of the server, each with its own settings, and the preview before anything is saved
	const add = page.getByTestId('source-add-folder');
	await expect(add.locator('option')).toHaveText(['Ordner hinzufügen …', 'Archiv', 'Belege', 'Büro']);
	const open = (folder: string) => page.locator(`[data-testid="source-folder"][data-folder="${folder}"]`).getByTestId('folder-toggle').click();
	await add.selectOption('Büro');
	await expect(page.getByTestId('folder-preview-empty')).toHaveText('In diesem Ordner liegen keine Mails.');
	await add.selectOption('Belege');
	await page.getByTestId('folder-mail-pdf').selectOption('never');
	await page.getByTestId('folder-after').selectOption('flag');
	await page.getByTestId('folder-color').selectOption('orange');
	await expect(page.getByTestId('folder-sentence')).toContainText('Danach ist die Mail markiert, Farbe Orange.');
	await expect(page.getByTestId('folder-preview-mail')).toContainText(RECEIPT.subject);

	await open('INBOX');
	await page.getByTestId('folder-since').fill('2026-06-01');
	await expect(page.getByTestId('folder-sentence')).toContainText('Mails vor dem 01.06.2026 ruft der Hub nicht ab. Im Postfach ändert sich nichts.');
	const mails = page.getByTestId('folder-preview-mail');
	await expect(mails).toHaveCount(2);
	await expect(mails.filter({ hasText: NEW.subject }).getByTestId('folder-preview-result')).toHaveText('1 PDF');
	await expect(mails.filter({ hasText: NEWS.subject }).getByTestId('folder-preview-result')).toHaveText('Nichts zu importieren');
	await expect(page.getByTestId('folder-preview')).toHaveAttribute('aria-busy', 'false');
	await expect(page.getByTestId('folder-preview')).not.toContainText(OLD.subject);
	await shots(page, 'folders');

	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { memberships: { tenant_id: string }[] };
	const sources = await (await context.request.get(`/api/v1/tenants/${session.memberships[0].tenant_id}/dms/sources`)).json();
	expect(sources.items, 'the preview saved nothing').toEqual([]);

	await page.getByTestId('source-save').click();
	const source = page.getByTestId('source-row');
	await expect(source.getByTestId('source-folders')).toContainText('Büro');

	// 3. the worker imports the PDF of the read mail and of the receipt; nothing from before the date
	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.mail.poll', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });
	const stats = async (...texts: string[]) =>
		expect(async () => {
			await page.getByTestId('source-refresh').click();
			for (const text of texts) await expect(source.getByTestId('source-stats')).toContainText(text, { timeout: 1000 });
		}).toPass({ timeout: 60_000 });
	await stats('aufgenommen: 2');
	await expect(source.getByTestId('source-log-entry')).toHaveCount(2);
	await shots(page, 'log');

	expect(await field('flags', 'INBOX', NEW), 'a read mail stays as it was').toEqual(before.new);
	expect(await field('flags', 'INBOX', OLD)).toEqual(before.old);
	const marked = await field('flags', 'Belege', RECEIPT);
	expect(marked).toContain('\\Flagged');
	expect(marked).toContain('$MailFlagBit0'); // orange
	expect(marked, 'flagging does not mark as read').not.toContain('\\Seen');

	const rows = page.getByTestId('dms-row');
	await page.goto('/dms');
	await expect(rows).toHaveCount(2);
	await expect(rows.filter({ hasText: /Stromrechnung[- ]Dezember/ })).toHaveCount(1);
	await expect(page.getByText(/altbestand/i)).toHaveCount(0);

	// 4. the same mail moved into a second folder adds exactly one document: the mail as PDF
	await inServer('doveadm', 'move', '-u', 'intake', 'Büro', ...byId('INBOX', NEW));
	await page.goto('/dms/sources');
	await source.getByTestId('source-run').click();
	await stats('aufgenommen: 1', 'Duplikate: 1');
	await expect(source.getByTestId('source-log-entry').filter({ hasText: 'aus „Büro“' })).toContainText('Mail als PDF');
	await page.goto('/dms');
	await expect(rows).toHaveCount(3);

	// 5. another run finds nothing new; editing shows the stored settings
	await page.goto('/dms/sources');
	await source.getByTestId('source-run').click();
	await stats('Nachrichten: 0');
	await source.getByTestId('source-edit').click();
	await expect(page.getByTestId('folder-since')).toHaveValue('2026-06-01');
	await expect(page.getByTestId('source-password')).toHaveCount(0);

	// 6. the rawlog: no FETCH for the old mail, and nothing of it ever came to the hub
	const sent = (await inServer('sh', '-c', 'for f in /tmp/rawlog/*.in; do echo "== $f"; cat "$f"; done')).split(/^== .*$/m).flatMap(commands);
	const received = await inServer('sh', '-c', 'cat /tmp/rawlog/*.out');
	const inbox = sent.filter((c) => c.folder.toUpperCase() === 'INBOX');
	const excerpt = inbox.filter((c) => /\b(SELECT|EXAMINE|SEARCH|FETCH|STORE)\b/i.test(c.line)).map((c) => c.line);
	const dir = process.env.E2E_SCREENSHOT_DIR;
	if (dir) writeFileSync(join(dir, 'boundary-rawlog.txt'), [`INBOX commands of the hub. Old mail: UID ${oldUid}. New mail: UID ${newUid}.`, '', ...excerpt, ''].join('\n'));
	const fetched = inbox.flatMap((c) => /\bUID FETCH ([\d:,*]+)/i.exec(c.line)?.[1] ?? []);
	expect(fetched.some((set) => inSet(set, newUid)), 'the log does show what was fetched').toBe(true);
	expect(fetched.filter((set) => inSet(set, oldUid)), 'no FETCH for the old mail').toEqual([]);
	expect(sent.filter((c) => /^\S+ FETCH /i.test(c.line)), 'no FETCH by sequence number').toEqual([]);
	expect(received).toContain(NEW.subject);
	for (const secret of [OLD.subject, OLD.body, OLD.file]) expect(received).not.toContain(secret);
});
