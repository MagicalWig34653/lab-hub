import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_OPEN_REQUEST, MOCK_SETUP_TOKEN } from '../mock/api';

// Karte 7D0C2DE4 (Abnahme f-d23b8dbb): consent page for AI clients (OAuth) and the token page for MCP, against the mock backend. Synthetic data only.
// E2E_SHOTS=<dir> additionally writes captioned pictures (phone and desktop, light and dark) for the acceptance report.

const REQUEST = '3f2b8c1e-9d4a-4e6b-8a57-1c2d3e4f5a6b';

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: Parameters<typeof addVirtualAuthenticator>[0]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
	// the client's callback address does not exist in the test; answer it so the browser has somewhere to land
	await page.route('https://client.example.org/**', (route) => route.fulfill({ status: 200, contentType: 'text/html', body: '<p>client</p>' }));
}

async function noSeriousA11y(page: Page) {
	await page.addStyleTag({ content: '*, *::before, *::after { transition: none !important; }' });
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
}

/** Captioned picture for the acceptance report ("Hier prüfen: …"); only when E2E_SHOTS is set. */
async function shot(page: Page, name: string, caption: string) {
	const dir = process.env.E2E_SHOTS;
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	await page.evaluate((text) => {
		document.getElementById('shot-caption')?.remove();
		const bar = document.createElement('div');
		bar.id = 'shot-caption';
		bar.textContent = text;
		// in the page flow above the app, never on top of the thing to check
		bar.style.cssText = 'position:relative;z-index:1000;padding:8px 12px;background:#111;color:#fff;font:600 13px system-ui';
		document.body.prepend(bar);
	}, `Hier prüfen: ${caption}`);
	await page.screenshot({ path: `${dir}/${name}.png`, fullPage: true });
}

test('AK-OA consent: tenant and access are chosen, only the chosen scopes go to the hub, the client gets the code', async ({ page, context }) => {
	await bootstrap(page, context);
	const posted: string[] = [];
	page.on('request', (r) => {
		if (r.url().includes('/decision')) posted.push(r.postData() ?? '');
	});
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await expect(page.getByTestId('oauth-lead')).toContainText('Claude Code');
	await expect(page.getByTestId('oauth-lead')).toContainText('client.example.org');
	await expect(page.getByTestId('oauth-scope-dms.read')).toBeChecked();
	await expect(page.getByTestId('oauth-scope-dms.suggest')).toBeChecked();
	await expect(page.getByTestId('oauth-consent')).toContainText('Klärstapel');
	await expect(page.getByTestId('oauth-consent')).toContainText('Dokumente lesen');
	await expect(page.getByTestId('oauth-consent')).not.toContainText(/dms\.|Search documents|Werkzeuge/);
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await noSeriousA11y(page);
		await shot(page, `einwilligung-${mode}-1-vorgewaehlt`, 'Mandant, Zugriffe (lesen / Vorschläge schreiben) und der Hinweis, dass der Client ungeprüft ist');
	}
	await page.emulateMedia({ colorScheme: 'light' });

	await page.getByTestId('oauth-scope-dms.suggest').uncheck();
	await page.getByTestId('oauth-allow').click();
	await expect(page).toHaveURL(/client\.example\.org\/callback\?code=synthetic-code&state=st-1/);
	expect(posted).toHaveLength(1);
	const body = JSON.parse(posted[0]);
	expect(body.approve).toBe(true);
	expect(body.scopes).toEqual(['dms.read']);
	expect(body.tenant_id).toMatch(/^[0-9a-f-]{36}$/i);

	// the connection is listed on the token page and can be revoked there
	await page.goto('/dms/tokens');
	await expect(page.getByTestId('grant-row')).toHaveCount(1);
	await expect(page.getByTestId('grant-row')).toContainText('Claude Code');
	await expect(page.getByTestId('grant-row')).toContainText('Firma Meine Firma: Dokumente lesen');
	await expect(page.getByTestId('grant-row')).not.toContainText('dms.');
	await shot(page, 'verbundene-clients-hell', 'unter „Verbundene KI-Clients“ steht der Client mit Mandant und Zugriffen; Widerrufen beendet ihn sofort');
	await page.getByTestId('grant-revoke').click();
	await page.getByTestId('grant-revoke-dialog').getByRole('button', { name: 'Widerrufen' }).click();
	await expect(page.getByTestId('grants-empty')).toBeVisible();
});

