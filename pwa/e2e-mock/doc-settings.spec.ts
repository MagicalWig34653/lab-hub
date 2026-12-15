import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 22D52A15 against the mock backend: document settings in the UI (the four former DMS_* variables). The operator sets limits
// and defaults for the installation (card in Settings > Modules), the owner sets retention, file size and text recognition for the
// tenant (Settings > Documents) within them; the storage limit is read-only for the tenant.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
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
}

/** Signs the operator out and registers a second person with the given role in the same tenant. */
async function becomeGuest(page: Page, context: BrowserContext, role: 'owner' | 'member' | 'accountant') {
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const invite = await context.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role }
	});
	const { token } = (await invite.json()) as { token: string };
	await page.getByTestId('logout').click();
	await page.goto(`/invite/${token}`);
	await page.getByLabel('Kennung').fill('guest');
	await page.getByLabel('Anzeigename').fill('Guest');
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

test('DoD-1 the operator sees what was taken over from the environment, changes the installation values and they stay after a reload', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	const card = page.getByTestId('installation-documents');
	await expect(card).toBeVisible();
	await expect(page.getByTestId('docop-env-imported')).toContainText('DMS_TENANT_QUOTA_BYTES');
	await expect(page.getByTestId('docop-quota')).toHaveValue('5');

	await page.getByTestId('docop-max-upload').fill('50');
	await page.getByTestId('docop-quota').fill('2');
	await page.getByTestId('docop-retention').fill('6');
	await page.getByTestId('docop-ocr').uncheck();
	await page.getByTestId('docop-save').click();
	await page.getByTestId('docop-shorter-confirm').click(); // shorter than the installation's 10 years
	await expect(page.getByTestId('docop-saved')).toBeVisible();

	await page.reload();
	await expect(page.getByTestId('docop-max-upload')).toHaveValue('50');
	await expect(page.getByTestId('docop-quota')).toHaveValue('2');
	await expect(page.getByTestId('docop-retention')).toHaveValue('6');
	await expect(page.getByTestId('docop-ocr')).not.toBeChecked();

	// an own limit for one tenant; it shows up on the tenant's page as read-only
	const tenantRow = page.getByTestId('docop-tenants').locator('li').first();
	await tenantRow.locator('input').fill('1.5');
	await tenantRow.getByRole('button').click();
	await expect(tenantRow.locator('[role="status"]')).toBeVisible();
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-quota')).toContainText('1,5 GiB');
	await expect(page.getByTestId('docset-quota').locator('input')).toHaveCount(0);
	await expect(page.getByTestId('docset-ocr-blocked')).toBeVisible();
	await expect(page.getByTestId('docset-retention')).toHaveAttribute('placeholder', '6');
});

test('DoD-1 an invalid value is shown at the field and nothing is saved', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	await page.getByTestId('docop-retention').fill('150');
	await page.getByTestId('docop-save').click();
	await expect(page.getByTestId('installation-documents').locator('[role="alert"]')).toContainText('nicht gültig');
	await expect(page.getByTestId('docop-saved')).toHaveCount(0);
});

test('DoD-1 the owner sets retention, file size and text recognition within the limits of the operator', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-quota')).toContainText('5 GiB');
	await expect(page.getByTestId('docset-max-upload')).toHaveAttribute('placeholder', '100');

	await page.getByTestId('docset-retention').fill('3');
	await page.getByTestId('docset-max-upload').fill('20');
	await page.getByTestId('docset-ocr').uncheck();
	await page.getByTestId('docset-save').click();
	await page.getByTestId('docset-shorter-confirm').click(); // 3 is shorter than the operator's 10 years
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	await page.reload();
	await expect(page.getByTestId('docset-retention')).toHaveValue('3');
	await expect(page.getByTestId('docset-max-upload')).toHaveValue('20');
	await expect(page.getByTestId('docset-ocr')).not.toBeChecked();

	// above the operator's upper limit: refused with a hint at the field
	await page.getByTestId('docset-max-upload').fill('500');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('document-settings').locator('[role="alert"]')).toContainText('Mehr als der Betreiber erlaubt');
	await expect(page.getByTestId('docset-saved')).toHaveCount(0);

	// an empty field falls back to the operator's value
	await page.getByTestId('docset-max-upload').fill('');
	await page.getByTestId('docset-retention').fill('');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	await page.reload();
	await expect(page.getByTestId('docset-retention')).toHaveValue('');
});

