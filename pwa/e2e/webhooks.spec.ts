import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { closeSync, mkdirSync, openSync } from 'node:fs';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import type { Locator, Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

const setupToken = process.env.E2E_SETUP_TOKEN;
const appBin = process.env.E2E_APP_BIN;
const backend = process.env.E2E_BACKEND_URL;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(process.env.E2E_SPEC !== 'e2e/webhooks.spec.ts' || !setupToken || !appBin || !backend,
	'Needs a fresh hub database, a worker binary and a local webhook receiver');

// AK-K7-4: make a real domain event and let a real worker deliver it to a local receiver.
test('connected services from the browser and MCP against the same running hub', async ({ context, page, request }) => {
	test.setTimeout(75_000);
	const received: string[] = [];
	const receiver = createServer((incoming, response) => {
		incoming.on('end', () => {
			received.push(String(incoming.headers['x-hub-event-type']));
			response.writeHead(received.length === 1 ? 503 : 204).end();
		});
		incoming.resume();
	});
	receiver.listen(0, '127.0.0.1');
	await once(receiver, 'listening');
	const url = `http://127.0.0.1:${(receiver.address() as AddressInfo).port}/belegarchiv`;

	let worker: ReturnType<typeof spawn> | undefined;
	try {
		await addVirtualAuthenticator(context, page);
		await context.grantPermissions(['clipboard-read', 'clipboard-write']);
		await page.goto('/setup');
		await page.getByLabel('Setup-Token').fill(setupToken!);
		await page.getByLabel('Kennung').fill('root');
		await page.getByLabel('Anzeigename').fill('Mara Muster');
		await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
		await expect(page).toHaveURL(/\/dashboard$/);
		await page.goto('/settings/modules');
		await page.getByTestId('module-toggle-invoice').click();
		await expect(page.getByTestId('nav-invoice')).toBeAttached();

		const session = await (await context.request.get('/api/v1/auth/session')).json();
		const tenantID = session.memberships[0].tenant_id as string;
		const tenant = `/api/v1/tenants/${tenantID}`;
		const headers = { 'X-CSRF-Token': session.csrf_token as string };
		const send = async (method: 'post' | 'put', path: string, data: unknown) => {
			const res = await context.request[method](tenant + path, { headers, data });
			expect(res.ok(), `${path} returned ${res.status()}`).toBeTruthy();
			return (await res.json()) as { id: string };
		};
		await send('put', '/invoice/settings', { sender_name: 'Beispiel Druck GmbH', city: 'Musterstadt', currency: 'EUR' });
		const series = await send('post', '/invoice/series', { code: 're', name: 'Rechnungen', number_format: 'RE-{N:4}' });
		const type = await send('post', '/invoice/document-types', { code: 'invoice', name: 'Rechnung', kind: 'invoice', default_series_id: series.id });
		const contact = await send('post', '/contacts', { kind: 'organization', display_name: 'Muster AG' });

		await page.goto('/settings/webhooks');
		await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
		await pictures(page, 'leer');
		await page.getByRole('button', { name: 'Dienst verbinden' }).click();
		await page.getByLabel('Zieladresse').fill(url);
		await page.getByRole('checkbox', { name: 'Rechnung abgeschlossen' }).check();
		await page.getByRole('button', { name: 'Verbinden', exact: true }).click();
		const secret = page.getByRole('dialog', { name: 'Signaturgeheimnis sichern' });
		await expect(secret).toBeVisible();
		await secret.getByRole('button', { name: 'Geheimnis kopieren' }).click();
		expect(await page.evaluate(async () => (await navigator.clipboard.readText()).startsWith('whsec_'))).toBe(true);
		await pictures(page, 'geheimnis', [secret.locator('code')]);
		await secret.getByRole('button', { name: 'Fertig' }).click();
		await page.reload();
		await expect(secret).toBeHidden();

		const doc = await send('post', '/invoice/documents', {
			document_type_id: type.id, contact_id: contact.id, issue_date: new Date().toISOString().slice(0, 10), currency: 'EUR',
			lines: [{ kind: 'item', description: 'Flyer A5', quantity: '1', unit_price: '100', tax_rate: '19' }]
		});
		const log = process.env.E2E_WORKER_LOG ? openSync(process.env.E2E_WORKER_LOG, 'a') : 'ignore';
		worker = spawn(appBin!, ['worker', '--kinds', 'webhook.deliver', '--poll-ms', '300'], { stdio: ['ignore', log, log] });
		if (typeof log === 'number') closeSync(log);
		await once(worker, 'spawn');
		await send('post', `/invoice/documents/${doc.id}/finalize`, {});

		const tokenResult = await context.request.post('/api/v1/auth/api-tokens', {
			headers, data: { name: 'Webhook-Prüfung', tenant_id: tenantID, scopes: ['tenant.webhook.read', 'tenant.webhook.manage'] }
		});
		expect(tokenResult.status()).toBe(201);
		const { token } = await tokenResult.json();
		const mcp = async (name: string, args: Record<string, unknown> = {}) => {
			const response = await request.post(`${backend}/mcp`, {
				headers: { Authorization: `Bearer ${token}` },
				data: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: args } }
			});
			expect(response.ok()).toBeTruthy();
			const { result } = await response.json();
			expect(result.isError).toBe(false);
			return result.structuredContent;
		};
		const read = await mcp('webhook_list');
		const endpoint = read.items.find((item: { url: string }) => item.url === url);
		expect(endpoint).toBeDefined();
		expect('secret' in endpoint).toBe(false);

		await expect.poll(async () => (await mcp('webhook_deliveries', { id: endpoint.id })).items[0]?.last_status).toBe(503);
		await page.getByRole('button', { name: 'Zustellungen anzeigen' }).click();
		await expect(page.getByText('Erneuter Versuch geplant')).toBeVisible();
		await expect(page.getByText('Der Dienst war vorübergehend nicht verfügbar.')).toBeVisible();
		await pictures(page, 'wiederholung');
		await expect.poll(async () => (await mcp('webhook_deliveries', { id: endpoint.id })).items[0]?.state, { timeout: 20_000 }).toBe('delivered');
		await page.getByRole('button', { name: 'Zustellungen ausblenden' }).click();
		await page.getByRole('button', { name: 'Zustellungen anzeigen' }).click();
		await expect(page.getByText('Zugestellt', { exact: true })).toBeVisible();
		expect(received).toEqual(['invoice.document.finalized', 'invoice.document.finalized']);
		await pictures(page, 'zugestellt');

		await page.getByRole('button', { name: 'Verbindung löschen' }).click();
		await pictures(page, 'loeschen');
		await page.getByRole('dialog').getByRole('button', { name: 'Löschen', exact: true }).click();
		await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
		expect((await mcp('webhook_list')).items).toHaveLength(0);

		const created = await mcp('webhook_create', { url, event_types: ['invoice.document.finalized'] });
		expect(typeof created.secret === 'string').toBe(true);
		await page.reload();
		await expect(page.getByText(url, { exact: true })).toBeVisible();
		expect((await mcp('webhook_delete', { id: created.id })).deleted).toBe(true);
		await page.reload();
		await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
	} finally {
		if (worker?.pid && worker.exitCode === null && worker.signalCode === null) {
			const exit = once(worker, 'exit');
			worker.kill('SIGTERM');
			const force = setTimeout(() => worker?.kill('SIGKILL'), 5000);
			try { await exit; } finally { clearTimeout(force); }
		}
		await new Promise<void>((resolve, reject) => receiver.close((error) => error ? reject(error) : resolve()));
	}
});

async function pictures(page: Page, state: string, mask: Locator[] = []) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	const initial = page.viewportSize()!;
	for (const [width, height] of [[1280, 900], [820, 900], [390, 844]]) {
		await page.setViewportSize({ width, height });
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			if (mode === 'dark') await expect(page.locator('html')).toHaveClass(/\bdark\b/);
			else await expect(page.locator('html')).not.toHaveClass(/\bdark\b/);
			await page.evaluate(() => document.fonts.ready.then(() => undefined));
			expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBe(width);
			await page.screenshot({ path: `${shotDir}/webhooks-${state}-${width}-${mode}.png`, fullPage: true, animations: 'disabled', mask });
		}
	}
	await page.setViewportSize(initial);
	await page.emulateMedia({ colorScheme: 'light' });
}
