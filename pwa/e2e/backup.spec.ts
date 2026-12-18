import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { readFileSync, readdirSync } from 'node:fs';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 2EB68EE8 (review 18.12.): target, content and "back up now" in the PWA against the real backend, database, backup
// service, uploader, SFTP and S3 server. Run with scripts/e2e-backup.sh.
const setupToken = process.env.E2E_SETUP_TOKEN;
const backupDir = process.env.E2E_BACKUP_DIR;
const dbContainer = process.env.E2E_DB_CONTAINER;
const sftpContainer = process.env.E2E_SFTP_CONTAINER;
const shots = process.env.E2E_SHOTS;

test.skip(!setupToken || !backupDir || !dbContainer || !sftpContainer, 'use scripts/e2e-backup.sh');

/** Phone and desktop, light and dark, of the whole page. */
async function capture(page: Page, name: string) {
	if (!shots) return;
	for (const [device, width, height] of [['handy', 390, 844], ['rechner', 1280, 900]] as const) {
		for (const scheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: scheme });
			// As tall as the page, so the sticky sidebar and header sit where a reader expects them.
			await page.setViewportSize({ width, height: await page.evaluate((min) => Math.max(min, document.documentElement.scrollHeight), height) });
			await page.evaluate(() => window.scrollTo(0, 0));
			await page.screenshot({ path: `${shots}/${name}-${device}-${scheme}.png`, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

const complete = () => readdirSync(backupDir!).filter((n) => /^\d{4}-\d{2}-\d{2}_\d{6}$/.test(n)).sort();
const inSftp = (path: string) => execFileSync('docker', ['exec', sftpContainer!, 'ls', `/home/backup/upload/${path}`]).toString().split('\n').filter(Boolean);
const tableData = (name: string) =>
	execFileSync('docker', ['exec', '-i', dbContainer!, 'pg_restore', '--list'], { input: readFileSync(`${backupDir}/${name}/db.dump`), maxBuffer: 1 << 24 }).toString();

test('target and content set in the PWA, a backup started there arrives on SFTP and S3', async ({ browser }) => {
	test.setTimeout(300_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Erika Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);

	// The service writes its first backup by itself.
	await expect.poll(() => complete().length, { timeout: 90_000 }).toBeGreaterThan(0);
	await page.goto('/settings/backup');
	const status = page.getByTestId('backup-status');
	await expect(status).toContainText('Letzte geprüfte Sicherung');
	await expect(status).toContainText('Es wird nichts an ein anderes Ziel kopiert');
	await capture(page, '1-anfang');

	// Content without invoices, target SFTP, first with a wrong password: the failure is visible.
	await page.getByTestId('backup-part-invoice').uncheck();
	await page.getByTestId('backup-target').selectOption('sftp');
	await page.getByTestId('backup-sftp-host').fill('localhost');
	await page.getByTestId('backup-sftp-port').fill(process.env.LH_TEST_SFTP_PORT!);
	await page.getByTestId('backup-sftp-user').fill(process.env.LH_TEST_SFTP_USER!);
	await page.getByTestId('backup-sftp-path').fill(process.env.LH_TEST_SFTP_PATH!);
	await page.getByTestId('backup-secret').fill('falsches-passwort');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await expect(status).toContainText('Anmeldung abgelehnt', { timeout: 60_000 });
	// The hint on every page comes with the next page load.
	await page.reload();
	await expect(page.getByTestId('backup-warning')).toContainText('nicht zum Ziel kopiert');
	await expect(status).toContainText('Anmeldung abgelehnt');
	await capture(page, '2-fehler');

	await page.getByTestId('backup-secret').fill(process.env.LH_TEST_SFTP_PASSWORD!);
	await page.getByTestId('backup-save').click();
	await expect(status).toContainText('Kopie auf dem SFTP-Server angekommen', { timeout: 90_000 });

	const before = complete();
	await page.getByTestId('backup-run').click();
	await expect(status).toContainText(/Sicherung angefordert|Sicherung läuft/);
	await expect.poll(() => complete().length, { timeout: 90_000 }).toBe(before.length + 1);
	const name = complete().at(-1)!;
	await expect(status).toContainText('Ohne: Rechnungen', { timeout: 30_000 });
	await expect(status).toContainText('Kopie auf dem SFTP-Server angekommen', { timeout: 90_000 });
	await expect.poll(() => inSftp(name), { timeout: 60_000 }).toEqual(expect.arrayContaining(['db.dump', 'manifest.hash', 'manifest.sha256']));
	// The chosen content is what is in the backup: no invoice rows, documents and accounts still there.
	const list = tableData(name);
	expect(list).not.toMatch(/TABLE DATA public invoice_/);
	expect(list).toMatch(/TABLE DATA public dms_/);
	expect(list).toMatch(/TABLE DATA public users /);
	await page.reload();
	await expect(page.getByTestId('backup-warning')).toHaveCount(0);
	await expect(page.getByTestId('backup-secret-stored')).toBeVisible();
	await capture(page, '3-angekommen-sftp');

	await page.getByTestId('backup-target').selectOption('s3');
	await page.getByTestId('backup-s3-endpoint').fill(process.env.LH_TEST_S3_ENDPOINT!);
	await page.getByTestId('backup-s3-bucket').fill(process.env.LH_TEST_S3_BUCKET!);
	await page.getByTestId('backup-s3-prefix').fill('sicherungen');
	await page.getByTestId('backup-s3-region').fill(process.env.LH_TEST_S3_REGION!);
	await page.getByTestId('backup-s3-access_key').fill(process.env.LH_TEST_S3_ACCESS_KEY!);
	await page.getByTestId('backup-secret').fill(process.env.LH_TEST_S3_SECRET_KEY!);
	await page.getByTestId('backup-save').click();
	await expect(status).toContainText('Kopie auf dem S3-Speicher angekommen', { timeout: 90_000 });
	await capture(page, '4-angekommen-s3');
});
