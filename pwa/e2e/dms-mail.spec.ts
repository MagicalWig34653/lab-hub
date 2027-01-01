import AxeBuilder from '@axe-core/playwright';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { mkdtempSync, openSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import type { Locator, Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 8346CF56 against the REAL backend, worker and an IMAP server (scripts/e2e-dms-mail.sh, GreenMail): the owner sees what the mail
// intake stores, takes in two synthetic mails and deletes one of them together with its attachment for good. The other mail keeps its
// running retention period and stays. Pictures (light/dark, 1280 and 390 px) go to E2E_SCREENSHOT_DIR when set.
const run = promisify(execFile);
const { E2E_SETUP_TOKEN: setupToken, E2E_APP_BIN: appBin, E2E_IMAP_PORT: imapPort, E2E_SMTP_PORT: smtpPort, E2E_MAIL_PASSWORD: mailPassword } = process.env;
test.skip(!setupToken || !appBin || !imapPort || !smtpPort || !mailPassword, 'needs a mail server, use scripts/e2e-dms-mail.sh');

const PRIVATE_MAIL = 'Einladung zum Sommerfest';
const PRIVATE_FILE = 'Anfahrt Sommerfest';
const INVOICE_MAIL = 'Rechnung 2026-17';
const INVOICE_FILE = 'Rechnung-2026-17';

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

async function sendMail(from: string, subject: string, text: string, filename: string) {
	const pdf = Buffer.from(`%PDF-1.4\n% synthetic ${subject}\n%%EOF\n`).toString('base64');
	const mail = [
		`From: ${from}`, 'To: intake@example.org', `Subject: ${subject}`, `Message-ID: <${filename.replaceAll(' ', '-')}@example.org>`, 'Date: Thu, 10 Dec 2026 10:00:00 +0100', 'MIME-Version: 1.0',
		'Content-Type: multipart/mixed; boundary="part"', '', '--part', 'Content-Type: text/plain; charset=utf-8', '', text, '',
		'--part', `Content-Type: application/pdf; name="${filename}"`, `Content-Disposition: attachment; filename="${filename}"`, 'Content-Transfer-Encoding: base64', '', pdf, '--part--', ''
	].join('\r\n');
	const dir = mkdtempSync(join(tmpdir(), 'labhub-mail-'));
	try {
		writeFileSync(join(dir, 'mail.eml'), mail);
		await run('curl', ['-fsS', '--max-time', '20', '--mail-from', 'sender@example.org', '--mail-rcpt', 'intake@example.org', '--upload-file', join(dir, 'mail.eml'), `smtp://127.0.0.1:${smtpPort}`]);
	} finally {
		rmSync(dir, { recursive: true });
	}
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string, focus?: Locator) {
	const dir = process.env.E2E_SCREENSHOT_DIR;
	for (const [width, height] of [[1280, 860], [390, 844]] as const) {
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.waitForTimeout(600); // colours fade
			if (focus) await focus.evaluate((el) => el.scrollIntoView({ block: 'center' }));
			else await page.evaluate(() => window.scrollTo(0, 0));
			if (dir) await page.screenshot({ path: `${dir}/mail-${name}-${scheme}-${width}.png` });
			await expectNoSeriousA11y(page);
		}
		expect(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), `${name}: no sideways scrolling at ${width} px`).toBe(true);
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('card 8346CF56: see what the mail intake stores, then delete a mail with its attachment for good', async ({ page, context }) => {
	test.setTimeout(420_000);
	await sendMail('Paula Privat <paula@example.org>', PRIVATE_MAIL, 'Hallo, wir feiern am Samstag im Garten. Die Anfahrt liegt bei.', `${PRIVATE_FILE}.pdf`);
	await sendMail('Muster Handel <billing@example.org>', INVOICE_MAIL, 'Rechnung Nr. 2026-17, Rechnungsbetrag 119,00 EUR, zahlbar bis 24.12.2026.', `${INVOICE_FILE}.pdf`);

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

	// 1. the folder settings say what is stored, and the choice changes the sentence
	await page.goto('/dms/sources');
	await page.getByTestId('source-new-mail').click();
	await page.getByTestId('source-name').fill('Posteingang');
	await page.getByTestId('source-host').fill('localhost');
	await page.getByTestId('source-port').fill(imapPort!);
	await page.getByTestId('source-username').fill('intake');
	await page.getByTestId('source-password').fill(mailPassword!);
	await page.getByTestId('source-connect').click();
	const mailPdf = page.getByTestId('folder-mail-pdf');
	const sentence = page.getByTestId('folder-sentence');
	await expect(mailPdf).toHaveValue('never');
	await expect(sentence).not.toContainText('Die Mail selbst');
	await shots(page, 'form-never', sentence);
	await mailPdf.selectOption('rule');
	await page.getByTestId('folder-rule-type').selectOption('business');
	await expect(sentence).toContainText('Die Mail selbst wird ein PDF, wenn eine Bedingung zutrifft.');
	await shots(page, 'form-relevant', sentence);
	await page.getByTestId('language-switch').selectOption('en');
	await expect(sentence).toContainText('The mail itself becomes a PDF when one condition applies.');
	await shots(page, 'form-relevant-en', sentence);
	await page.getByTestId('language-switch').selectOption('de');
	await mailPdf.selectOption('always');
	await expect(sentence).toContainText('Die Mail selbst wird immer zusätzlich ein PDF.');
	// both mails are dated before today, so older ones have to be imported
	await page.getByTestId('folder-older').click();
	await expect(page.getByTestId('folder-preview')).toContainText(INVOICE_MAIL);
	await shots(page, 'form-always', sentence);
	await page.getByTestId('source-save').click();
	const source = page.getByTestId('source-row');
	await expect(source.getByTestId('source-folders')).toContainText('Mail als PDF, PDF-Anhänge');

	// 2. the real worker fetches both mails: two mails and two attachments
	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.mail.poll', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });
	await expect(async () => {
		await page.getByTestId('source-refresh').click();
		await expect(source.getByTestId('source-stats')).toContainText('aufgenommen: 4', { timeout: 1000 });
	}).toPass({ timeout: 60_000 });
	await shots(page, 'source-list');

	// 3. the stored mail and its attachment refer to each other
	const row = (title: string) => page.getByTestId('dms-row').filter({ hasText: title });
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(4);
	await shots(page, 'documents');
	await row(PRIVATE_MAIL).getByRole('link').first().click();
	await expect(page.getByTestId('dms-link')).toContainText(PRIVATE_FILE);
	const mailUrl = page.url();
	await shots(page, 'stored-mail', page.getByTestId('dms-links'));

	const trash = async (...titles: string[]) => {
		await page.goto('/dms');
		for (const title of titles) await row(title).getByTestId('dms-row-select').check();
		await page.getByTestId('dms-bulk-trash').click();
		await page.getByTestId('dms-bulk-trash-reason').fill('Nicht mehr nötig');
		await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
		await expect(page.getByTestId('dms-bulk-notice')).toContainText('im Papierkorb', { timeout: 20_000 });
		await page.goto('/dms/trash');
	};
	const trashed = (title: string) => page.getByTestId('trash-row').filter({ hasText: title });

	// 4. without a document type the default period runs: the trash says what it depends on, and the way out works in the pages alone
	await trash(PRIVATE_MAIL, PRIVATE_FILE);
	for (const title of [PRIVATE_MAIL, PRIVATE_FILE]) {
		await expect(trashed(title).getByTestId('trash-purge-state')).toContainText('noch nicht abgelaufen. Sie richtet sich nach dem Dokumenttyp.');
		await expect(trashed(title).getByTestId('trash-purge')).toBeDisabled();
	}
	const typeHint = page.getByTestId('trash-type-hint');
	await expect(typeHint).toContainText('Stelle das Dokument wieder her, wähle den passenden Dokumenttyp');
	await shots(page, 'trash-period', typeHint);
	await page.getByTestId('language-switch').selectOption('en');
	await expect(typeHint).toContainText('Restore the document, choose the right document type');
	await shots(page, 'trash-period-en', typeHint);
	await page.getByTestId('language-switch').selectOption('de');
	for (const title of [PRIVATE_MAIL, PRIVATE_FILE]) {
		await trashed(title).getByTestId('trash-restore').click();
		await expect(page.getByTestId('trash-notice')).toHaveText(`„${title}“ wurde wiederhergestellt.`);
	}
	await page.goto('/dms/masters');
	await page.getByTestId('masters-new').click();
	await page.getByTestId('masters-f-name').fill('Privat');
	await page.getByTestId('masters-f-default_retention_years').fill('0');
	await shots(page, 'type-form', page.getByTestId('masters-f-default_retention_years'));
	await page.getByTestId('masters-save').click();
	await expect(page.getByTestId('masters-row').filter({ hasText: 'Privat' })).toBeVisible();
	await page.goto('/dms');
	for (const title of [PRIVATE_MAIL, PRIVATE_FILE]) await row(title).getByTestId('dms-row-select').check();
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Privat' });
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente geändert.', { timeout: 20_000 });

	// 5. only the mail is in the trash: still blocked, and the text says what to do
	await trash(PRIVATE_MAIL);
	await expect(trashed(PRIVATE_MAIL).getByTestId('trash-purge-state')).toContainText('wenn alle im Papierkorb liegen');
	await expect(trashed(PRIVATE_MAIL).getByTestId('trash-purge')).toBeDisabled();
	await shots(page, 'trash-mail-only', trashed(PRIVATE_MAIL));

	// 6. everything is in the trash: the private mail can go, the invoice mail stays because its period is running
	await trash(PRIVATE_FILE, INVOICE_MAIL, INVOICE_FILE);
	await expect(page.getByTestId('trash-row')).toHaveCount(4);
	for (const title of [PRIVATE_MAIL, PRIVATE_FILE]) await expect(trashed(title).getByTestId('trash-purge-state')).toHaveText('Möglich.');
	for (const title of [INVOICE_MAIL, INVOICE_FILE]) {
		await expect(trashed(title).getByTestId('trash-purge-state')).toContainText('Aufbewahrungsfrist ist noch nicht abgelaufen');
		await expect(trashed(title).getByTestId('trash-purge')).toBeDisabled();
	}
	await shots(page, 'trash-ready', trashed(PRIVATE_MAIL));

	// 7. purge the mail, then its attachment
	for (const title of [PRIVATE_MAIL, PRIVATE_FILE]) {
		await trashed(title).getByTestId('trash-purge').click();
		await page.getByTestId('purge-ack').check();
		if (title === PRIVATE_MAIL) await shots(page, 'purge-dialog', page.getByTestId('purge-dialog-text'));
		await page.getByTestId('purge-dialog-confirm').click();
		await expect(page.getByTestId('trash-notice')).toHaveText(`„${title}“ wurde endgültig gelöscht.`);
	}
	await expect(page.getByTestId('trash-row')).toHaveCount(2);
	await expect(page.getByTestId('deletion-log-row')).toHaveCount(2);
	await shots(page, 'purged');

	// gone for good: the server no longer knows the mail, and a reload shows the same
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { memberships: { tenant_id: string }[] };
	const base = `/api/v1/tenants/${session.memberships[0].tenant_id}/dms`;
	expect((await context.request.get(`${base}/documents/${mailUrl.split('/').pop()}`)).status()).toBe(404);
	await page.reload();
	await expect(page.getByTestId('trash-row')).toHaveCount(2);
	await expect(page.getByTestId('trash-list')).not.toContainText('Sommerfest');
});
