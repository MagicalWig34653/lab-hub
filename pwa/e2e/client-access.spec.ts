import { createHash, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { clientAccessPicture } from './client-access-pictures';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

const setupToken = process.env.E2E_SETUP_TOKEN;

test.skip(process.env.E2E_SPEC !== 'e2e/client-access.spec.ts' || !setupToken, 'Needs a fresh hub database');

// Card 825D5F5B against the real hub: the client registers, signs in and calls tools the way T3 Code does (loopback callback, no scope named).
test('T3 Code connects to a company without invoices and later loses the right to read documents', async ({ context, page, request }) => {
	test.setTimeout(120_000);
	const callbacks: URLSearchParams[] = [];
	const client = createServer((incoming, response) => {
		const url = new URL(incoming.url ?? '/', 'http://127.0.0.1');
		if (url.pathname === '/callback') callbacks.push(url.searchParams);
		response.writeHead(200, { 'content-type': 'text/html' }).end('<p>T3 Code</p>');
	});
	client.listen(0, '127.0.0.1');
	await once(client, 'listening');
	const redirect = `http://127.0.0.1:${(client.address() as AddressInfo).port}/callback`;

	try {
		await addVirtualAuthenticator(context, page);
		await page.goto('/setup');
		await page.getByLabel('Setup-Token').fill(setupToken!);
		await page.getByLabel('Kennung').fill('root');
		await page.getByLabel('Anzeigename').fill('Mara Muster');
		await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
		await expect(page).toHaveURL(/\/dashboard$/);

		const origin = new URL(page.url()).origin;
		const session = await (await context.request.get('/api/v1/auth/session')).json();
		const headers = { 'X-CSRF-Token': session.csrf_token as string };
		const docsCompany = session.memberships[0].tenant_id as string;
		const setModule = async (tenant: string, module: string, enabled: boolean) =>
			expect((await context.request.put(`/api/v1/tenants/${tenant}/modules/${module}`, { headers, data: { enabled } })).status()).toBe(200);
		const create = async (name: string) => (await (await context.request.post('/api/v1/tenants', { headers, data: { name } })).json()).id as string;
		const invoiceCompany = await create('Birkenhof GmbH');
		const emptyCompany = await create('Leerstand GmbH');
		await setModule(docsCompany, 'dms', true);
		await setModule(invoiceCompany, 'invoice', true);

		const registration = await request.post('/oauth/register', { data: { client_name: 'T3 Code', redirect_uris: [redirect], token_endpoint_auth_method: 'none' } });
		expect(registration.status()).toBe(201);
		const clientID = (await registration.json()).client_id as string;
		const verifier = randomBytes(32).toString('base64url');
		const authorize = `/oauth/authorize?${new URLSearchParams({
			response_type: 'code', client_id: clientID, redirect_uri: redirect, state: 'st-1', resource: `${origin}/mcp`,
			code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256'
		})}`;
		const token = async (fields: Record<string, string>) => {
			const response = await request.post('/oauth/token', { form: { client_id: clientID, ...fields } });
			return { status: response.status(), body: await response.json() };
		};
		const rpc = async (access: string, method: string, params: Record<string, unknown> = {}) => {
			const response = await request.post('/mcp', { headers: { Authorization: `Bearer ${access}` }, data: { jsonrpc: '2.0', id: 1, method, params } });
			return { status: response.status(), result: response.ok() ? (await response.json()).result : null };
		};
		const tools = async (access: string) => ((await rpc(access, 'tools/list')).result.tools as { name: string }[]).map((t) => t.name).sort();

		// 1. Connecting: only what the chosen company has, changes never ticked in advance.
		await page.goto(authorize);
		const company = page.getByTestId('oauth-tenant');
		const invoiceScopes = page.locator('[data-testid^="oauth-scope-invoice."]');
		await expect(page.getByTestId('oauth-lead')).toContainText('T3 Code');
		await company.selectOption(docsCompany);
		await expect(page.getByTestId('oauth-scope-dms.read')).toBeChecked();
		await expect(invoiceScopes).toHaveCount(0);
		await clientAccessPicture(page, '1-firma-nur-docs', 'KI-Client verbinden: Firma nur mit docs', 'Unter „Für eine Firma“ stehen keine Rechnungs- und Kundenrechte.', page.getByTestId('oauth-reach-tenant'));

		await company.selectOption(invoiceCompany);
		await expect(page.getByTestId('oauth-scope-invoice.customers.read')).toBeChecked();
		for (const change of ['customers.write', 'documents.write', 'documents.finalize', 'payments.write']) {
			await expect(page.getByTestId(`oauth-scope-invoice.${change}`)).not.toBeChecked();
		}
		await expect(page.getByTestId('oauth-scope-dms.read')).toHaveCount(0);
		await clientAccessPicture(page, '2-firma-mit-rechnungen', 'KI-Client verbinden: Firma mit Rechnungen', 'Lesen ist angehakt, alles was sofort etwas ändert nicht.', page.getByTestId('oauth-reach-tenant'));

		// the module goes off while the page is open: the hub refuses and the page says what and why
		for (const box of await page.getByTestId('oauth-reach-tenant').getByRole('checkbox').all()) await box.uncheck();
		await page.getByTestId('oauth-scope-invoice.customers.read').check();
		await setModule(invoiceCompany, 'invoice', false);
		await page.getByTestId('oauth-allow').click();
		await expect(page.getByTestId('oauth-consent').getByTestId('error-banner')).toContainText('Kunden lesen');
		await expect(page.getByTestId('oauth-consent').getByTestId('error-banner')).toContainText('„invoice“');
		await clientAccessPicture(page, '3-modul-inzwischen-aus', 'Modul wurde währenddessen ausgeschaltet', 'Die rote Meldung nennt Firma, Modul und Recht.', page.getByTestId('error-banner'));

		// a client that asks for documents only finds nothing in a company without modules
		await page.goto(`${authorize}&scope=dms.read+dms.suggest`);
		await company.selectOption(emptyCompany);
		await expect(page.getByTestId('oauth-no-module')).toContainText('Leerstand GmbH');
		await clientAccessPicture(page, '4-firma-ohne-modul', 'Firma ohne passendes Modul', 'Statt eines Fehlers steht dort, was zu tun ist.', page.getByTestId('oauth-no-module'));

		await page.goto(authorize);
		await company.selectOption(docsCompany);
		await page.getByTestId('oauth-allow').click();
		await expect.poll(() => callbacks.length).toBe(1);
		const connected = await token({ grant_type: 'authorization_code', code: callbacks[0].get('code')!, redirect_uri: redirect, code_verifier: verifier, resource: `${origin}/mcp` });
		expect(connected.status).toBe(200);
		expect(connected.body.scope).toBe('dms.read dms.suggest');
		const access = connected.body.access_token as string;
		expect((await rpc(access, 'tools/call', { name: 'dms_search', arguments: {} })).result.isError).toBe(false);

		// 2. Taking the right to read documents away: the same token loses it at once, a renewed one does not get it back.
		await page.goto('/dms/tokens');
		await expect(page.getByTestId('grant-row')).toContainText('Dokumente lesen');
		await clientAccessPicture(page, '5-liste-vorher', 'Verbundene KI-Clients: vorher', 'Unten beim Client „T3 Code“ gibt es jetzt „Rechte ändern“ neben „Widerrufen“.', page.getByTestId('grant-row'));
		await page.getByRole('button', { name: 'Rechte ändern: T3 Code' }).click();
		const dialog = page.getByTestId('grant-edit-dialog');
		await dialog.getByLabel('Dokumente lesen').uncheck();
		await clientAccessPicture(page, '6-recht-entziehen', 'Einzelnes Recht entziehen', 'Haken bei „Dokumente lesen“ ist weg, „Rechte entziehen“ bestätigt.', dialog.getByTestId('grant-scope-dms.read').locator('..'));
		await dialog.getByRole('button', { name: 'Rechte entziehen' }).click();
		await expect(page.getByTestId('grant-row')).not.toContainText('Dokumente lesen');
		await clientAccessPicture(page, '7-liste-nachher', 'Verbundene KI-Clients: nachher', 'Bei „T3 Code“ steht „Dokumente lesen“ nicht mehr, das andere Recht bleibt.', page.getByTestId('grant-row'));

		const refused = await rpc(access, 'tools/call', { name: 'dms_search', arguments: {} });
		expect(refused.result.structuredContent.error.code).toBe('insufficient_scope');
		expect(await tools(access)).toEqual(['dms_suggest', 'dms_suggest_many']);
		const renewed = await token({ grant_type: 'refresh_token', refresh_token: connected.body.refresh_token });
		expect(renewed.body.scope).toBe('dms.suggest');
		expect(await tools(renewed.body.access_token)).toEqual(['dms_suggest', 'dms_suggest_many']);

		// 3. Taking the last right away ends the connection.
		await page.getByTestId('grant-edit').click();
		await dialog.getByLabel('Änderungen an Dokumenten vorschlagen').uncheck();
		await expect(dialog.getByTestId('grant-edit-last')).toBeVisible();
		await page.waitForTimeout(1000); // the button still shows the tick of the change before
		await clientAccessPicture(page, '8-letztes-recht', 'Letztes Recht abwählen', 'Der Dialog sagt, dass die Verbindung endet; der Knopf heißt „Widerrufen“.', dialog.getByTestId('grant-edit-last'));
		await dialog.getByRole('button', { name: 'Widerrufen' }).click();
		await expect(page.getByTestId('grants-empty')).toBeVisible();
		expect((await rpc(renewed.body.access_token, 'ping')).status).toBe(401);
	} finally {
		client.close();
	}
});