test('AK-OA consent: cancel sends no scopes, a broken link shows no form', async ({ page, context }) => {
	await bootstrap(page, context);
	const posted: string[] = [];
	page.on('request', (r) => {
		if (r.url().includes('/decision')) posted.push(r.postData() ?? '');
	});
	await page.goto('/oauth-consent?request=kaputt');
	await expect(page.getByTestId('oauth-gone')).toBeVisible();
	await expect(page.getByTestId('oauth-allow')).toHaveCount(0);
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await page.getByTestId('oauth-deny').click();
	await expect(page).toHaveURL(/error=access_denied/);
	expect(JSON.parse(posted[0])).toEqual({ approve: false });
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await page.getByTestId('oauth-scope-dms.read').uncheck();
	await page.getByTestId('oauth-scope-dms.suggest').uncheck();
	await expect(page.getByTestId('oauth-allow')).toBeDisabled();
});

test('AK-OA token page: the MCP access is created for the active tenant and says so', async ({ page, context }) => {
	await bootstrap(page, context);
	const posted: string[] = [];
	page.on('request', (r) => {
		if (r.url().endsWith('/api/v1/auth/api-tokens') && r.method() === 'POST') posted.push(r.postData() ?? '');
	});
	await page.goto('/dms/tokens');
	await expect(page.locator('body')).toContainText('ein KI-Client (MCP) kann damit Dokumente lesen');
	await expect(page.getByTestId('token-hint')).toContainText('Meine Firma');
	await expect(page.getByTestId('token-hint')).not.toContainText('allen deinen Mandanten');
	// the intro points "below" for the sign-in way: the address to enter must be there, without choosing a token scope
	await expect(page.getByTestId('grants-mcp-url')).toHaveText(`${new URL(page.url()).origin}/mcp`);
	await page.getByTestId('token-name').fill('Claude Code');
	await page.getByTestId('token-scope').selectOption('mcp');
	await expect(page.getByTestId('token-mcp-hint')).toContainText('/mcp');
	await expect(page.getByTestId('token-mcp-hint')).toContainText('OAuth');
	await page.getByTestId('token-create').click();
	await expect(page.getByTestId('token-fresh-tenant')).toContainText('Meine Firma');
	await expect(page.getByTestId('token-row').first().getByTestId('token-tenant')).toHaveText('Meine Firma');
	const body = JSON.parse(posted[0]);
	expect(body.scopes).toEqual(['dms.read', 'dms.suggest']);
	expect(body.tenant_id).toMatch(/^[0-9a-f-]{36}$/i);
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await noSeriousA11y(page);
		await shot(page, `token-seite-${mode}`, 'Einleitung nennt den KI-Zugang, „Mandant“-Spalte und der Hinweis „gilt nur im Mandanten“; MCP-Hinweis mit Adresse /mcp');
	}
});

// Card CFEFB4A7: a client that asks only for operator access, confirmed by someone else, gets an explanation instead of an empty list.
test('AK-OA consent: nothing this account may grant says who can', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route(`**/api/v1/auth/oauth/requests/${REQUEST}`, (route) =>
		route.fulfill({ json: { id: REQUEST, client_name: 'Claude Code', redirect_host: 'client.example.org', scopes: [], expires_at: '2099-01-01T00:00:00Z' } })
	);
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await expect(page.getByTestId('oauth-nothing')).toContainText('Betreiber');
	await expect(page.getByTestId('oauth-allow')).toBeDisabled();
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await noSeriousA11y(page);
		await shot(page, `einwilligung-ohne-betreiber-${mode}`, 'ohne Betreiber-Konto erklärt die Seite, wer zustimmen kann');
	}
});

