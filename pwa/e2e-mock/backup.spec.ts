import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';
import { formatDateTime } from '../src/lib/format';

// Card 2EB68EE8 (review 18.12.): the operator chooses content and target of the backup in the app and starts one.
// The real backend and services are covered by pwa/e2e/backup.spec.ts (scripts/e2e-backup.sh).
const ago = (hours: number) => new Date(Date.now() - hours * 3_600_000).toISOString();
const ok = { state: 'ok', interval_hours: 24, last_success_at: ago(2) };

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

const setBackup = async (page: Page, status: object) => expect((await page.request.post('/api/__mock/backup', { data: status })).status()).toBe(204);
const refresh = (page: Page) => page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

async function expectFitsAndAccessible(page: Page) {
	// Buttons fade between variants; measure the colours they end in.
	await expect.poll(() => page.evaluate(() => document.getAnimations().filter((a) => a instanceof CSSTransition).length)).toBe(0);
	expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
}

test('AK-BK-20 the operator sets target and content; the secret is write-only', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, ok);
	await page.goto('/settings/backup');
	await expect(page.getByTestId('backup-part-base')).toBeChecked();
	await expect(page.getByTestId('backup-part-base')).toBeDisabled();
	for (const part of ['invoice', 'dms', 'files']) await expect(page.getByTestId(`backup-part-${part}`)).toBeChecked();
	await expect(page.getByTestId('backup-secret')).toHaveCount(0);

	await page.getByTestId('backup-part-files').uncheck();
	await page.getByTestId('backup-target').selectOption('sftp');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-error-sftp.host')).toContainText('Bitte ausfüllen');
	await page.getByTestId('backup-sftp-host').fill('nas.example.org');
	await page.getByTestId('backup-sftp-user').fill('sicherung');
	await page.getByTestId('backup-sftp-path').fill('lab-hub');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-error-secret')).toContainText('Bitte ausfüllen');
	await page.getByTestId('backup-secret').fill('erfundenes-passwort');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await expect(page.getByTestId('backup-secret')).toHaveValue('');

	await page.reload();
	await expect(page.getByTestId('backup-target')).toHaveValue('sftp');
	await expect(page.getByTestId('backup-sftp-host')).toHaveValue('nas.example.org');
	await expect(page.getByTestId('backup-part-files')).not.toBeChecked();
	await expect(page.getByTestId('backup-secret')).toHaveValue('');
	await expect(page.getByTestId('backup-secret-stored')).toBeVisible();
	// Saving again without retyping keeps the password; another server needs it again.
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await page.getByTestId('backup-sftp-host').fill('other.example.org');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-error-secret')).toBeVisible();

	await page.getByTestId('backup-target').selectOption('s3');
	await page.getByTestId('backup-s3-endpoint').fill('https://s3.example.org');
	await page.getByTestId('backup-s3-bucket').fill('labhub');
	await page.getByTestId('backup-s3-access_key').fill('AKBEISPIEL');
	await page.getByTestId('backup-secret').fill('erfundener-schluessel');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await page.setViewportSize({ width: 390, height: 844 });
	await expectFitsAndAccessible(page);
});

test('AK-BK-21 start a backup and follow it to the target', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, { state: 'ok', interval_hours: 24 });
	await page.goto('/settings/backup');
	const status = page.getByTestId('backup-status');
	await expect(status).toContainText('Noch keine geprüfte Sicherung');
	await page.getByTestId('backup-run').click();
	await expect(status).toContainText('Sicherung angefordert');
	await expect(page.getByTestId('backup-run')).toBeDisabled();

	await setBackup(page, { ...ok, running: true, target: 'sftp' });
	await refresh(page);
	await expect(status).toContainText('Sicherung läuft');

	await setBackup(page, { ...ok, last_excluded: ['dms', 'files'], target: 'sftp', upload: { state: 'done', at: ago(0) } });
	await refresh(page);
	await expect(status).toContainText('Letzte geprüfte Sicherung');
	await expect(status).toContainText('Ohne: Dokumente, Dateien');
	await expect(status).toContainText('Kopie auf dem SFTP-Server');
	await expect(page.getByTestId('backup-run')).toBeEnabled();

	await setBackup(page, { ...ok, state: 'failed', failure: 'upload', target: 's3', upload: { state: 'failed', failure: 'auth', at: ago(0) } });
	await refresh(page);
	await expect(status).toContainText('Anmeldung abgelehnt');
	await expect(page.getByTestId('backup-warning')).toContainText('nicht zum Ziel kopiert');
	await expectFitsAndAccessible(page);

	await setBackup(page, { state: 'off' });
	await page.reload();
	await expect(page.getByTestId('backup-off')).toBeVisible();
	await expect(page.getByTestId('backup-run')).toHaveCount(0);
});

