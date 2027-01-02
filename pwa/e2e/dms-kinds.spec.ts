// Card C7552498 against the REAL backend with invented data: documents are recognised by the worker, the update runs the
// real migration on an existing stock with a contradiction, and one field "Art" is used afterwards (scripts/e2e-dms-kinds.sh).
import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, openSync, readFileSync } from 'node:fs';
import { expect, test, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

const token = process.env.E2E_SETUP_TOKEN;
const out = process.env.E2E_SCREENSHOT_DIR;
test.use({ locale: 'de-DE', launchOptions: { args: ['--lang=de-DE'] } });
test.skip(!token || !process.env.E2E_KINDS || !process.env.E2E_APP_BIN, 'use scripts/e2e-dms-kinds.sh');

let worker: ChildProcess | undefined;
test.afterAll(() => {
	worker?.kill('SIGTERM');
});

const sql = (statement: string) =>
	execFileSync('docker', ['exec', process.env.E2E_DB_CONTAINER!, 'psql', '-U', 'labhub', '-d', process.env.E2E_DB_NAME!, '-XAtq', '-v', 'ON_ERROR_STOP=1', '-c', statement]).toString().trim();

const documents = [
	{ file: 'Rechnung Buerobedarf.pdf', type: 'Rechnungen', lines: ['Muster Bürobedarf GmbH', 'Rechnung', 'Rechnungsnummer 2026-0815', 'Rechnungsdatum 02.12.2026', 'Nettobetrag 100,00 EUR', 'MwSt 19 % 19,00 EUR', 'Rechnungsbetrag 119,00 EUR', 'Zahlbar bis 16.12.2026', 'IBAN DE89 3704 0044 0532 0130 00'] },
	{ file: 'Mietvertrag Garage.pdf', type: 'Mietvertrag Garage', lines: ['Mietvertrag', 'Vertragsnummer MV-2026-3', 'zwischen Vermieter Beispiel und Mieter Muster', 'Mietbeginn 01.01.2026, Vertragslaufzeit unbefristet', 'Kündigungsfrist 3 Monate', 'monatliche Miete 60,00 EUR', 'Unterschrift Vermieter, Unterschrift Mieter'] },
	{ file: 'Mietvertrag Stellplatz.pdf', type: 'Mietvertrag Garage', lines: ['Mietvertrag', 'Vertragsnummer MV-2026-4', 'zwischen Vermieter Muster und Mieter Beispiel', 'Mietbeginn 01.03.2026, Vertragslaufzeit 24 Monate', 'Kündigungsfrist 3 Monate', 'monatliche Miete 35,00 EUR', 'Unterschrift Vermieter, Unterschrift Mieter'] },
	{ file: 'Rechnung Garagentor.pdf', type: 'Mietvertrag Garage', lines: ['Torbau Beispiel KG', 'Rechnung', 'Rechnungsnummer TB-2026-77', 'Rechnungsdatum 05.12.2026', 'Nettobetrag 200,00 EUR', 'MwSt 19 % 38,00 EUR', 'Rechnungsbetrag 238,00 EUR', 'Zahlbar bis 19.12.2026'] },
	{ file: 'Mahnung Zeitschrift.pdf', type: '', lines: ['Beispiel Verlag', 'Mahnung', '2. Mahnung', 'Trotz unserer Zahlungserinnerung ist der Betrag offen.', 'Bitte überweisen Sie 24,90 EUR bis 10.01.2027.', 'Mahngebühr 2,50 EUR'] },
	{ file: 'Nebenkosten 2025.pdf', type: 'Nebenkosten', lines: ['Hausverwaltung Muster', 'Sehr geehrte Damen und Herren,', 'anbei erhalten Sie die Abrechnung 2025.', 'Mit freundlichen Grüßen'] }
];

async function pdf(page: Page, lines: string[]): Promise<Buffer> {
	const sheet = await page.context().newPage();
	await sheet.setContent(`<body style="font:18px Helvetica;padding:48px">${lines.map((l) => `<p>${l}</p>`).join('')}</body>`);
	const bytes = await sheet.pdf({ format: 'A4' });
	await sheet.close();
	return bytes;
}

/** `focus` is brought into view at every size before the picture is taken. */
async function shot(page: Page, name: string, focus?: string) {
	if (!out) return;
	mkdirSync(out, { recursive: true });
	for (const scheme of ['light', 'dark'] as const) {
		for (const [size, viewport] of [['desktop', { width: 1280, height: 860 }], ['phone', { width: 390, height: 844 }]] as const) {
			await page.setViewportSize(viewport);
			await page.emulateMedia({ colorScheme: scheme });
			await page.evaluate(() => document.fonts.ready);
			if (focus) await page.getByTestId(focus).first().evaluate((el) => el.scrollIntoView({ block: 'center' }));
			await page.waitForTimeout(700);
			await page.screenshot({ path: `${out}/${name}-${size}-${scheme}.png` });
		}
	}
	await page.setViewportSize({ width: 1280, height: 860 });
	await page.emulateMedia({ colorScheme: 'light' });
}

test('one field "Art": an existing stock is updated, own kinds stay, contradictions are shown', async ({ page, context }) => {
	test.setTimeout(420_000);
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(token!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Erika Muster');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();

	const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
	worker = spawn(process.env.E2E_APP_BIN!, ['worker', '--kinds', 'dms.ocr', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });

	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles(
		await Promise.all(documents.map(async (d) => ({ name: d.file, mimeType: 'application/pdf', buffer: await pdf(page, d.lines) })))
	);
	try {
		await expect.poll(() => sql("SELECT (SELECT count(*) FROM dms_documents) || '/' || (SELECT count(*) FROM jobs WHERE kind = 'dms.ocr' AND finished_at IS NULL)"), { timeout: 120_000 }).toBe(`${documents.length}/0`);
	} catch (e) {
		// invented data only: say which document hangs and why
		console.log('documents', sql('SELECT json_agg(json_build_object($$title$$, title, $$status$$, status)) FROM dms_documents'));
		console.log('jobs', sql('SELECT json_agg(j) FROM jobs j'));
		if (process.env.E2E_WORKER_LOG) console.log('worker', readFileSync(process.env.E2E_WORKER_LOG, 'utf8').slice(-6000));
		throw e;
	}
	await page.waitForTimeout(4000);

	// The stock of a company before the update: its own document types and assignments.
	sql(`INSERT INTO dms_document_types (tenant_id, name) SELECT id, n FROM tenants, unnest(ARRAY['Rechnungen', 'Mietvertrag Garage', 'Nebenkosten']) n ON CONFLICT DO NOTHING`);
	for (const d of documents.filter((x) => x.type))
		sql(`UPDATE dms_documents d SET document_type_id = t.id FROM dms_document_types t WHERE t.tenant_id = d.tenant_id AND t.name = '${d.type}' AND d.title = '${d.file.replace('.pdf', '')}'`);
	await expect.poll(() => sql("SELECT kind FROM dms_extractions x JOIN dms_documents d ON d.id = x.document_id WHERE d.title = 'Rechnung Garagentor'"), { timeout: 60_000 }).toBe('invoice');
	console.log('detected', sql("SELECT string_agg(d.title || '=' || x.kind || ':' || x.kind_certain, ', ') FROM dms_documents d JOIN dms_extractions x ON x.document_id = d.id"));

	// Run the update for real: take the new columns away again and let the migration run on this stock.
	sql(`DROP TRIGGER dms_documents_kind_conflict ON dms_documents; DROP TRIGGER dms_document_types_counts_as ON dms_document_types;
		DROP TRIGGER dms_document_types_kind_conflicts ON dms_document_types; DROP FUNCTION dms_resolve_kind_conflicts(), dms_clear_kind_conflict(), dms_default_counts_as(), dms_kind_of_name(text);
		ALTER TABLE dms_documents DROP COLUMN kind_conflict; ALTER TABLE dms_document_types DROP COLUMN counts_as;
		DELETE FROM _fluent_migrations WHERE name = 'dms_059_kinds'`);
	execFileSync(process.env.E2E_APP_BIN!, ['migrate', '--yes'], { env: { ...process.env, DB_NAME: process.env.E2E_DB_NAME! }, stdio: 'inherit' });
	expect(sql("SELECT string_agg(name || ':' || counts_as, ',' ORDER BY name) FROM dms_document_types")).toBe('Mietvertrag Garage:contract,Nebenkosten:other,Rechnungen:invoice');
	expect(sql("SELECT string_agg(title, ',' ORDER BY title) FROM dms_documents WHERE kind_conflict IS NOT NULL")).toBe('Rechnung Garagentor');
	expect(sql('SELECT count(*) FROM dms_documents WHERE document_type_id IS NOT NULL')).toBe('5');

	await page.goto('/dms');
	await expect(page.getByTestId('dms-kind-conflicts')).toBeVisible();
	await expect(page.getByTestId('dms-row')).toHaveCount(documents.length);
	await shot(page, '1-overview', 'dms-kind-conflicts');
	await shot(page, '5-list', 'dms-list');

	await page.getByTestId('dms-row').getByRole('link', { name: 'Rechnung Garagentor' }).dblclick();
	await expect(page.getByTestId('dms-edit-type')).toBeVisible();
	await shot(page, '2-detail', 'dms-edit-type');
	// the one list, opened for the picture: built-in kinds and the company's own ones
	await page.getByTestId('dms-edit-type').evaluate((el: HTMLSelectElement) => {
		el.size = el.querySelectorAll('option, optgroup').length;
		el.style.height = 'auto';
	});
	await shot(page, '4-one-list', 'dms-edit-type');
	await page.getByTestId('dms-edit-type').evaluate((el: HTMLSelectElement) => {
		el.size = 0;
		el.style.height = '';
	});
	await expect(page.getByTestId('dms-edit-type').locator('option:checked')).toHaveText('Mietvertrag Garage');
	await expect(page.getByTestId('dms-detail-kind-conflict')).toBeVisible();

	await page.goto('/dms');
	await page.getByTestId('dms-row').getByRole('link', { name: 'Mahnung Zeitschrift' }).dblclick();
	await page.getByTestId('dms-edit-type').selectOption({ label: 'Nebenkosten' });
	await expect(page.getByTestId('dms-edit-type').locator('option:checked')).toHaveText('Nebenkosten');

	await page.goto('/dms/masters');
	await page.getByTestId('masters-row').filter({ hasText: 'Mietvertrag Garage' }).getByRole('button').first().click();
	await shot(page, '3-masters');
});
