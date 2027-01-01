import { expect, test } from './systemprotokolle';
import type { Page } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { chmodSync, openSync, readdirSync } from 'node:fs';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 2EB68EE8 (review 18.12.): target, content and "back up now" in the PWA against the real backend, database, backup
// service, uploader, SFTP and S3 server. Run with scripts/e2e-backup.sh.
const setupToken = process.env.E2E_SETUP_TOKEN;
const backupDir = process.env.E2E_BACKUP_DIR;
const dbContainer = process.env.E2E_DB_CONTAINER;
const sftpContainer = process.env.E2E_SFTP_CONTAINER;
const shots = process.env.E2E_SHOTS;

test.skip(!setupToken || !backupDir || !dbContainer || !sftpContainer, 'use scripts/e2e-backup.sh');

/** Phone, tablet and desktop, light and dark, of the whole page; `caption` says what to look at. */
async function capture(page: Page, name: string, caption = '') {
	if (!shots) return;
	const mark = () => page.evaluate((text) => {
		document.getElementById('shot-caption')?.remove();
		if (!text) return;
		const bar = document.createElement('div');
		bar.id = 'shot-caption';
		bar.textContent = `Hier prüfen: ${text}`;
		bar.style.cssText = `padding:8px 12px 8px ${window.innerWidth > 800 ? 268 : 12}px;background:#111;color:#fff;font:600 14px system-ui`;
		document.body.prepend(bar);
	}, caption);
	for (const [device, width, height] of [['handy', 390, 844], ['tablet', 820, 1180], ['rechner', 1280, 900]] as const) {
		for (const scheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: scheme });
			await mark();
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
	// The dump goes in as a file: pg_restore --list stops reading early, and writing it as `input` then fails with EPIPE.
	execFileSync('docker', ['exec', '-i', dbContainer!, 'pg_restore', '--list'], { stdio: [openSync(`${backupDir}/${name}/db.dump`, 'r'), 'pipe', 'pipe'], maxBuffer: 1 << 24 }).toString();

test('target and content set in the PWA, a backup started there arrives on SFTP and S3', async ({ browser }) => {
	test.setTimeout(420_000);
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

	// Card 7DBE565C: the disk of the database is nearly full. The backup is refused before it starts, the app says how much is
	// missing and still works; with space again the backup follows by itself.
	const inDb = (command: string) => execFileSync('docker', ['exec', dbContainer!, 'bash', '-c', command]).toString().trim();
	const data = '/var/lib/postgresql/data';
	inDb(`dd if=/dev/zero of=${data}/ballast bs=1M count=$(( $(df -Pm ${data} | awk 'NR == 2 { print $4 }') - 400 )) status=none`);
	const refusedAt = complete();
	await page.getByTestId('backup-run').click();
	const warning = page.getByTestId('backup-warning');
	await expect(warning).toContainText('Zu wenig Speicherplatz für die Sicherung', { timeout: 60_000 });
	await expect(warning).toContainText(/auf der Festplatte der Datenbank: \d+(,\d)? MB frei, \d(,\d)? GB nötig, es fehlen \d+(,\d)? [MG]B/);
	// Refused means refused: in the same answer nothing is shown as running.
	expect(await status.textContent()).not.toContain('Sicherung läuft');
	expect(complete()).toEqual(refusedAt);
	expect(readdirSync(backupDir!).filter((n) => /\.neu$|^\.work$/.test(n))).toEqual([]);
	expect(inDb(`psql -U labhub -d labhub -XAtc "select count(*) from pg_database where datname like '%_verify%'"`)).toBe('0');
	await capture(page, '7-zu-wenig-platz', 'Zu wenig Platz: Der Hinweis nennt freien, nötigen und fehlenden Platz, die Sicherung hat nicht begonnen');
	// The live database still takes writes.
	await page.getByTestId('backup-part-dms').uncheck();
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-saved')).toBeVisible();
	await page.getByTestId('backup-part-dms').check();
	await page.getByTestId('backup-save').click();
	await expect(page.getByTestId('backup-unsaved')).toHaveCount(0);
	await page.goto('/dashboard');
	await expect(warning).toContainText('läuft die Sicherung von selbst weiter');
	await page.waitForLoadState('networkidle');
	await capture(page, '7b-zu-wenig-platz-start', 'Derselbe Hinweis steht auf jeder Seite, hier auf der Startseite');
	inDb(`rm ${data}/ballast`);
	await expect.poll(() => complete().length, { timeout: 90_000 }).toBe(refusedAt.length + 1);
	await page.goto('/settings/backup');
	await expect(warning).toHaveCount(0);
	await expect(status).toContainText('Kopie auf dem SFTP-Server angekommen', { timeout: 90_000 });
	await capture(page, '7c-platz-wieder-da', 'Mit freiem Platz ist die Sicherung von selbst gelaufen, der Hinweis ist weg');

	// Card 244456DD: a file on the server that cannot be read is said in plain words, not as "unknown error".
	const newest = complete().at(-1)!;
	chmodSync(`${backupDir}/${newest}/db.dump`, 0o000);
	await page.getByTestId('backup-secret').fill(process.env.LH_TEST_SFTP_PASSWORD!);
	await page.getByTestId('backup-save').click();
	await expect(status).toContainText('ließ sich nicht lesen oder schreiben', { timeout: 90_000 });
	await page.reload();
	await expect(page.getByTestId('backup-warning')).toContainText('Am Ziel und an der Anmeldung liegt es nicht');
	await capture(page, '3b-datei-nicht-lesbar', 'Bei „Nicht zum SFTP-Server kopiert“ steht jetzt, dass eine Datei auf dem Server nicht lesbar war');
	// On every other page the hint itself names cause, next step and place.
	await page.goto('/dashboard');
	await page.waitForLoadState('networkidle');
	await expect(page.getByTestId('backup-warning')).toContainText('nicht lesen oder schreiben');
	await expect(page.getByTestId('backup-warning')).toContainText('Einstellungen → Sicherung');
	await capture(page, '3c-hinweis-start', 'Auf der Startseite nennt der Hinweis jetzt Ursache, nächsten Schritt und Ort');
	await page.goto('/settings/backup');
	chmodSync(`${backupDir}/${newest}/db.dump`, 0o644);
	await page.getByTestId('backup-secret').fill(process.env.LH_TEST_SFTP_PASSWORD!);
	await page.getByTestId('backup-save').click();
	await expect(status).toContainText('Kopie auf dem SFTP-Server angekommen', { timeout: 90_000 });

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

	// Card CFEFB4A7: the operator connects an AI client, which reads the state and starts a backup over MCP.
	const origin = new URL(page.url()).origin;
	const redirect = 'https://client.example.org/callback';
	await page.route('https://client.example.org/**', (route) => route.fulfill({ status: 200, contentType: 'text/html', body: '<p>client</p>' }));
	const api = context.request;
	const client = await (await api.post('/oauth/register', { data: { client_name: 'Mein KI-Client', redirect_uris: [redirect] } })).json();
	const verifier = randomBytes(32).toString('base64url');
	const query = new URLSearchParams({
		response_type: 'code', client_id: client.client_id, redirect_uri: redirect, state: 'st', resource: `${origin}/mcp`,
		code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256', scope: 'backup.read backup.run'
	});
	await page.goto(`/oauth/authorize?${query}`);
	for (const scope of ['backup.read', 'backup.run']) {
		await expect(page.getByTestId(`oauth-scope-${scope}`)).not.toBeChecked();
	}
	await expect(page.getByTestId('oauth-allow')).toBeDisabled();
	// Acceptance findings: plain words instead of system names, and one unambiguous reach (no tenant to pick).
	const consent = page.getByTestId('oauth-consent');
	await expect(consent).toContainText('Für den ganzen LAB hub');
	await expect(consent).toContainText('Stand der Sicherung ansehen');
	await expect(consent).toContainText('Sicherung starten');
	await expect(consent).not.toContainText(/backup\.|backup state|backup now|Mandanten oben/i);
	await expect(page.getByTestId('oauth-tenant')).toHaveCount(0);
	for (const scope of ['backup.read', 'backup.run']) await page.getByTestId(`oauth-scope-${scope}`).check();
	await capture(page, '5-einwilligung', 'Der KI-Client darf die Sicherung nur, wenn der Betreiber beide Haken selbst setzt');
	await page.getByTestId('oauth-allow').click();
	await expect(page).toHaveURL(/client\.example\.org\/callback\?code=/);
	const code = new URL(page.url()).searchParams.get('code')!;
	const token = await (await api.post('/oauth/token', {
		form: { grant_type: 'authorization_code', client_id: client.client_id, code, redirect_uri: redirect, code_verifier: verifier, resource: `${origin}/mcp` }
	})).json();
	const mcp = async (name: string) => {
		const answer = await api.post('/mcp', { headers: { authorization: `Bearer ${token.access_token}` }, data: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: {} } } });
		const result = (await answer.json()).result;
		expect(result.isError, JSON.stringify(result)).toBe(false);
		return result.structuredContent;
	};
	const state = await mcp('backup_status');
	expect(state.state).toBe('ok');
	expect(JSON.stringify(state)).not.toContain(process.env.LH_TEST_S3_BUCKET!);
	const known = complete().length;
	const lastBefore = state.last_success_at;
	expect((await mcp('backup_run')).interval_hours).toBe(24);
	await expect.poll(() => complete().length, { timeout: 90_000 }).toBe(known + 1);
	await expect.poll(async () => (await mcp('backup_status')).last_success_at, { timeout: 60_000 }).not.toBe(lastBefore);
	await expect.poll(async () => (await mcp('backup_status')).upload.state, { timeout: 90_000 }).toBe('done');
	await page.goto('/settings/backup');
	await expect(status).toContainText('Kopie auf dem S3-Speicher angekommen');
	await expect(page.getByTestId('backup-ai-hint')).toContainText('KI-Client');
	await expect(page.getByTestId('grants-mcp-url')).toHaveText(`${origin}/mcp`);
	// The document module is off in this run, so the connected clients are listed here and can be removed here.
	await expect(page.getByTestId('grant-row')).toContainText('Mein KI-Client');
	await expect(page.getByTestId('grant-row')).toContainText('Ganzer LAB hub: Stand der Sicherung ansehen, Sicherung starten');
	await expect(page.getByTestId('grant-row')).not.toContainText(/backup\.|Mandant/);
	await capture(page, '6-nach-ki-sicherung', 'Sicherung vom KI-Client angestoßen: neuer Zeitpunkt oben; darunter Hinweis und verbundene Clients');
});
