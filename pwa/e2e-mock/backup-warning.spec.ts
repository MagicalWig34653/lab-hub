import { mkdirSync, writeFileSync } from 'node:fs';
import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 2EB68EE8: a failed or missing backup of the stack's backup service shows up in the app for the instance operator.
// Pictures (light/dark, 390/1280 px) with SCREENSHOT_DIR set.
const dir = process.env.SCREENSHOT_DIR;
const HOUR = 3_600_000;
const ago = (hours: number) => new Date(Date.now() - hours * HOUR).toISOString();
const failedVerify = { state: 'failed', failure: 'verify', interval_hours: 24, last_success_at: ago(30), last_failure_at: ago(1) };
const failedLocalFile = { state: 'failed', failure: 'upload', interval_hours: 24, last_success_at: ago(1), upload: { state: 'failed', failure: 'local_file', at: ago(1) } };

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

const setBackup = async (page: Page, status: object) => expect((await page.request.post('/api/__mock/backup', { data: status })).status()).toBe(204);

async function bootstrap(page: Page, context: BrowserContext) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
}

test('AK-BS-4 the operator is warned on every page about a failed test restore, a failed or a missing backup', async ({ page, context }) => {
	await bootstrap(page, context);
	const warning = page.getByTestId('backup-warning');
	await expect(warning).toHaveCount(0);

	await setBackup(page, failedVerify);
	await page.reload();
	await expect(warning).toContainText('Sicherung fehlgeschlagen');
	await expect(warning).toContainText('ließ sich nicht zurückspielen');
	await expect(warning).toContainText('Letzte gute Sicherung:');
	await expect(warning).toContainText('Protokollen des Servers');
	await expect(warning).not.toContainText('„backup“');
	await expectNoSeriousA11y(page);
	await page.goto('/settings/modules');
	await expect(warning).toBeVisible();
	await page.setViewportSize({ width: 390, height: 844 });
	await expect(warning).toBeVisible();
	expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);

	await setBackup(page, { ...failedVerify, failure: 'backup', last_success_at: null });
	await page.reload();
	await expect(warning).toContainText('nicht geschrieben werden');
	await expect(warning).toContainText('Es gibt noch keine gute Sicherung.');

	await setBackup(page, { state: 'overdue', interval_hours: 24, last_success_at: ago(80) });
	await page.reload();
	await expect(warning).toContainText('Keine aktuelle Sicherung');
	await expect(warning).toContainText('Die letzte gute Sicherung ist vom');
	await expect(warning).not.toContainText('„backup“');

	await setBackup(page, { state: 'overdue', interval_hours: 24 });
	await page.reload();
	await expect(warning).toContainText('Es wurde noch keine Sicherung geschrieben');

	// The next good backup removes the warning when the tab becomes visible again (no reload).
	await setBackup(page, { state: 'ok', interval_hours: 24, last_success_at: ago(0) });
	await page.evaluate(() => document.dispatchEvent(new Event('visibilitychange')));
	await expect(warning).toHaveCount(0);

	// English.
	await setBackup(page, failedVerify);
	await page.evaluate(() => localStorage.setItem('lh.locale', 'en'));
	await page.reload();
	await expect(warning).toContainText('Backup failed');
});

test('card 244456DD: a local file error names cause, next step and place on every page', async ({ page, context }) => {
	await bootstrap(page, context);
	const warning = page.getByTestId('backup-warning');
	await setBackup(page, failedLocalFile);
	await page.reload();
	await expect(warning).toContainText('Eine Datei auf deinem Server ließ sich nicht lesen oder schreiben');
	await expect(warning).toContainText('in den Protokollen des Servers nachsehen');
	await expect(warning).toContainText('Einstellungen → Sicherung');
	await expectNoSeriousA11y(page);
	await page.setViewportSize({ width: 390, height: 844 });
	expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);

	// The status card of the backup page names the cause right below the hint, so the hint does not repeat it.
	await page.goto('/settings/backup');
	await expect(warning).toContainText('Am Ziel und an der Anmeldung liegt es nicht');
	await expect(warning).not.toContainText('Einstellungen → Sicherung');

	await page.evaluate(() => localStorage.setItem('lh.locale', 'en'));
	await page.goto('/dashboard');
	await expect(warning).toContainText('A file on your server could not be read or written');
	await expect(warning).toContainText('in the server logs');
	await expect(warning).toContainText('Settings → Backup');
});

