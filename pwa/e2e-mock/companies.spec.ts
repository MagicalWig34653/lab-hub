import { mkdirSync } from 'node:fs';
import AxeBuilder from '@axe-core/playwright';
import type { Browser, Page } from '@playwright/test';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 2197CF55: the operator creates a company, invites its owner and leaves it again.
const dir = process.env.SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page) {
	await addVirtualAuthenticator(page.context(), page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Muster');
	await page.getByLabel('Name der Firma').fill('Tischlerei Ahorn');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

async function join(browser: Browser, link: string, handle: string) {
	const context = await browser.newContext({ locale: 'de-DE' });
	const guest = await context.newPage();
	await addVirtualAuthenticator(context, guest);
	await guest.goto(link);
	await guest.getByLabel('Kennung').fill(handle);
	await guest.getByLabel('Anzeigename').fill('Kim Beispiel');
	await guest.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(guest).toHaveURL(/\/dashboard$/);
	return guest;
}

/** 390 px and desktop, light and dark; every state is checked for accessibility in passing. */
async function pictures(page: Page, name: string) {
	const { violations } = await new AxeBuilder({ page }).analyze();
	expect(violations.map((v) => `${v.id}: ${v.nodes.map((n) => n.target).join(', ')}`)).toEqual([]);
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [width, height] of [[1280, 900], [820, 1180], [390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode });
			await page.waitForTimeout(500);
			// as high as the page, so that the bar of the phone hides nothing
			await page.setViewportSize({ width, height: Math.max(height, await page.evaluate(() => document.documentElement.scrollHeight)) });
			await page.screenshot({ path: `${dir}/${name}-${width}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 720 });
	await page.emulateMedia({ colorScheme: 'light' });
}

const row = (page: Page, name: string) => page.getByTestId('company-item').filter({ hasText: name });

test('the operator creates a company, invites the owner and leaves it', async ({ page, browser }) => {
	// the pictures take time
	if (dir) test.setTimeout(60_000);
	await bootstrap(page);
	await page.goto('/settings/companies');
	await expect(row(page, 'Tischlerei Ahorn')).toContainText('Geöffnet');
	// The only owner is told why leaving is not offered.
	await expect(row(page, 'Tischlerei Ahorn').getByTestId('company-only-owner')).toBeVisible();
	await expect(row(page, 'Tischlerei Ahorn').getByTestId('company-leave')).toHaveCount(0);
	// Nor does a member find a button: only owners may remove someone, and the page says so.
	await expect(row(page, 'Praxis Linde').getByTestId('company-ask-owner')).toContainText('Inhaber');
	await expect(row(page, 'Praxis Linde').getByTestId('company-leave')).toHaveCount(0);
	await pictures(page, '1-companies');

	// An empty name stays on the page with a message at the field.
	await page.getByTestId('company-name').fill('   ');
	await page.getByTestId('company-create').click();
	await expect(page.locator('#company-name-error')).toContainText('höchstens 80 Zeichen');
	await expect(page.getByTestId('company-name')).toHaveAttribute('aria-invalid', 'true');
	await pictures(page, '8-name-missing');

	await page.getByTestId('company-name').fill('  Gärtnerei Birke ');
	await page.getByTestId('company-create').click();
	await expect(page.getByTestId('company-created')).toContainText('Gärtnerei Birke ist angelegt');
	await expect(page.getByTestId('company-invite-owner')).toBeInViewport();
	await expect(row(page, 'Gärtnerei Birke')).toContainText('Geöffnet');
	await expect(page.getByTestId('tenant-switch').locator('option:checked')).toHaveText('Gärtnerei Birke');
	await pictures(page, '2-created');

	await page.getByTestId('company-invite-owner').click();
	await expect(page).toHaveURL(/\/settings\/members\?invite=owner$/);
	await expect(page.locator('#invite-role')).toHaveValue('owner');
	await page.getByTestId('invite-create').click();
	const link = await page.getByTestId('invite-link').innerText();
	await pictures(page, '3-invited');
	const guest = await join(browser, link, 'kim');
	await expect(guest.getByTestId('tenant-name')).toHaveText('Gärtnerei Birke');

	await page.goto('/settings/companies');
	await row(page, 'Gärtnerei Birke').getByTestId('company-leave').click();
	const dialog = page.getByTestId('company-leave-dialog');
	await expect(dialog).toContainText('Gärtnerei Birke');
	await pictures(page, '4-leave');
	await page.getByTestId('company-leave-dialog-cancel').click();
	await expect(row(page, 'Gärtnerei Birke')).toBeVisible();
	await row(page, 'Gärtnerei Birke').getByTestId('company-leave').click();
	await page.getByTestId('company-leave-dialog-confirm').click();
	await expect(page.getByTestId('company-left')).toContainText('Du hast Gärtnerei Birke verlassen');
	await expect(row(page, 'Gärtnerei Birke')).toHaveCount(0);
	// The company left was open: another one takes its place, nothing of the old one stays on the page.
	await expect(row(page, 'Tischlerei Ahorn')).toContainText('Geöffnet');
	await pictures(page, '5-left');

	// The new owner is no operator: sees only the own company and no form.
	await guest.goto('/settings/companies');
	await expect(guest.getByTestId('company-item')).toHaveCount(1);
	await expect(guest.getByTestId('company-create')).toHaveCount(0);
	await expect(guest.getByTestId('company-ask-operator')).toBeVisible();
	await pictures(guest, '6-owner');
	await guest.context().close();
});

test('a refused or failed action says what happened', async ({ page }) => {
	await bootstrap(page);
	await page.goto('/settings/companies');
	await page.route('**/api/v1/tenants', (route) =>
		route.request().method() === 'POST'
			? route.fulfill({ status: 503, contentType: 'application/problem+json', json: { status: 503, code: 'service_unavailable', title: 'x' } })
			: route.fallback()
	);
	await page.getByTestId('company-name').fill('Gärtnerei Birke');
	await page.getByTestId('company-create').click();
	await expect(page.getByTestId('error-banner')).toContainText('vorübergehend nicht verfügbar');
	await expect(page.getByTestId('company-name')).toHaveValue('Gärtnerei Birke');
	await pictures(page, '9-create-failed');
	await expect(page.getByTestId('company-created')).toHaveCount(0);
	await page.unroute('**/api/v1/tenants');

	// Leaving that fails: the dialog stays open, says so and can be tried again; the company is still there.
	const members = /\/api\/v1\/tenants\/[^/]+\/members(\/[^/]+)?$/;
	await page.route(members, async (route) => {
		if (route.request().method() === 'DELETE') return route.fulfill({ status: 503, contentType: 'application/problem+json', json: { status: 503, code: 'service_unavailable', title: 'x' } });
		const response = await route.fetch();
		const body = await response.json();
		await route.fulfill({ response, json: { ...body, items: [...body.items, { ...body.items[0], user_id: '00000000-0000-4000-8000-00000000abcd', role: 'owner' }] } });
	});
	await page.reload();
	await row(page, 'Tischlerei Ahorn').getByTestId('company-leave').click();
	await page.getByTestId('company-leave-dialog-confirm').click();
	const dialog = page.getByTestId('company-leave-dialog');
	await expect(dialog).toContainText('Versuch es in ein paar Minuten noch einmal.');
	await expect(page.getByTestId('company-leave-dialog-confirm')).toBeEnabled();
	await pictures(page, '10-leave-failed');
	await page.getByTestId('company-leave-dialog-cancel').click();
	await expect(row(page, 'Tischlerei Ahorn')).toBeVisible();
	await expect(page.getByTestId('company-left')).toHaveCount(0);
});

test('a new owner is told what the modules are and that there are no recovery codes yet', async ({ page, browser, request }) => {
	if (dir) test.setTimeout(60_000);
	await bootstrap(page);
	await page.goto('/settings/companies');
	await page.getByTestId('company-name').fill('Gärtnerei Birke');
	await page.getByTestId('company-create').click();
	await page.getByTestId('company-invite-owner').click();
	await page.getByTestId('invite-create').click();
	const guest = await join(browser, await page.getByTestId('invite-link').innerText(), 'kim');
	expect((await request.post('/api/__mock/recovery-codes', { data: { remaining: 0 } })).ok()).toBe(true);
	await guest.reload();
	const hint = guest.getByTestId('recovery-hint');
	await expect(hint).toContainText('Keine Recovery-Codes vorhanden');
	await expect(hint).not.toContainText(/mehr übrig|neue Codes/i);
	await pictures(guest, '11-new-owner');
	await guest.goto('/settings/modules');
	const invoicing = guest.locator('[data-module="invoice"]');
	await expect(invoicing).toContainText('Im Menü unter „Rechnungen“.');
	await expect(guest.locator('[data-module="dms"]')).toContainText('Dokumente ablegen');
	await pictures(guest, '12-modules');
	await guest.getByTestId('module-toggle-invoice').click();
	await expect(guest.getByTestId('nav-group-invoice.main')).toHaveText('Rechnungen');
	await guest.context().close();
});

test('without any company the page explains itself and the operator can still create one', async ({ page }) => {
	await bootstrap(page);
	await page.route('**/api/v1/auth/session', async (route) => {
		const response = await route.fetch();
		await route.fulfill({ response, json: { ...(await response.json()), memberships: [] } });
	});
	await page.goto('/settings/companies');
	await expect(page.getByTestId('company-empty')).toBeVisible();
	await expect(page.getByTestId('company-create')).toBeVisible();
	await pictures(page, '7-empty');
});