test('DoD-1 only the operator changes the storage limit: the API refuses it for the owner', async ({ page, context }) => {
	await bootstrap(page, context);
	await becomeGuest(page, context, 'owner');
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = session.memberships[0].tenant_id;
	const headers = { 'X-CSRF-Token': session.csrf_token };
	const quota = await context.request.put(`/api/v1/tenants/${tenant}/dms/settings`, { headers, data: { quota_bytes: 1 } });
	expect(quota.status()).toBe(422);
	expect(JSON.stringify(await quota.json())).toContain('operator_only');
	const operator = await context.request.put('/api/v1/operator/dms/settings', { headers, data: { ocr_enabled: false } });
	expect(operator.status()).toBe(403);
	const operatorTenant = await context.request.put(`/api/v1/operator/dms/settings/tenants/${tenant}`, { headers, data: { quota_bytes: 1 } });
	expect(operatorTenant.status()).toBe(403);

	await page.goto('/settings/modules');
	await expect(page.getByTestId('module-list')).toBeVisible();
	await expect(page.getByTestId('installation-documents')).toHaveCount(0);
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-save')).toBeVisible();
});

test('DoD-1 without the right there is no tab and the page says so', async ({ page, context }) => {
	await bootstrap(page, context);
	await becomeGuest(page, context, 'member');
	await page.getByTestId('nav-settings').click();
	await expect(page.getByTestId('settings-tab-profile')).toBeVisible();
	await expect(page.getByTestId('settings-tab-documents')).toHaveCount(0);
	await page.goto('/settings/documents');
	await expect(page.getByTestId('documents-forbidden')).toBeVisible();
	await expect(page.getByTestId('docset-save')).toHaveCount(0);
});

// Acceptance f-4fdf9c1a (findings 2 to 7)

type Session = { csrf_token: string; memberships: { tenant_id: string }[] };
const session = async (context: BrowserContext) => (await (await context.request.get('/api/v1/auth/session')).json()) as Session;

test('finding 2: a taken-over value that is not a round number stays exactly as it is when another field is saved', async ({ page, context }) => {
	await bootstrap(page, context);
	const s = await session(context);
	const headers = { 'X-CSRF-Token': s.csrf_token };
	const tenant = s.memberships[0].tenant_id;
	expect((await context.request.put('/api/v1/operator/dms/settings', { headers, data: { max_upload_bytes: 50_000_000, default_quota_bytes: 100_000_000, default_retention_years: 10 } })).status()).toBe(200);
	expect((await context.request.put(`/api/v1/tenants/${tenant}/dms/settings`, { headers, data: { max_upload_bytes: 49_000_000 } })).status()).toBe(200);

	await page.goto('/settings/modules');
	await expect(page.getByTestId('docop-max-upload')).toHaveValue('47.68');
	await page.getByTestId('docop-retention').fill('8');
	await page.getByTestId('docop-save').click();
	await page.getByTestId('docop-shorter-confirm').click(); // shorter than the installation's 10 years
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	const op = (await (await context.request.get('/api/v1/operator/dms/settings')).json()) as { max_upload_bytes: number; default_quota_bytes: number; default_retention_years: number };
	expect(op).toMatchObject({ max_upload_bytes: 50_000_000, default_quota_bytes: 100_000_000, default_retention_years: 8 });

	// the tenant page: the shown ceiling is never above what is allowed, and saving one field leaves the other as stored
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-max-upload')).toHaveAttribute('placeholder', '47,68');
	await page.getByTestId('docset-retention').fill('9');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	const own = (await (await context.request.get(`/api/v1/tenants/${tenant}/dms/settings`)).json()) as { own: { max_upload_bytes: number; retention_years: number } };
	expect(own.own).toMatchObject({ max_upload_bytes: 49_000_000, retention_years: 9 });
	// the ceiling shown as placeholder can be typed in
	await page.getByTestId('docset-max-upload').fill('47.68');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	await expect(page.getByTestId('document-settings').locator('[role="alert"]')).toHaveCount(0);
});

