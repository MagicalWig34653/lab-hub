import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';
import { confirmInBrowser, exchange, pkce, shot } from './device-login-flow';

// WP-AB1 against the real backend (own fresh database, like the DMS run): `npm run test:e2e:devices`.
// AK-AB1-1 system browser + one-time code with PKCE -> device token; AK-AB1-3 second or intercepted code fails;
// AK-AB1-2 binding to module and tenant, list and revoke in the PWA; AK-AB1-4 the docs token reaches no invoice route.
const setupToken = process.env.E2E_SETUP_TOKEN;
const screenshots = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || process.env.E2E_DEVICES !== '1', 'E2E_DEVICES=1 and E2E_SETUP_TOKEN with a fresh backend needed');

test('AK-AB1 app sign-in with PKCE, module and tenant binding, list and revoke', async ({ browser, playwright, baseURL }) => {
	test.setTimeout(90_000);
	const context = await browser.newContext();
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('owner');
	await page.getByLabel('Anzeigename').fill('Owner Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.getByTestId('nav-settings').click();
	await page.getByTestId('settings-tab-modules').click();
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-group-dms.documents')).toBeVisible();

	// The app has its own HTTP client: no cookies, no session.
	const app = await playwright.request.newContext({ baseURL });

	// AK-AB1-3: an intercepted code without the verifier fails, and the code is spent afterwards.
	const stolen = pkce();
	const stolenCode = await confirmInBrowser(page, stolen.challenge);
	const attacker = await exchange(app, stolenCode, pkce().verifier);
	expect(attacker.status()).toBe(400);
	expect((await attacker.json()).code).toBe('invalid_grant');
	expect((await exchange(app, stolenCode, stolen.verifier)).status()).toBe(400);

	// AK-AB1-1: system browser, one-time code with PKCE -> device token.
	const p = pkce();
	const code = await confirmInBrowser(page, p.challenge, screenshots);
	const issued = await exchange(app, code, p.verifier);
	expect(issued.status()).toBe(201);
	const device = (await issued.json()) as { token: string; module: string; tenant_id: string; id: string };
	expect(device.token).toMatch(/^lhd_/);
	expect(device.module).toBe('dms');
	// AK-AB1-3: the second use of the same code fails.
	const replay = await exchange(app, code, p.verifier);
	expect(replay.status()).toBe(400);
	expect((await replay.json()).code).toBe('invalid_grant');

	// AK-AB1-2/-4: the token opens docs routes of its tenant, no invoice route, no core route.
	const bearer = { Authorization: `Bearer ${device.token}` };
	expect((await app.get(`/api/v1/tenants/${device.tenant_id}/dms/documents`, { headers: bearer })).status()).toBe(200);
	expect((await app.get(`/api/v1/tenants/${device.tenant_id}/invoice/documents`, { headers: bearer })).status()).toBe(401);
	expect((await app.get('/api/v1/tenants', { headers: bearer })).status()).toBe(401);
	const current = await app.get('/api/v1/auth/device-tokens/current', { headers: bearer });
	expect(current.status()).toBe(200);
	expect((await current.json()).tenant_id).toBe(device.tenant_id);

	// AK-AB1-2: list in the PWA, revoke takes effect immediately.
	await page.goto('/settings/devices');
	const item = page.getByTestId('device-item');
	await expect(item).toHaveCount(1);
	await expect(item).toContainText('iPhone Beispiel');
	await expect(item).toContainText('App docs');
	await shot(page, screenshots, 'devices');
	await item.getByTestId('device-revoke').click();
	await item.getByTestId('device-revoke').click();
	await expect(page.getByTestId('device-empty')).toBeVisible();
	expect((await app.get(`/api/v1/tenants/${device.tenant_id}/dms/documents`, { headers: bearer })).status()).toBe(401);

	await app.dispose();
	await context.close();
});
