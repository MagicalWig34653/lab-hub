import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { appLoginUrl, confirmInBrowser, exchange, pkce } from '../e2e/device-login-flow';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-AB1 against the mock backend (runs in CI): /app-login and Settings › Apps and devices. The full chain with the real
// backend (module routes, revoke on the server) is e2e/device-login.spec.ts. Synthetic data only.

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
}

async function expectNoSeriousA11y(page: Page) {
	// Buttons fade between light and dark (transition-all); axe must not sample the colours half way.
	await page.addStyleTag({ content: '*, *::before, *::after { transition: none !important; }' });
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('AK-AB1 app sign-in: confirm, exchange once, list and revoke', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await page.goto('/settings/devices');
	await expect(page.getByTestId('device-empty')).toBeVisible();

	const p = pkce();
	const code = await confirmInBrowser(page, p.challenge);
	const issued = await exchange(request, code, p.verifier);
	expect(issued.status()).toBe(201);
	expect((await exchange(request, code, p.verifier)).status()).toBe(400);

	await page.goto('/settings/devices');
	const item = page.getByTestId('device-item');
	await expect(item).toHaveCount(1);
	await expect(item).toContainText('iPhone Beispiel');
	await expect(item).toContainText('App docs · Mandant Hauptmandant');
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await expectNoSeriousA11y(page);
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await item.getByTestId('device-revoke').click();
	await expect(item.getByTestId('device-revoke')).toHaveText('Ja, abmelden');
	await item.getByTestId('device-revoke').click();
	await expect(page.getByTestId('device-empty')).toBeVisible();
});

test('AK-AB1 app sign-in: the tenant is chosen by the user, cancel and broken links send nothing', async ({ page, context }) => {
	await bootstrap(page, context);
	const posted: string[] = [];
	page.on('request', (r) => {
		if (r.url().includes('/api/v1/auth/device-codes')) posted.push(r.postData() ?? '');
	});

	// Broken link from the app: no form, no request.
	await page.goto('/app-login?module=dms&code_challenge=short');
	await expect(page.getByTestId('app-login-invalid')).toBeVisible();
	await expect(page.getByTestId('app-login-allow')).toHaveCount(0);

	// Cancel: no code is issued.
	await page.goto(appLoginUrl(pkce().challenge));
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await expectNoSeriousA11y(page);
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.getByTestId('app-login-deny').click();
	await expect(page.getByTestId('app-login-denied')).toBeVisible();

	// Module not enabled in the second tenant: the hub refuses, the page shows the error and stays.
	await page.goto(appLoginUrl(pkce().challenge));
	await page.getByTestId('app-login-tenant').selectOption({ label: 'Zweitmandant' });
	await page.getByTestId('app-login-allow').click();
	await expect(page.getByTestId('error-banner')).toContainText('nicht aktiviert');
	expect(posted).toHaveLength(1);
	expect(JSON.parse(posted[0]).tenant_id).not.toBe('');
});