test('finding 3: saving one part does not discard what was typed into the other', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	const row = page.getByTestId('docop-tenants').locator('li').first();
	await page.getByTestId('docop-retention').fill('7');
	await row.locator('input').fill('2');
	await row.getByRole('button').click();
	await expect(row.locator('[role="status"]')).toBeVisible();
	await expect(page.getByTestId('docop-retention')).toHaveValue('7');
	// the other way round: a typed tenant limit stays when the form is saved
	await page.getByTestId('docop-quota').fill('4');
	await row.locator('input').fill('3');
	await page.getByTestId('docop-save').click();
	await page.getByTestId('docop-shorter-confirm').click(); // shorter than the installation's 10 years
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	await expect(row.locator('input')).toHaveValue('3');
	await expect(page.getByTestId('docop-retention')).toHaveValue('7');
});

test('finding 4: a shorter retention is explained and asked for before it is saved', async ({ page, context }) => {
	await bootstrap(page, context);
	const s = await session(context);
	await page.goto('/settings/documents');
	await expect(page.locator('[data-testid="document-settings"]')).toContainText('vorhandene Dokumente');
	await page.getByTestId('docset-retention').fill('3');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-shorter')).toContainText('10 Jahre');
	await expect(page.getByTestId('docset-shorter')).toContainText('vorhandenen Dokumente');
	// nothing saved yet; cancel keeps it that way
	let own = (await (await context.request.get(`/api/v1/tenants/${s.memberships[0].tenant_id}/dms/settings`)).json()) as { own: { retention_years: number | null } };
	expect(own.own.retention_years).toBeNull();
	await page.getByTestId('docset-shorter-cancel').click();
	await expect(page.getByTestId('docset-shorter')).toHaveCount(0);
	await page.getByTestId('docset-save').click();
	await page.getByTestId('docset-shorter-confirm').click();
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	own = (await (await context.request.get(`/api/v1/tenants/${s.memberships[0].tenant_id}/dms/settings`)).json()) as { own: { retention_years: number | null } };
	expect(own.own.retention_years).toBe(3);
	// a longer period needs no question
	await page.getByTestId('docset-retention').fill('12');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-shorter')).toHaveCount(0);
	await expect(page.getByTestId('docset-saved')).toBeVisible();
});

test('finding 5: an invalid limit for one tenant is reported at that tenant', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	const row = page.getByTestId('docop-tenants').locator('li').first();
	await row.locator('input').fill('0');
	await row.getByRole('button').click();
	await expect(row.locator('[role="alert"]')).toContainText('größer als 0');
	await expect(row.locator('[role="status"]')).toHaveCount(0);
	// the same for the installation fields
	await page.getByTestId('docop-max-upload').fill('0');
	await page.getByTestId('docop-save').click();
	await expect(page.getByTestId('docop-max-upload').locator('xpath=ancestor::label').locator('[role="alert"]')).toContainText('größer als 0');
});

test('finding 6: someone who may only read is told who can change the values', async ({ page, context }) => {
	await bootstrap(page, context);
	await becomeGuest(page, context, 'accountant');
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-readonly')).toContainText('Inhaber');
	await expect(page.getByTestId('docset-save')).toHaveCount(0);
	await expect(page.getByTestId('docset-retention')).toBeDisabled();
});

test('finding 7: loading is shown and a load error offers a retry, on the operator card and on the tenant page', async ({ page, context }) => {
	await bootstrap(page, context);
	// operator card: slow answer shows the loading text, then an error with a retry that works
	let fail = true;
	await page.route('**/api/v1/operator/dms/settings', async (route) => {
		if (route.request().method() !== 'GET') return route.continue();
		if (fail) return route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ type: 'about:blank', title: 'Fehler', status: 500, code: 'internal' }) });
		return route.continue();
	});
	await page.goto('/settings/modules');
	await expect(page.getByTestId('docop-retry')).toBeVisible();
	await expect(page.getByTestId('installation-documents').getByTestId('error-banner')).toBeVisible();
	fail = false;
	await page.getByTestId('docop-retry').click();
	await expect(page.getByTestId('docop-save')).toBeVisible();
	await expect(page.getByTestId('docop-retry')).toHaveCount(0);

	let failTenant = true;
	await page.route('**/api/v1/tenants/*/dms/settings', async (route) => {
		if (route.request().method() !== 'GET') return route.continue();
		if (failTenant) return route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ type: 'about:blank', title: 'Fehler', status: 500, code: 'internal' }) });
		return route.continue();
	});
	await page.goto('/settings/documents');
	await expect(page.getByTestId('document-settings-retry')).toBeVisible();
	failTenant = false;
	await page.getByTestId('document-settings-retry').click();
	await expect(page.getByTestId('docset-save')).toBeVisible();
});