// Card CFEFB4A7 (acceptance): access for the whole hub and access for one tenant stand apart, on consent and in the list.
test('AK-OA consent and list: the tenant choice belongs only to the tenant access', async ({ page, context }) => {
	await bootstrap(page, context);
	const { memberships } = await (await page.request.get('/api/v1/auth/session')).json();
	const access = (name: string, instance: boolean) => ({ name, instance, selected: !instance, tenants: instance ? [] : [memberships[0].tenant_id] });
	await page.route(`**/api/v1/auth/oauth/requests/${REQUEST}`, (route) =>
		route.fulfill({ json: { id: REQUEST, client_name: 'Claude Code', redirect_host: 'client.example.org', expires_at: '2099-01-01T00:00:00Z',
			scopes: [access('backup.read', true), access('backup.run', true), access('dms.read', false)] } })
	);
	await page.route('**/api/v1/auth/oauth/grants', (route) =>
		route.fulfill({ json: { items: [{ id: REQUEST, client_name: 'Claude Code', tenant_id: REQUEST, tenant_name: 'Meine Firma',
			scopes: ['backup.read', 'dms.read'], created_at: '2026-12-20T00:00:00Z', last_used_at: null }] } })
	);
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	const whole = page.getByTestId('oauth-reach-instance');
	const tenant = page.getByTestId('oauth-reach-tenant');
	await expect(whole).toContainText('Sicherung starten');
	await expect(whole.getByTestId('oauth-tenant')).toHaveCount(0);
	await expect(tenant.getByTestId('oauth-tenant')).toBeVisible();
	await expect(tenant).toContainText('Dokumente lesen');
	await expect(tenant).not.toContainText('Sicherung');
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await noSeriousA11y(page);
		await shot(page, `einwilligung-gemischt-${mode}`, 'oben der Zugriff für den ganzen LAB hub, darunter getrennt der Zugriff für einen Mandanten');
	}
	await page.goto('/dms/tokens');
	await expect(page.getByTestId('grant-row')).toContainText('Ganzer LAB hub: Stand der Sicherung ansehen');
	await expect(page.getByTestId('grant-row')).toContainText('Firma Meine Firma: Dokumente lesen');
});

// Card 8B070B1F: the list is one core component; it sits on the token page, and on the backup page while the document module is off.
test('connected AI clients: on the backup page without the document module, on the token page with it', async ({ page, context }) => {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	let items = [{ id: REQUEST, client_name: 'Claude Code', tenant_id: REQUEST, tenant_name: 'Meine Firma', scopes: ['backup.read'], created_at: '2026-12-20T00:00:00Z', last_used_at: null }];
	await page.route('**/api/v1/auth/oauth/grants', (route) => route.fulfill({ json: { items } }));
	await page.route(`**/api/v1/auth/oauth/grants/${REQUEST}`, (route) => {
		items = [];
		return route.fulfill({ status: 204 });
	});

	async function pictures(name: string, caption: string) {
		for (const [device, size] of [['desktop', { width: 1280, height: 1200 }], ['phone', { width: 390, height: 1500 }]] as const) {
			await page.setViewportSize(size);
			for (const mode of ['light', 'dark'] as const) {
				await page.emulateMedia({ colorScheme: mode });
				await noSeriousA11y(page);
				await shot(page, `${name}-${device}-${mode}`, caption);
			}
		}
		await page.evaluate(() => document.getElementById('shot-caption')?.remove());
		await page.setViewportSize({ width: 1280, height: 800 });
	}

	await page.goto('/settings/backup');
	await expect(page.getByTestId('grants-mcp-url')).toHaveText(`${new URL(page.url()).origin}/mcp`);
	await expect(page.getByTestId('grant-row')).toContainText('Ganzer LAB hub: Stand der Sicherung ansehen');
	await expect(page.getByTestId('grant-row')).toContainText('Zuletzt benutzt: nie');
	await pictures('backup-clients', 'Einstellungen → Sicherung ohne Dokumentenmodul: Abschnitt „Verbundene KI-Clients“ unten');

	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
	await page.goto('/settings/backup');
	await expect(page.getByRole('heading', { name: 'Sicherung' }).first()).toBeVisible();
	await expect(page.getByTestId('grants')).toHaveCount(0);

	await page.goto('/dms/tokens');
	await expect(page.getByTestId('grant-row')).toContainText('Claude Code');
	await pictures('token-clients', 'Verwaltung → API-Tokens: Abschnitt „Verbundene KI-Clients“ unten');

	await page.getByRole('button', { name: 'Token Claude Code widerrufen' }).click();
	await expect(page.getByTestId('grant-revoke-dialog')).toContainText('„Claude Code“ verliert den Zugriff sofort');
	await page.getByTestId('grant-revoke-dialog').getByRole('button', { name: 'Widerrufen' }).click();
	await expect(page.getByTestId('grants-empty')).toHaveText('Noch kein KI-Client verbunden.');
});