test('card 7DBE565C: too little space names free, needed and missing space, low space warns before', async ({ page, context }) => {
	const GB = 1024 ** 3;
	await bootstrap(page, context);
	const warning = page.getByTestId('backup-warning');
	const low = page.getByTestId('backup-space-low');
	const space = { state: 'short', place: 'shared', free_bytes: 3.2 * GB, needed_bytes: 9.7 * GB };
	await setBackup(page, { state: 'failed', failure: 'space', interval_hours: 24, last_success_at: ago(30), last_failure_at: ago(1), space });
	for (const path of ['/dashboard', '/settings/backup']) {
		await page.goto(path);
		await expect(warning).toContainText('Zu wenig Speicherplatz für die Sicherung');
		await expect(warning).toContainText('auf der Festplatte des Servers: 3,2 GB frei, 9,7 GB nötig, es fehlen 6,5 GB');
		await expect(warning).toContainText('Letzte gute Sicherung:');
		await expect(warning).toContainText('läuft die Sicherung von selbst weiter');
		await expect(low).toHaveCount(0);
	}
	await expect(page.getByTestId('backup-status')).not.toContainText('konnte nicht geschrieben werden');
	await expectNoSeriousA11y(page);

	await setBackup(page, { state: 'ok', interval_hours: 24, last_success_at: ago(1), space: { ...space, state: 'low', place: 'target', free_bytes: 12 * GB, needed_bytes: 15 * GB } });
	await page.goto('/dashboard');
	await expect(low).toContainText('Speicherplatz für Sicherungen wird knapp');
	await expect(low).toContainText('Noch 12 GB frei im Ordner der Sicherungen auf dem Server, empfohlen sind mindestens 15 GB');
	await expect(warning).toHaveCount(0);
	await expectNoSeriousA11y(page);
	await page.setViewportSize({ width: 390, height: 844 });
	expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
	await page.evaluate(() => localStorage.setItem('lh.locale', 'en'));
	await page.reload();
	await expect(low).toContainText('12 GB left in the backup folder on the server');
});

test('AK-BS-5 without operator rights, without a backup service and when the request fails there is no warning', async ({ page, context }) => {
	await bootstrap(page, context);
	const warning = page.getByTestId('backup-warning');
	for (const status of [{ state: 'off' }, { state: 'error' }]) {
		await setBackup(page, status);
		await page.reload();
		await expect(page.getByRole('main')).toBeVisible();
		await page.waitForLoadState('networkidle');
		await expect(warning).toHaveCount(0);
	}

	await setBackup(page, failedVerify);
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
	const asked: string[] = [];
	page.on('request', (r) => r.url().endsWith('/api/v1/system/backup') && asked.push(r.url()));
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.waitForLoadState('networkidle');
	await expect(warning).toHaveCount(0);
	expect(asked).toEqual([]);
	expect((await context.request.get('/api/v1/system/backup')).status()).toBe(403);
});

test('pictures of the backup warning (light/dark, phone/desktop)', async ({ page, context }) => {
	test.skip(!dir, 'SCREENSHOT_DIR not set');
	mkdirSync(dir!, { recursive: true });
	await bootstrap(page, context);
	const cases = [
		['1 Test-Restore fehlgeschlagen', failedVerify],
		['2 Keine aktuelle Sicherung', { state: 'overdue', interval_hours: 24, last_success_at: ago(80) }],
		['3 Alles gut: kein Hinweis', { state: 'ok', interval_hours: 24, last_success_at: ago(1) }]
	] as const;
	for (const [name, size] of [['390', { width: 390, height: 844 }], ['1280', { width: 1280, height: 640 }]] as const) {
		for (const scheme of ['light', 'dark'] as const) {
			const panels: string[] = [];
			for (const [label, status] of cases) {
				await page.emulateMedia({ colorScheme: scheme });
				await page.setViewportSize(size);
				await setBackup(page, status);
				await page.goto('/dashboard');
				await page.waitForLoadState('networkidle');
				const png = await page.screenshot({ animations: 'disabled' });
				panels.push(`<figure><figcaption>${label}</figcaption><img width="${name === '390' ? 390 : 900}" src="data:image/png;base64,${png.toString('base64')}"></figure>`);
			}
			const sheet = await context.newPage();
			await sheet.setViewportSize({ width: name === '390' ? 1260 : 940, height: 200 });
			await sheet.setContent(`<meta charset="utf-8"><style>body{margin:0;padding:16px;background:#e2e8f0;color:#0f172a;font:15px/1.4 -apple-system,sans-serif}
				main{display:flex;gap:14px;flex-wrap:wrap}figure{margin:0}figcaption{font-weight:600;margin-bottom:6px}img{border:1px solid #94a3b8}</style>
				<h2>Warnung bei fehlender Sicherung, ${name} px, ${scheme === 'light' ? 'hell' : 'dunkel'}</h2>
				<p>Hier prüfen: Bild 1 und 2 zeigen oben den roten Hinweis mit Grund und nächstem Schritt, Bild 3 keinen.</p><main>${panels.join('')}</main>`);
			writeFileSync(`${dir}/sicherung-warnung-${name}-${scheme}.png`, await sheet.screenshot({ fullPage: true }));
			await sheet.close();
		}
	}
});
