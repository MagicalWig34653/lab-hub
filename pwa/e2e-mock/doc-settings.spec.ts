import { expect, test, type BrowserContext, type Page } from '@playwright/test';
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
async function becomeGuest(page: Page, context: BrowserContext, role: 'owner' | 'member') {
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
