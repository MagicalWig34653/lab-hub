import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-ST5 against the mock backend: operator module switch (AK-ST5-3) and the API version notice (AK-ST5-2).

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
}

test('AK-ST5-3 the operator switches a module off for the installation, after a confirmation, and on again', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	// Cancel keeps the module.
	await page.getByTestId('installation-toggle-dms').click();
	await page.getByTestId('installation-confirm-cancel').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();

	await page.getByTestId('installation-toggle-dms').click();
	await page.getByTestId('installation-confirm-confirm').click();
	await expect(page.getByTestId('nav-dms')).toHaveCount(0);
	await expect(page.getByTestId('module-toggle-dms')).toBeDisabled();
	await page.reload();
	await expect(page.getByTestId('installation-toggle-dms')).toHaveAttribute('aria-pressed', 'false');

	await page.getByTestId('installation-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeVisible();
});

test('AK-ST5-3 without the operator flag there is no installation switch and the API refuses', async ({ page, context }) => {
	await bootstrap(page, context);
	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const invite = await context.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role: 'owner' }
	});
	const { token } = (await invite.json()) as { token: string };

	await page.getByTestId('logout').click();
	await page.goto(`/invite/${token}`);
	await page.getByLabel('Kennung').fill('guest');
	await page.getByLabel('Anzeigename').fill('Guest');
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);

	await page.goto('/settings/modules');
	await expect(page.getByTestId('module-list')).toBeVisible();
	await expect(page.getByTestId('installation-modules')).toHaveCount(0);
	const guest = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string };
	const refused = await context.request.put('/api/v1/modules/dms', { headers: { 'X-CSRF-Token': guest.csrf_token }, data: { enabled: false } });
	expect(refused.status()).toBe(403);
});

test('AK-ST5-2 a server with another API version shows a notice with a reload button', async ({ page }) => {
	await page.route('**/api/v1/auth/setup', (route) => route.fulfill({ json: { needed: false } }));
	await page.goto('/login');
	await expect(page.getByTestId('login-passkey')).toBeVisible();
	await expect(page.getByTestId('update-notice')).toHaveCount(0);
	await page.route('**/api/version', (route) => route.fulfill({ json: { server: '9.0.0', api: '2', schema: null } }));
	await page.reload();
	await expect(page.getByTestId('update-notice')).toBeVisible();
	await expect(page.getByTestId('update-notice').getByRole('button', { name: 'Neu laden' })).toBeVisible();
});