// A tenant owner can revoke a webhook client's access even without the DMS or backup pages.
test('a tenant owner without the document module can revoke webhook access', async ({ page, context, browser }) => {
	await bootstrap(page, context);
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toHaveCount(0);
	const session = await (await page.request.get('/api/v1/auth/session')).json();
	const invitation = await page.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role: 'owner' }
	});
	const { token } = await invitation.json();
	const other = await browser.newContext({ locale: 'de-DE' });
	try {
		const owner = await other.newPage();
		await addVirtualAuthenticator(other, owner);
		await owner.goto(`/invite/${token}`);
		await owner.getByLabel('Kennung').fill('tenant-owner');
		await owner.getByLabel('Anzeigename').fill('Mara Muster');
		await owner.getByRole('button', { name: 'Passkey anlegen' }).click();
		await expect(owner).toHaveURL(/\/dashboard$/);
		let active = true;
		await owner.route('**/api/v1/auth/oauth/grants', (route) => route.fulfill({ json: { items: active ? [{
			id: REQUEST, client_name: 'Belegassistent', tenant_id: session.memberships[0].tenant_id, tenant_name: 'Hauptmandant',
			scopes: ['tenant.webhook.manage'], created_at: '2026-12-29T10:00:00Z', last_used_at: null
		}] : [] } }));
		await owner.route(`**/api/v1/auth/oauth/grants/${REQUEST}`, async (route) => {
			expect(route.request().method()).toBe('DELETE');
			active = false;
			await route.fulfill({ status: 204 });
		});

		await owner.goto('/settings/devices');
		await expect(owner.getByTestId('grant-row')).toContainText('Dienste verbinden und Verbindungen löschen');
		await owner.getByRole('button', { name: 'Token Belegassistent widerrufen' }).click();
		await owner.getByTestId('grant-revoke-dialog').getByRole('button', { name: 'Widerrufen' }).click();
		await expect(owner.getByTestId('grants-empty')).toBeVisible();
	} finally {
		await other.close();
	}
});

// Card 825D5F5B: only what fits the company, changing access is never preselected, single rights can be withdrawn.

/** A company of the same person with the invoice module only. */
async function invoiceCompany(page: Page): Promise<{ id: string; setInvoice: (enabled: boolean) => Promise<void> }> {
	const headers = { 'X-CSRF-Token': (await (await page.request.get('/api/v1/auth/session')).json()).csrf_token as string };
	const { id } = await (await page.request.post('/api/v1/tenants', { headers, data: { name: 'Birkenhof GmbH' } })).json();
	const setInvoice = async (enabled: boolean) => {
		expect((await page.request.put(`/api/v1/tenants/${id}/modules/invoice`, { headers, data: { enabled } })).status()).toBe(200);
	};
	await setInvoice(true);
	return { id, setInvoice };
}

test('consent offers only the access of the chosen company and follows a change of the company', async ({ page, context }) => {
	await bootstrap(page, context);
	const { id: birkenhof } = await invoiceCompany(page);
	const posted: string[] = [];
	page.on('request', (r) => {
		if (r.url().includes('/decision')) posted.push(r.postData() ?? '');
	});
	await page.goto(`/oauth-consent?request=${MOCK_OPEN_REQUEST}`);
	const company = page.getByTestId('oauth-tenant');
	await expect(company.locator('option:checked')).toHaveText('Meine Firma');
	await expect(page.getByTestId('oauth-scope-dms.read')).toBeChecked();
	await expect(page.locator('[data-testid^="oauth-scope-invoice."]')).toHaveCount(0);

	await company.selectOption(birkenhof);
	await expect(page.locator('[data-testid^="oauth-scope-dms."]')).toHaveCount(0);
	for (const read of ['customers.read', 'documents.read', 'items.read']) await expect(page.getByTestId(`oauth-scope-invoice.${read}`)).toBeChecked();
	for (const change of ['customers.write', 'documents.finalize', 'items.write']) await expect(page.getByTestId(`oauth-scope-invoice.${change}`)).not.toBeChecked();
	await page.getByTestId('oauth-scope-invoice.items.write').check();

	// a company without a fitting module: explained, nothing to send
	await company.selectOption({ label: 'Zweite Firma' });
	await expect(page.locator('[data-testid^="oauth-scope-"]')).toHaveCount(0);
	await expect(page.getByTestId('oauth-no-module')).toContainText('Zweite Firma');
	await expect(page.getByTestId('oauth-allow')).toBeDisabled();
	await noSeriousA11y(page);

	// back again: the change ticked before is gone, and the docs company connects without unticking anything
	await company.selectOption(birkenhof);
	await expect(page.getByTestId('oauth-scope-invoice.items.write')).not.toBeChecked();
	await company.selectOption({ label: 'Meine Firma' });
	await page.getByTestId('oauth-allow').click();
	await expect(page).toHaveURL(/code=synthetic-code/);
	expect(JSON.parse(posted[0]).scopes).toEqual(['dms.read', 'dms.suggest']);
});