test('finding 7: the operator card says that it is loading', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.route('**/api/v1/operator/dms/settings', async (route) => {
		if (route.request().method() !== 'GET') return route.continue();
		await new Promise((resolve) => setTimeout(resolve, 1200));
		return route.continue();
	});
	await page.goto('/settings/modules');
	await expect(page.getByTestId('docop-loading')).toBeVisible();
	await expect(page.getByTestId('docop-save')).toBeVisible();
	await expect(page.getByTestId('docop-loading')).toHaveCount(0);
});

test('operator: a shorter default retention is explained and asked for, only when it gets shorter', async ({ page, context }) => {
	await bootstrap(page, context);
	const s = await session(context);
	const op = async () => ((await (await context.request.get('/api/v1/operator/dms/settings')).json()) as { default_retention_years: number | null }).default_retention_years;
	await page.goto('/settings/modules');
	// longer than the installation's 10 years: no question
	await page.getByTestId('docop-retention').fill('12');
	await page.getByTestId('docop-save').click();
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	await expect(page.getByTestId('docop-shorter')).toHaveCount(0);
	expect(await op()).toBe(12);
	// saving without a change to the retention: no question
	await page.getByTestId('docop-max-upload').fill('60');
	await page.getByTestId('docop-save').click();
	await expect(page.getByTestId('docop-shorter')).toHaveCount(0);
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	// shorter: the consequence is named, nothing is saved yet, the form is locked while asked
	await page.getByTestId('docop-retention').fill('5');
	await page.getByTestId('docop-save').click();
	const box = page.getByTestId('docop-shorter');
	await expect(box).toContainText('12 Jahre');
	await expect(box).toContainText('aller Mandanten');
	await expect(box).toContainText('endgültig löschen');
	await expect(page.getByTestId('docop-retention')).toBeDisabled();
	expect(await op()).toBe(12);
	await page.getByTestId('docop-shorter-cancel').click();
	await expect(box).toHaveCount(0);
	await expect(page.getByTestId('docop-retention')).toBeEnabled();
	await expect(page.getByTestId('docop-retention')).toHaveValue('5');
	expect(await op()).toBe(12);
	// confirmed: saved
	await page.getByTestId('docop-save').click();
	await page.getByTestId('docop-shorter-confirm').click();
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	expect(await op()).toBe(5);
	// emptying the field falls back to the program default 10, which is longer than 5: no question
	await page.getByTestId('docop-retention').fill('');
	await page.getByTestId('docop-save').click();
	await expect(page.getByTestId('docop-shorter')).toHaveCount(0);
	await expect(page.getByTestId('docop-saved')).toBeVisible();
	expect(await op()).toBeNull();
	void s;
});

test('tenant: while the shorter-retention question is open the fields are locked, so the saved value is the asked one', async ({ page, context }) => {
	await bootstrap(page, context);
	const s = await session(context);
	await page.goto('/settings/documents');
	await page.getByTestId('docset-retention').fill('3');
	await page.getByTestId('docset-save').click();
	await expect(page.getByTestId('docset-shorter')).toBeVisible();
	await expect(page.getByTestId('docset-retention')).toBeDisabled();
	await expect(page.getByTestId('docset-max-upload')).toBeDisabled();
	await page.getByTestId('docset-shorter-confirm').click();
	await expect(page.getByTestId('docset-saved')).toBeVisible();
	const own = (await (await context.request.get(`/api/v1/tenants/${s.memberships[0].tenant_id}/dms/settings`)).json()) as { own: { retention_years: number | null } };
	expect(own.own.retention_years).toBe(3);
});

test('numbers: the ceiling reads the same in the field and in the hint (47,68)', async ({ page, context }) => {
	await bootstrap(page, context);
	const headers = { 'X-CSRF-Token': (await session(context)).csrf_token };
	expect((await context.request.put('/api/v1/operator/dms/settings', { headers, data: { max_upload_bytes: 50_000_000 } })).status()).toBe(200);
	await page.goto('/settings/documents');
	await expect(page.getByTestId('docset-max-upload')).toHaveAttribute('placeholder', '47,68');
	await expect(page.getByTestId('document-settings')).toContainText('47,68 MiB');
});
