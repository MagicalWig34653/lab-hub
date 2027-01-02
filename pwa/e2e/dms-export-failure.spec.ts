import { expect, test } from './systemprotokolle';
import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { openSync } from 'node:fs';
import { promisify } from 'node:util';
import { addVirtualAuthenticator } from './virtual-authenticator';
import { textPdf } from './scan-pdf';

// Card 425B1632: a ZIP export or integrity run whose job failed for good must say so. Real backend, Postgres and worker, no mocks.
// A: the file storage of the worker is gone (S3 endpoint nobody listens on). B: the job crashed three times and the export hangs in "running".
// Run: E2E_SPEC=e2e/dms-export-failure.spec.ts scripts/e2e-dms-ocr-failure.sh. E2E_SCREENSHOT_DIR saves pictures.
const execFileAsync = promisify(execFile);
const setupToken = process.env.E2E_SETUP_TOKEN;
const appBin = process.env.E2E_APP_BIN;
const dbContainer = process.env.E2E_DB_CONTAINER;
const dbName = process.env.E2E_DB_NAME;
const shots = process.env.E2E_SCREENSHOT_DIR;

test.skip(
	!setupToken || !process.env.E2E_DMS_FAILURE || !appBin || !dbContainer || !dbName,
	'E2E_SETUP_TOKEN/E2E_DMS_FAILURE/E2E_APP_BIN/E2E_DB_CONTAINER/E2E_DB_NAME not set: use scripts/e2e-dms-ocr-failure.sh'
);

async function sql(statement: string): Promise<string> {
	const { stdout } = await execFileAsync('docker', ['exec', dbContainer!, 'psql', '-U', 'labhub', '-d', dbName!, '-At', '-c', statement]);
	return stdout.trim();
}

let worker: ChildProcess | undefined;
function startWorker() {
	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	const broken = {
		OBJECT_STORE: 's3',
		S3_ENDPOINT: 'http://127.0.0.1:1',
		S3_BUCKET: 'e2e-gone',
		S3_ACCESS_KEY: 'e2e',
		S3_SECRET_KEY: 'e2e-not-a-secret'
	};
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.export,dms.verify', '--poll-ms', '300'], { env: { ...process.env, ...broken }, stdio: ['ignore', log, log] });
}
test.afterAll(() => {
	worker?.kill('SIGTERM');
});

test('an export that fails for good says so, with the reason (storage gone, crash loop)', async ({ browser }) => {
	test.setTimeout(240_000);
	const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, locale: 'de-DE' });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Owner Test');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'wartungsvertrag.pdf', mimeType: 'application/pdf', buffer: textPdf(['Wartungsvertrag Aufzug 2027']) });
	await expect(page.getByTestId('dms-upload-item').first()).toHaveAttribute('data-state', /processing|done/, { timeout: 30_000 });

	// B first (no worker yet): three crashed attempts, the export row says "running" for ever.
	await page.getByTestId('dms-nav-integrity').click();
	await page.getByTestId('integrity-start').click();
	await expect(page.getByTestId('integrity-run')).toHaveAttribute('data-state', 'queued');
	await sql("UPDATE jobs SET state = 'running', attempts = 3, lease_owner = 'crashed', lease_until = now() - interval '1 second' WHERE kind = 'dms.verify'");
	await page.getByTestId('dms-nav-exports').click();
	await expect(page.getByTestId('exports-empty')).toBeVisible();
	if (shots) await page.screenshot({ path: `${shots}/exports-empty.png`, animations: 'disabled' });
	await page.getByTestId('export-start').click();
	await expect(page.getByTestId('export-row')).toHaveCount(1);
	await sql("UPDATE jobs SET state = 'running', attempts = 3, lease_owner = 'crashed', lease_until = now() - interval '1 second' WHERE kind = 'dms.export'");
	await sql("UPDATE dms_exports SET state = 'running'");
	await page.reload();
	await expect(page.getByTestId('export-row')).toHaveAttribute('data-state', 'running');
	if (shots) await page.screenshot({ path: `${shots}/exports-before.png`, animations: 'disabled' });

	// A: a real start, the worker cannot reach the file storage and gives up after three attempts. The page follows by itself.
	startWorker();
	await page.getByTestId('export-start').click();
	await expect(page.getByTestId('export-row')).toHaveCount(2);
	await expect(page.locator('[data-testid="export-row"][data-state="failed"]')).toHaveCount(2, { timeout: 120_000 });
	await expect(page.getByTestId('export-state')).toHaveText(['Fehlgeschlagen', 'Fehlgeschlagen']);
	await expect(page.getByTestId('export-error').first()).toContainText('Der Dateispeicher war nicht erreichbar oder voll.');
	await expect(page.getByTestId('export-error').last()).toContainText('Der Export wurde mehrfach abgebrochen.');
	expect(await sql("SELECT count(*) FROM jobs WHERE kind = 'dms.export' AND state = 'failed_permanent' AND attempts = 3")).toBe('2');

	const sizes = [[1280, 800, 'desktop'], [820, 1180, 'tablet'], [390, 844, 'phone']] as const;
	for (const [width, height, device] of shots ? sizes : []) {
		for (const scheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: scheme });
			await page.reload();
			await expect(page.getByTestId('export-error')).toHaveCount(2);
			await page.screenshot({ path: `${shots}/exports-failed-${device}-${scheme}.png`, fullPage: true, animations: 'disabled' });
		}
	}

	// The integrity run of the crash loop is closed too.
	await page.setViewportSize({ width: 1280, height: 800 });
	await page.emulateMedia({ colorScheme: 'light' });
	await page.getByTestId('dms-nav-integrity').click();
	await expect(page.getByTestId('integrity-run')).toHaveAttribute('data-state', 'error');
	await page.getByTestId('integrity-show').click();
	await expect(page.getByTestId('integrity-failed')).toContainText('konnte nicht abgeschlossen werden');
	await expect(page.getByTestId('integrity-failed')).not.toContainText('run_aborted');
	if (shots) await page.screenshot({ path: `${shots}/integrity-aborted-desktop-light.png`, fullPage: true, animations: 'disabled' });
});
