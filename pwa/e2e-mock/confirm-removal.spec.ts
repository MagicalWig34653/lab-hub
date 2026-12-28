import { mkdirSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card B2: removing a member or a passkey asks first, naming who or what and the consequence.
const dir = process.env.SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page) {
	const authenticator = await addVirtualAuthenticator(page.context(), page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	return authenticator;
}

/** Holds the next DELETE until the returned function is called with what should happen to it. */
async function holdDelete(page: Page) {
	let settle!: (outcome: 'fail' | 'done-but-fail') => void;
	const outcome = new Promise<'fail' | 'done-but-fail'>((resolve) => (settle = resolve));
	await page.route('**/api/v1/**', async (route) => {
		if (route.request().method() !== 'DELETE') return route.fallback();
		if ((await outcome) === 'done-but-fail') await route.fetch();
		await route.fulfill({
			status: 500,
			contentType: 'application/problem+json',
			json: { status: 500, code: 'internal_error', title: 'Internal error' }
		});
	});
	return settle;
}

/** While the removal runs there is no way out of the dialog that would look like a cancel. */
async function expectLocked(page: Page, testid: string) {
	await expect(page.getByTestId(`${testid}-confirm`)).toBeDisabled();
	await expect(page.getByTestId(`${testid}-cancel`)).toBeDisabled();
	// Chromium lets a second Escape through even when the first one was cancelled.
	await page.keyboard.press('Escape');
	await page.keyboard.press('Escape');
	await page.keyboard.press('Escape');
	await expect(page.getByTestId(testid)).toBeVisible();
}

async function pictures(page: Page, name: string) {
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [width, height] of [[1280, 800], [390, 844]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode });
			await page.waitForTimeout(600);
			await page.screenshot({ path: `${dir}/${name}-${width}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 720 });
}

test('removing a member asks first; cancel keeps them, confirm removes them', async ({ page, browser }) => {
	await bootstrap(page);
	const session = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const invite = await page.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role: 'member' }
	});
	const { token } = (await invite.json()) as { token: string };
	const other = await browser.newContext({ locale: 'de-DE' });
	const guest = await other.newPage();
	await addVirtualAuthenticator(other, guest);
	await guest.goto(`/invite/${token}`);
	await guest.getByLabel('Kennung').fill('guest');
	await guest.getByLabel('Anzeigename').fill('Erika Muster');
	await guest.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(guest).toHaveURL(/\/dashboard$/);
	await other.close();

	await page.goto('/settings/members');
	const list = page.getByTestId('member-list');
	await expect(list.locator('li')).toHaveCount(2);
	const open = list.getByRole('button', { name: 'Erika Muster entfernen' });
	const dialog = page.getByTestId('member-remove-dialog');

	await open.click();
	await expect(dialog).toBeVisible();
	await expect(dialog).toContainText('Erika Muster');
	await expect(dialog).toContainText('Hauptmandant');
	await expect(dialog).toContainText('neue Einladung');
	await pictures(page, 'member');
	await page.getByTestId('member-remove-dialog-cancel').click();
	await expect(dialog).toBeHidden();
	await page.reload();
	await expect(list.locator('li')).toHaveCount(2);

	await open.click();
	const settle = await holdDelete(page);
	await page.getByTestId('member-remove-dialog-confirm').click();
	await expectLocked(page, 'member-remove-dialog');
	await pictures(page, 'member-busy');
	settle('fail');
	const failure = page.getByTestId('member-remove-dialog-error');
	await expect(failure).toContainText('Erika Muster wurde nicht entfernt.');
	await expect(failure).toContainText('noch einmal');
	await expect(failure).not.toContainText('Serverfehler');
	await expect(page.getByTestId('member-remove-dialog-cancel')).toBeEnabled();
	await pictures(page, 'member-error');

	await page.unroute('**/api/v1/**');
	await page.getByTestId('member-remove-dialog-confirm').click();
	await expect(dialog).toBeHidden();
	await expect(list.locator('li')).toHaveCount(1);
	await expect(list).not.toContainText('Erika Muster');
});

test('removing a passkey asks first; cancel keeps it, confirm removes it', async ({ page }) => {
	await bootstrap(page);
	await page.goto('/settings/security');
	const list = page.getByTestId('passkey-list');
	await page.getByLabel('Name des neuen Passkeys').fill('Zweitgerät');
	await page.getByTestId('passkey-add').click();
	await expect(list.locator('li')).toHaveCount(2);
	const open = list.getByRole('button', { name: 'Passkey Zweitgerät entfernen' });
	const dialog = page.getByTestId('passkey-remove-dialog');

	await open.click();
	await expect(dialog).toBeVisible();
	await expect(dialog).toContainText('Zweitgerät');
	await expect(dialog).toContainText('nicht rückgängig');
	await pictures(page, 'passkey');
	await page.keyboard.press('Escape');
	await expect(dialog).toBeHidden();
	await page.reload();
	await expect(list.locator('li')).toHaveCount(2);

	await open.click();
	const settle = await holdDelete(page);
	await page.getByTestId('passkey-remove-dialog-confirm').click();
	await expectLocked(page, 'passkey-remove-dialog');
	await pictures(page, 'passkey-busy');
	settle('fail');
	const failure = page.getByTestId('passkey-remove-dialog-error');
	await expect(failure).toContainText('Passkey „Zweitgerät“ wurde nicht entfernt.');
	await expect(failure).not.toContainText('Serverfehler');
	await pictures(page, 'passkey-error');

	// The server removed it but the answer got lost: the list decides, no false "not removed".
	await page.unroute('**/api/v1/**');
	const lose = await holdDelete(page);
	await page.getByTestId('passkey-remove-dialog-confirm').click();
	lose('done-but-fail');
	await expect(dialog).toBeHidden();
	await expect(list.locator('li')).toHaveCount(1);
});