test('AK-BK-22 without operator rights there is no entry and no page', async ({ page, context }) => {
	await bootstrap(page, context);
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const invite = await context.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role: 'owner' }
	});
	const { token } = (await invite.json()) as { token: string };
	await page.getByTestId('logout').click();
	await page.goto(`/invite/${token}`);
	await page.getByLabel('Kennung').fill('guest');
	await page.getByLabel('Anzeigename').fill('Guest');
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/backup');
	await expect(page.getByTestId('backup-forbidden')).toBeVisible();
	await expect(page.getByTestId('settings-tab-backup')).toHaveCount(0);
	expect((await context.request.get('/api/v1/system/backup/settings')).status()).toBe(403);
});

test('AK-BK-23 unsaved changes are named, a failed save says so next to the button', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, ok);
	await page.goto('/settings/backup');
	await expect(page.getByTestId('backup-unsaved')).toHaveCount(0);
	await page.getByTestId('backup-part-files').uncheck();
	await expect(page.getByTestId('backup-unsaved')).toContainText('noch nicht gespeichert');
	await page.getByTestId('backup-part-files').check();
	await expect(page.getByTestId('backup-unsaved')).toHaveCount(0);

	await page.getByTestId('backup-part-files').uncheck();
	await page.route('**/api/v1/system/backup/settings', (route) =>
		route.request().method() === 'PUT'
			? route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ status: 500, code: 'internal_error', title: 'x' }) })
			: route.fallback()
	);
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-save-error')).toBeVisible();
	await expect(page.getByTestId('backup-save-error')).toBeInViewport();
	await page.unroute('**/api/v1/system/backup/settings');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await expect(page.getByTestId('backup-save-error')).toHaveCount(0);
	await expect(page.getByTestId('backup-unsaved')).toHaveCount(0);
});

const sftpSaved = async (page: Page) => {
	await page.goto('/settings/backup');
	await page.getByTestId('backup-target').selectOption('sftp');
	await page.getByTestId('backup-sftp-host').fill('nas.example.org');
	await page.getByTestId('backup-sftp-user').fill('sicherung');
	await page.getByTestId('backup-secret').fill('erfundenes-passwort');
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
};

test('AK-BK-24 the stored secret is offered for the same server only, otherwise it is asked for again', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, ok);
	await sftpSaved(page);
	const stored = page.getByTestId('backup-secret-stored');
	const again = page.getByTestId('backup-secret-again');
	await expect(stored).toBeVisible();
	await expect(again).toHaveCount(0);
	for (const [change, undo] of [
		[() => page.getByTestId('backup-sftp-host').fill('other.example.org'), () => page.getByTestId('backup-sftp-host').fill('nas.example.org')],
		[() => page.getByTestId('backup-sftp-port').fill('2222'), () => page.getByTestId('backup-sftp-port').fill('22')],
		[() => page.getByTestId('backup-sftp-user').fill('admin'), () => page.getByTestId('backup-sftp-user').fill('sicherung')],
		[() => page.getByTestId('backup-sftp-auth').selectOption('key'), () => page.getByTestId('backup-sftp-auth').selectOption('password')]
	]) {
		await change();
		await expect(again).toContainText('neu eingeben');
		await expect(stored).toHaveCount(0);
		await undo();
		await expect(stored).toBeVisible();
		await expect(again).toHaveCount(0);
	}
	// The folder is not part of the login.
	await page.getByTestId('backup-sftp-path').fill('woanders');
	await expect(stored).toBeVisible();
});