test('a module switched off while the page is open: the message names module and access, the list follows', async ({ page, context }) => {
	await bootstrap(page, context);
	const { id, setInvoice } = await invoiceCompany(page);
	await page.goto(`/oauth-consent?request=${MOCK_OPEN_REQUEST}`);
	await page.getByTestId('oauth-tenant').selectOption(id);
	await page.getByTestId('oauth-scope-invoice.documents.read').uncheck();
	await page.getByTestId('oauth-scope-invoice.customers.read').uncheck();
	await setInvoice(false);
	await page.getByTestId('oauth-allow').click();
	const alert = page.getByTestId('oauth-consent').getByTestId('error-banner');
	await expect(alert).toContainText('„invoice“');
	await expect(alert).toContainText('Artikel lesen');
	await expect(alert).toContainText('Birkenhof GmbH');
	await expect(alert).not.toContainText('Kunden lesen');
	await expect(page.getByTestId('oauth-no-module')).toBeVisible();
});

test('single rights are withdrawn in the list; withdrawing the last one ends the connection', async ({ page, context }) => {
	await bootstrap(page, context);
	const sent: unknown[] = [];
	page.on('request', (r) => {
		if (r.method() === 'PATCH') sent.push(r.postDataJSON());
	});
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await page.getByTestId('oauth-allow').click();
	await expect(page).toHaveURL(/code=synthetic-code/);
	await page.goto('/dms/tokens');
	const row = page.getByTestId('grant-row');
	const dialog = page.getByTestId('grant-edit-dialog');
	await page.getByRole('button', { name: 'Rechte ändern: Claude Code' }).click();
	await expect(dialog).toContainText('neu verbindest');
	await expect(dialog.getByRole('heading')).toHaveText('Rechte von Claude Code ändern');
	await expect(dialog.getByTestId('grant-edit-dialog-confirm')).toBeDisabled();
	await dialog.getByLabel('Dokumente lesen').uncheck();
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await noSeriousA11y(page);
	}
	await dialog.getByTestId('grant-edit-dialog-confirm').click();
	await expect(dialog).toBeHidden();
	await expect(row).not.toContainText('Dokumente lesen');
	await expect(row).toContainText('Änderungen an Dokumenten vorschlagen');
	expect(sent).toEqual([{ withdraw_scopes: ['dms.read'] }]);

	await page.getByTestId('grant-edit').click();
	await dialog.getByLabel('Änderungen an Dokumenten vorschlagen').uncheck();
	await expect(dialog.getByTestId('grant-edit-last')).toContainText('Verbindung');
	await dialog.getByRole('button', { name: 'Widerrufen' }).click();
	await expect(page.getByTestId('grants-empty')).toBeVisible();
});

test('a failed withdrawal keeps the dialog and the rights', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await page.getByTestId('oauth-allow').click();
	await expect(page).toHaveURL(/code=synthetic-code/);
	await page.goto('/dms/tokens');
	await page.route('**/api/v1/auth/oauth/grants/*', (route) => route.fulfill({ status: 500, contentType: 'application/problem+json', body: '{"code":"internal_error"}' }));
	await page.getByTestId('grant-edit').click();
	const dialog = page.getByTestId('grant-edit-dialog');
	await dialog.getByLabel('Dokumente lesen').uncheck();
	await dialog.getByTestId('grant-edit-dialog-confirm').click();
	await expect(dialog.getByRole('alert')).toBeVisible();
	await expect(dialog.getByLabel('Dokumente lesen')).not.toBeChecked();
	await dialog.getByTestId('grant-edit-dialog-cancel').click();
	await expect(page.getByTestId('grant-row')).toContainText('Dokumente lesen');
});

test('the token form starts over in the new company: no access of the old one stays chosen', async ({ page, context }) => {
	await bootstrap(page, context);
	const { id } = await invoiceCompany(page);
	await page.goto('/dms/tokens');
	await page.getByTestId('token-scope').selectOption('bridge');
	const headers = { 'X-CSRF-Token': (await (await page.request.get('/api/v1/auth/session')).json()).csrf_token as string };
	await page.getByTestId('tenant-switch').selectOption(id);
	// the page belongs to the document module: without it there is no form at all
	await expect(page.getByTestId('module-disabled')).toBeVisible();
	await expect(page.getByTestId('token-form')).toHaveCount(0);
	expect((await page.request.put(`/api/v1/tenants/${id}/modules/dms`, { headers, data: { enabled: true } })).status()).toBe(200);
	await page.reload();
	await expect(page.getByTestId('token-scope')).toHaveValue('upload');
	await expect(page.getByTestId('token-hint')).toContainText('Birkenhof GmbH');
});
