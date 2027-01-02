// Card 62A39513 against the REAL backend with invented data: the worker reads the uploads, folders are made and filled in the
// app, then the walk of the card: open "Alle Dokumente", choose a folder on the left, filter, see the chosen document beside the
// list. Afterwards 5,000 documents. E2E_SCREENSHOT_DIR keeps pictures light and dark at 360, 728 and 1440.
import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, openSync } from 'node:fs';
import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

const token = process.env.E2E_SETUP_TOKEN;
const out = process.env.E2E_SCREENSHOT_DIR;
test.skip(!token || !process.env.E2E_LIST || !process.env.E2E_APP_BIN, 'use E2E_LIST=1 E2E_SPEC=e2e/dms-list.spec.ts scripts/e2e-dms-ocr-failure.sh');
// the headless shell leaves the PDF preview blank
test.use({ channel: 'chromium', viewport: { width: 1440, height: 900 } });

let worker: ChildProcess | undefined;
test.afterAll(() => {
	worker?.kill('SIGTERM');
});

const sql = (statement: string) =>
	execFileSync('docker', ['exec', process.env.E2E_DB_CONTAINER!, 'psql', '-U', 'labhub', '-d', process.env.E2E_DB_NAME!, '-XAtq', '-v', 'ON_ERROR_STOP=1', '-c', statement]).toString().trim();

const invoice = (from: string, subject: string, date: string, amount: string, due: string) => [
	from, 'Rechnung', `Rechnungsdatum ${date}`, subject, `Rechnungsbetrag ${amount} EUR`, `Zahlbar bis ${due}`
];
const documents: { title: string; folder: string; lines: string[] }[] = [
	{ title: 'Stromrechnung Dezember', folder: 'Wohnung', lines: invoice('Stadtwerke Musterstadt', 'Stromlieferung November 2026', '18.12.2026', '84,20', '30.12.2026') },
	{ title: 'Wasserabschlag 2026', folder: 'Wohnung', lines: invoice('Wasserwerk Beispiel', 'Abschlag Wasser und Abwasser', '03.12.2026', '38,00', '17.12.2026') },
	{ title: 'Nebenkostenabrechnung 2025', folder: 'Wohnung', lines: invoice('Hausverwaltung Muster', 'Nachzahlung Nebenkosten 2025', '12.11.2026', '212,75', '15.01.2027') },
	{ title: 'Mietvertrag Lagerraum', folder: 'Wohnung', lines: ['Mietvertrag', 'zwischen Vermieter Beispiel und Mieter Muster', 'Mietbeginn 01.01.2026', 'Kündigungsfrist 3 Monate', 'monatliche Miete 60,00 EUR'] },
	{ title: 'Beitrag Haftpflicht 2027', folder: 'Versicherungen', lines: invoice('Beispiel Versicherung AG', 'Jahresbeitrag Haftpflicht', '02.12.2026', '61,35', '01.02.2027') },
	{ title: 'Rechnung Büromaterial', folder: '', lines: invoice('Muster Bürobedarf GmbH', 'Papier und Toner', '09.12.2026', '129,90', '20.01.2027') },
	{ title: 'Anschreiben Verein', folder: '', lines: ['Beispiel Verein', 'Sehr geehrte Damen und Herren,', 'die Mitgliederversammlung findet im März statt.', 'Mit freundlichen Grüßen'] }
];

async function pdf(page: Page, lines: string[]): Promise<Buffer> {
	const sheet = await page.context().newPage();
	await sheet.setContent(`<body style="font:18px Helvetica;padding:48px">${lines.map((l) => `<p>${l}</p>`).join('')}</body>`);
	const bytes = await sheet.pdf({ format: 'A4' });
	await sheet.close();
	return bytes;
}

