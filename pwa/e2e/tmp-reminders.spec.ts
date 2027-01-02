import { expect, test } from './systemprotokolle';
import { spawn, type ChildProcess } from 'node:child_process';
import { mkdirSync, openSync, writeFileSync } from 'node:fs';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Throwaway run of card 46E0D83B: real backend, real Postgres, real worker, invented contract. Never merged.
const setupToken = process.env.E2E_SETUP_TOKEN;
const appBin = process.env.E2E_APP_BIN;
const out = process.env.E2E_SCREENSHOT_DIR ?? 'shots';
test.skip(!setupToken || !appBin, 'needs scripts/e2e-dms-ocr-failure.sh');

const LINES = [
	'Mobilfunkvertrag (erfundenes Beispiel)',
	'zwischen Musterfunk GmbH und Robin Beispiel',
	'Vertragsnummer: MF-2025-17',
	'§ 1 Leistung',
	'Der Anbieter stellt den Anschluss bereit.',
	'§ 2 Laufzeit und Kündigung',
	'Vertragsbeginn: 01.05.2025',
	'Laufzeit: 24 Monate',
	'Kündigungsfrist: 4 Wochen zum Ende der Laufzeit',
	'Unterschrift Kunde'
];

// textPdf() of scan-pdf.ts has no encoding; umlauts need WinAnsi.
function pdf(lines: string[]): Buffer {
	const content = lines.map((l, i) => `BT /F1 13 Tf 72 ${760 - i * 22} Td (${l.replace(/[()\\]/g, (c) => '\\' + c)}) Tj ET`).join('\n');
	const objs = [
		'<< /Type /Catalog /Pages 2 0 R >>',
		'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
		'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
		`<< /Length ${Buffer.byteLength(content, 'latin1')} >>\nstream\n${content}\nendstream`,
		'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>'
	];
	let body = '%PDF-1.4\n';
	const offsets: number[] = [];
	objs.forEach((o, i) => {
		offsets.push(Buffer.byteLength(body, 'latin1'));
		body += `${i + 1} 0 obj\n${o}\nendobj\n`;
	});
	const xref = Buffer.byteLength(body, 'latin1');
	body += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`;
	body += `trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
	return Buffer.from(body, 'latin1');
}

let worker: ChildProcess | undefined;
test.afterAll(() => {
	worker?.kill('SIGTERM');
});

const de = (d: string) => d.split('-').reverse().join('.');
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');