test('AK-BK-25 unsaved changes block "back up now" and the reason stands at the button', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, ok);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/settings/backup');
	const run = page.getByTestId('backup-run');
	const reason = page.getByTestId('backup-run-blocked');
	await expect(run).toBeEnabled();
	await expect(reason).toHaveCount(0);
	await page.getByTestId('backup-part-files').uncheck();
	await expect(run).toBeDisabled();
	await expect(reason).toContainText('speichern');
	await expect(run).toHaveAttribute('aria-describedby', 'backup-run-blocked');
	await page.getByTestId('backup-part-files').check();
	await expect(run).toBeEnabled();
	await expect(reason).toHaveCount(0);
});

test('AK-BK-26 settings that cannot be loaded offer to try again', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, ok);
	await page.route('**/api/v1/system/backup/settings', (route) => route.abort());
	await page.goto('/settings/backup');
	const retry = page.getByTestId('backup-load-retry');
	await expect(retry).toBeVisible();
	await expect(page.getByTestId('backup-load-failed')).toContainText('nicht geladen');
	await page.unroute('**/api/v1/system/backup/settings');
	await retry.click();
	await expect(page.getByTestId('backup-target')).toBeVisible();
	await expect(retry).toHaveCount(0);
});

test('AK-BK-27 the warning follows the page without a reload and uses the same words', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, { ...ok, target: 'sftp', upload: { state: 'pending' } });
	await page.goto('/settings/backup');
	const warning = page.getByTestId('backup-warning');
	await expect(page.getByTestId('backup-status')).toContainText('steht noch aus');
	await expect(warning).toHaveCount(0);
	await setBackup(page, { ...ok, state: 'failed', failure: 'upload', target: 'sftp', upload: { state: 'failed', failure: 'host_key', at: ago(0) } });
	await expect(warning).toContainText('nicht zum Ziel kopiert');
	await expect(warning).toContainText('Sicherung nicht kopiert');
	await expect(warning).toContainText('Ziel und Anmeldung unten prüfen');
	await expect(page.getByTestId('backup-status')).toContainText('Nicht zum SFTP-Server kopiert');
	await expect(page.getByTestId('backup-status')).toContainText('Der Server meldet sich');
});

test('AK-BK-28 all missing fields are named at once; without a backup service the form says it has no effect yet', async ({ page, context }) => {
	await bootstrap(page, context);
	await setBackup(page, { state: 'off' });
	await page.goto('/settings/backup');
	await expect(page.getByTestId('backup-no-effect')).toBeVisible();
	await page.getByTestId('backup-target').selectOption('s3');
	await page.getByTestId('backup-save').click();
	for (const field of ['s3.endpoint', 's3.bucket', 's3.access_key', 'secret']) {
		await expect(page.getByTestId(`backup-error-${field}`)).toContainText('Bitte ausfüllen');
	}
	await page.setViewportSize({ width: 320, height: 640 });
	await expectFitsAndAccessible(page);
});

test('AK-BK-26 backup times are formatted like everywhere else; coming back to the tab asks once', async ({ page, context }) => {
	await bootstrap(page, context);
	const at = ago(30);
	await setBackup(page, { state: 'failed', failure: 'verify', interval_hours: 24, last_success_at: at, last_failure_at: ago(1) });
	await page.evaluate(() => localStorage.setItem('lh.locale', 'en'));
	await page.goto('/settings/backup');
	// The browser's own zone and ICU: format in the page, not in the test process.
	const expected = await page.evaluate(`(${formatDateTime.toString()})(${JSON.stringify(at)}, 'en')`);
	await expect(page.getByTestId('backup-status')).toContainText(expected as string);
	await expect(page.getByTestId('backup-warning')).toContainText(expected as string);

	await page.waitForLoadState('networkidle');
	const asked: string[] = [];
	page.on('request', (r) => r.url().endsWith('/api/v1/system/backup') && asked.push(r.url()));
	await refresh(page);
	await page.waitForLoadState('networkidle');
	await page.waitForTimeout(500);
	expect(asked).toHaveLength(1);
});