async function shots(page: Page, name: string, widths = [360, 728, 1440]) {
	if (!out) return;
	mkdirSync(out, { recursive: true });
	for (const scheme of ['light', 'dark'] as const) {
		for (const width of widths) {
			await page.setViewportSize({ width, height: width === 360 ? 780 : width === 728 ? 960 : 900 });
			await page.emulateMedia({ colorScheme: scheme });
			await page.evaluate(() => document.fonts.ready);
			await page.waitForTimeout(700);
			await page.screenshot({ path: `${out}/${name}-${width}-${scheme}.png` });
		}
	}
	await page.setViewportSize({ width: 1440, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

async function accessible(page: Page) {
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		// axe must not sample colours in the middle of the theme transition
		await page.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
		await expect.poll(() => page.evaluate(() => document.getAnimations().filter((a) => a instanceof CSSTransition).length)).toBe(0);
		const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).exclude('iframe').analyze();
		const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
		expect(bad.map((v) => `${scheme} ${v.id}: ${v.nodes.map((n) => n.target.join(' ') + ' ' + n.any.map((a) => a.message).join()).join(' | ')}`)).toEqual([]);
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

test('All documents: folder on the left, filtered list, document beside it; 5,000 documents stay fluent', async ({ page, context }) => {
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
	worker = spawn(process.env.E2E_APP_BIN!, ['worker', '--kinds', 'dms.ocr,dms.thumbnail', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });

	await page.goto('/dms');
	await expect(page.getByTestId('dms-empty')).toBeVisible();
	await shots(page, 'leer', [360, 1440]);
	await page.getByTestId('dms-add').click();
	await page.getByTestId('dms-file-input').setInputFiles(
		await Promise.all(documents.map(async (d) => ({ name: `${d.title}.pdf`, mimeType: 'application/pdf', buffer: await pdf(page, d.lines) })))
	);
	await expect.poll(() => sql("SELECT count(*) FROM dms_documents WHERE status <> 'processing'"), { timeout: 180_000 }).toBe(String(documents.length));

	// two folders, filled with the selection bar of the list
	for (const name of ['Wohnung', 'Versicherungen']) {
		await page.getByTestId('dms-folder-new').click();
		await page.getByTestId('dms-folder-name').fill(name);
		await page.getByTestId('dms-folder-save').click();
		await expect(page.getByTestId('dms-folder').filter({ hasText: name })).toBeVisible();
		await page.goto('/dms');
		for (const d of documents.filter((d) => d.folder === name)) await page.getByTestId('dms-row').filter({ hasText: d.title }).getByTestId('dms-row-select').check();
		await page.getByTestId('dms-bulk-folder').selectOption({ label: name });
		await page.getByTestId('dms-bulk-apply').click();
		await expect(page.getByTestId('dms-bulk-notice')).toBeVisible({ timeout: 30_000 });
	}

	// the walk of the card
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(documents.length);
	await shots(page, 'alle');
	await page.getByTestId('dms-folder').filter({ hasText: 'Wohnung' }).click();
	await expect(page.getByTestId('dms-title')).toHaveText('Wohnung');
	await expect(page.getByTestId('dms-row')).toHaveCount(4);
	await page.getByTestId('dms-filter').click();
	await page.getByTestId('dms-category-art').click();
	await page.getByTestId('dms-values').getByRole('checkbox', { name: /Rechnung/ }).check();
	await shots(page, 'filter');
	await page.getByTestId('dms-show').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await page.getByTestId('dms-row').filter({ hasText: 'Stromrechnung' }).getByRole('link').first().click();
	await expect(page.getByTestId('dms-side-title')).toHaveText('Stromrechnung Dezember');
	await expect(page.getByTestId('dms-preview-pdf')).toHaveAttribute('src', /^blob:/);
	await page.waitForTimeout(1500); // the PDF viewer paints after the frame is there
	await accessible(page);
	await expect(page.getByTestId('dms-side-preview')).toContainText('Wohnung');
	await shots(page, 'ordner-vorschau', [1440]);
	await shots(page, 'ordner-gefiltert', [360, 728]);

	// its page, with previous and next of this list
	await page.getByTestId('dms-row').filter({ hasText: 'Stromrechnung' }).getByRole('link').first().dblclick();
	await expect(page.getByTestId('dms-detail-title')).toHaveText('Stromrechnung Dezember');
	await expect(page.getByTestId('dms-preview-pdf')).toHaveAttribute('src', /^blob:/);
	await page.getByTestId('dms-step-next').click();
	await expect(page.getByTestId('dms-detail-title')).toHaveText('Wasserabschlag 2026');
	await page.waitForTimeout(1500);
	await shots(page, 'dokument');
	await page.getByTestId('dms-back').click();
	await expect(page.getByTestId('dms-title')).toHaveText('Wohnung');

	// 5,000 invented documents
	const tenant = sql('SELECT tenant_id FROM dms_documents LIMIT 1');
	sql(`INSERT INTO dms_documents (tenant_id, title, doc_date, source) SELECT '${tenant}', 'Beleg ' || n, DATE '2026-11-01' - (n % 900), 'upload' FROM generate_series(1, 5000) n`);
	await page.goto('/dms');
	const started = Date.now();
	await expect(page.getByTestId('dms-count')).toContainText('5.007');
	console.log(`list of 5,007 documents shown after ${Date.now() - started} ms`);
	expect(await page.getByTestId('dms-row').count()).toBeLessThan(60);
	await shots(page, 'fuenftausend', [1440]);
	const jumped = Date.now();
	await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
	await expect(page.locator('a[data-row-link][data-offset="5006"]')).toBeVisible();
	console.log(`last row shown ${Date.now() - jumped} ms after the jump to the end`);
	expect(await page.getByTestId('dms-row').count()).toBeLessThan(60);
});