test('a person and an agent postpone only the reminder, the deadline stays', async ({ browser }) => {
	test.setTimeout(240_000);
	mkdirSync(out, { recursive: true });
	const context = await browser.newContext();
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	const log = openSync(`${out}/worker.log`, 'a');
	worker = spawn(appBin!, ['worker', '--kinds', 'dms.ocr', '--poll-ms', '300'], { env: process.env, stdio: ['ignore', log, log] });
	await page.goto('/dms');
	await page.getByTestId('dms-file-input').setInputFiles({ name: 'Mobilfunkvertrag.pdf', mimeType: 'application/pdf', buffer: pdf(LINES) });

	const session = await (await page.request.get('/api/v1/auth/session')).json();
	const headers = { 'X-CSRF-Token': session.csrf_token };
	await page.goto('/dms');
	await page.getByTestId('dms-row').first().getByRole('link').first().click();
	await expect(page).toHaveURL(/\/dms\/[0-9a-f-]{36}$/);
	const doc = page.url().split('/').pop()!;
	const me = await (await page.request.get('/api/v1/tenants')).json();
	const tenant = (me.items ?? me.tenants ?? me)[0].id;
	const base = `/api/v1/tenants/${tenant}/reminders`;
	const json = async (r: Awaited<ReturnType<typeof page.request.get>>, status: number) => {
		expect(r.status(), await r.text()).toBe(status);
		return r.json();
	};

	// 1. The real worker reads the text; the deadline is only a suggestion.
	let suggestion: any;
	await expect
		.poll(async () => {
			const body = await json(await page.request.get(`${base}/suggestions`), 200);
			suggestion = body.items.find((s: any) => s.kind === 'cancellation');
			return suggestion?.deadline_on;
		}, { timeout: 90_000 })
		.toBe('2027-04-02');
	expect((await json(await page.request.get(base), 200)).items).toHaveLength(0);

	// 2. A person accepts it.
	const made = await json(
		await page.request.post(`${base}/suggestions/decide`, { headers, data: { record_type: 'dms.document', record_id: doc, key: suggestion.key, decision: 'accept' } }),
		201
	);
	const before = (await json(await page.request.get(base), 200)).items[0];

	// 3. An agent (MCP, own token) moves only the reminder and reads the due list.
	const token = (await json(await page.request.post('/api/v1/auth/api-tokens', { headers, data: { name: 'Beispiel-Agent', scopes: ['dms.read', 'dms.write'], tenant_id: tenant } }), 201)).token;
	const tool = async (name: string, args: object) => {
		const r = await page.request.post('/mcp', { headers: { Authorization: `Bearer ${token}` }, data: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } } });
		const result = (await json(r, 200)).result;
		expect(result.isError, JSON.stringify(result)).toBeFalsy();
		return result.structuredContent;
	};
	await tool('dms_update_reminder', { reminder_id: before.id, remind_on: '2027-03-26' });
	const byAgent = (await tool('dms_list_reminders', {})).reminders[0];
	const after = (await json(await page.request.get(base), 200)).items[0];
	expect(after.deadline_on).toBe('2027-04-02');
	expect(after.date).toBe('2027-04-02');
	expect(after.remind_on).toBe('2027-03-26');
	expect(byAgent.deadline_on).toBe('2027-04-02');
	expect(byAgent.remind_on).toBe('2027-03-26');
	writeFileSync(`${out}/responses.json`, JSON.stringify({ suggestion, made, before, after, byAgent }, null, 2));

	// Picture for a person: the real values of the run, in plain words.
	const steps = suggestion.evidence.steps.map((s: any) => `<tr><td>${esc(s.label)}</td><td>${esc(s.value)}</td></tr>`).join('');
	const group = (g: string) => ({ overdue: 'Überfällig', soon: 'In den nächsten 14 Tagen', later: 'Später' })[g] ?? g;
	const card = (title: string, item: any, changed: boolean) => `<div class="card"><h3>${title}</h3>
		<p class="name">${esc(item.title)}</p><p class="doc">Dokument: ${esc(item.record_title)} · Abschnitt „${group(item.group)}“</p>
		<div class="row"><span>Frist (letzter Tag)</span><b>${de(item.deadline_on)}</b>${changed ? '<em class="same">unverändert</em>' : ''}</div>
		<div class="row ${changed ? 'hit' : ''}"><span>Erinnerung am</span><b>${de(item.remind_on)}</b>${changed ? `<em class="new">vorher ${de(before.remind_on)}</em>` : ''}</div></div>`;
	const view = await context.newPage();
	await view.setViewportSize({ width: 1100, height: 900 });
	await view.setContent(`<!doctype html><meta charset="utf-8"><style>
		body{font:17px/1.45 system-ui,sans-serif;margin:32px;color:#16181d;background:#f5f6f8}h1{font-size:26px;margin:0 0 6px}h2{font-size:19px;margin:24px 0 8px}
		.check{background:#fff3c4;border:2px solid #d9a400;border-radius:10px;padding:12px 16px;font-weight:600}
		.card{background:#fff;border-radius:12px;padding:16px 20px;box-shadow:0 1px 4px #0002}h3{margin:0 0 6px;font-size:16px;color:#444}
		.two{display:grid;grid-template-columns:1fr 1fr;gap:18px}.name{font-weight:700;margin:0}.doc{margin:2px 0 10px;color:#555}
		.row{display:flex;gap:12px;align-items:center;padding:7px 8px;border-radius:8px}.row span{width:150px;color:#555}.hit{background:#dff0ff;outline:2px solid #1769c2}
		em{font-style:normal;font-size:14px;padding:1px 8px;border-radius:20px}.same{background:#ddf4df;color:#14601f}.new{background:#1769c2;color:#fff}
		table{border-collapse:collapse}td{padding:3px 18px 3px 0;vertical-align:top}td:first-child{color:#555}blockquote{margin:8px 0;padding:8px 14px;border-left:4px solid #888;background:#f0f1f4}
		small{color:#555}</style>
		<h1>„Später erinnern“ verschiebt nur die Erinnerung, nicht die Frist</h1>
		<p class="check">Hier prüfen: Rechts ist nur „Erinnerung am“ anders (blau). Die Frist 02.04.2027 ist links und rechts gleich.</p>
		<h2>1 · Der Server schlägt die Frist aus dem Vertrag vor (noch nichts übernommen)</h2>
		<div class="card"><p class="name">${esc(suggestion.title)} – letzter Tag ${de(suggestion.deadline_on)}</p>
		<blockquote>Fundstelle im Dokument: „${esc(suggestion.evidence.excerpt)}“</blockquote><table>${steps}</table></div>
		<h2>2 · Übernommen, danach „später erinnern“ durch einen KI-Helfer</h2>
		<div class="two">${card('Vorher (nach „Übernehmen“)', before, false)}${card('Nachher (Fälligkeitsliste)', after, true)}</div>
		<p><small>Es gibt noch keine Oberfläche. Dieses Bild zeigt die Antworten eines echten Servers mit Datenbank und Texterkennung auf einen erfundenen Vertrag (Testlauf vom 02.01.2027).</small></p>`);
	await view.screenshot({ path: `${out}/fristen-durchlauf.png`, fullPage: true });
});
