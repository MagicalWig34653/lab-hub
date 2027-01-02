import { mkdirSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Browser, Page } from '@playwright/test';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 093FA4B6 against the REAL backend: the operator adds a person without a company, she founds her own and later invites
// him with his account. Runs on a fresh database: E2E_SPEC=e2e/users.spec.ts scripts/e2e-dms-ocr-failure.sh. Synthetic people only.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_USERS, 'E2E_SETUP_TOKEN/E2E_USERS not set: needs a fresh backend with SETUP_TOKEN');

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	for (const [suffix, width, height] of [['handy', 390, 844], ['rechner', 1280, 900]] as const) {
		for (const mode of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height });
			await page.emulateMedia({ colorScheme: mode });
			await page.waitForTimeout(400);
			await page.screenshot({ path: `${shotDir}/${name}-${suffix}-${mode}.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

const row = (page: Page, name: string) => page.getByTestId('user-row').filter({ hasText: name });

async function openLink(browser: Browser, link: string, handle: string) {
	const context = await browser.newContext({ locale: 'de-DE' });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto(link);
	await page.getByLabel('Kennung').fill(handle);
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	return page;
}

test('the operator adds Paula, she founds her own company and invites him with his account', async ({ page: lino, browser }) => {
	test.setTimeout(180_000);
	await addVirtualAuthenticator(lino.context(), lino);
	await lino.goto('/setup');
	await lino.getByLabel('Setup-Token').fill(setupToken!);
	await lino.getByLabel('Kennung').fill('robin');
	await lino.getByLabel('Anzeigename').fill('Robin Muster');
	await lino.getByLabel('Name der Firma').fill('Tischlerei Ahorn');
	await lino.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(lino).toHaveURL(/\/dashboard$/);

	// 1. A person without a company.
	await lino.goto('/settings/users');
	await lino.getByTestId('users-add').click();
	await lino.getByTestId('users-name').fill('Paula Muster');
	// The first answer gets lost after the server has added her: the second try finds the same account.
	let lost = 0;
	await lino.route('**/api/v1/operator/users', async (route) => {
		if (route.request().method() !== 'POST' || lost++) return route.fallback();
		expect((await route.fetch()).status()).toBe(201);
		await route.abort('connectionreset');
	});
	await lino.getByTestId('users-create').click();
	await expect(lino.getByTestId('error-banner')).toContainText('Ob Paula Muster angelegt wurde, ist unklar.');
	await expect(row(lino, 'Paula Muster')).toHaveCount(1);
	await shot(lino, '1a-antwort-verloren');
	await lino.getByTestId('users-create').click();
	await expect(lino.getByTestId('invite-result')).toBeVisible();
	await expect(row(lino, 'Paula Muster')).toHaveCount(1);
	await expect(row(lino, 'Paula Muster').getByTestId('user-state')).toHaveText('Link noch offen');
	await shot(lino, '1-betreiber-fuegt-paula-hinzu');
	const paula = await openLink(browser, await lino.getByTestId('invite-link').innerText(), 'paula');
	await expect(paula.getByTestId('dashboard-heading')).toHaveText('Willkommen, Paula Muster');
	await shot(paula, '2-paula-ohne-firma');

	// 2. Her own company: she is its only owner, the operator sees a number and nothing else.
	await paula.getByTestId('found-name').fill('Muster Werkstatt');
	await paula.getByTestId('found-create').click();
	await expect(paula.getByTestId('company-arrived')).toContainText('gehört nur dir');
	await expect(paula.getByTestId('tenant-name')).toHaveText('Muster Werkstatt');
	await shot(paula, '3-paulas-eigene-firma');
	await paula.goto('/settings/members');
	await expect(paula.getByTestId('member-list').getByRole('listitem')).toHaveCount(1);
	await lino.reload();
	await expect(row(lino, 'Paula Muster')).toContainText('1 Firma');
	await expect(lino.getByText('Muster Werkstatt')).toHaveCount(0);
	await lino.goto('/settings/companies');
	await expect(lino.getByTestId('company-item')).toHaveCount(1);
	await expect(lino.getByText('Muster Werkstatt')).toHaveCount(0);

	// 3. She invites him with his account. An unknown handle gets the same answer.
	await paula.getByTestId('invite-person').fill('niemand');
	await paula.getByTestId('invite-create').click();
	await expect(paula.getByTestId('invite-result')).toContainText('Einladung für niemand');
	await paula.getByTestId('invite-person').fill('robin');
	await paula.getByTestId('invite-create').click();
	await expect(paula.getByTestId('invite-result')).toContainText('Einladung für robin');
	await expect(paula.getByTestId('open-invitation')).toHaveCount(2);
	await shot(paula, '4-paula-laedt-ihn-ein');
	await lino.goto('/dashboard');
	await expect(lino.getByTestId('my-invitation')).toContainText('Muster Werkstatt möchte dich aufnehmen');
	await shot(lino, '5-er-sieht-die-einladung');
	await lino.getByTestId('invitation-accept').click();
	await expect(lino.getByTestId('company-arrived')).toContainText('Du gehörst jetzt zu Muster Werkstatt');
	await expect(lino.getByTestId('tenant-switch').locator('option:checked')).toHaveText('Muster Werkstatt');
	await shot(lino, '6-er-gehoert-dazu');

	// 4. He leaves and comes back with the same account, this time through the link.
	await lino.goto('/settings/companies');
	await lino.getByTestId('company-item').filter({ hasText: 'Muster Werkstatt' }).getByTestId('company-leave').click();
	await lino.getByTestId('company-leave-dialog-confirm').click();
	await expect(lino.getByTestId('company-left')).toBeVisible();
	await paula.getByTestId('invite-create').click();
	await expect(paula.getByTestId('invite-result')).toContainText('Einladungslink');
	await lino.goto(await paula.getByTestId('invite-link').innerText());
	await lino.getByTestId('invite-join-submit').click();
	await expect(lino).toHaveURL(/\/dashboard$/);
	await expect(lino.getByTestId('tenant-switch').locator('option:checked')).toHaveText('Muster Werkstatt');

	// 5. The last owner stays: as a member of her company he reads its name in the reason.
	await lino.goto('/settings/users');
	await row(lino, 'Paula Muster').getByTestId('user-actions').click();
	await lino.getByTestId('user-actions-block').click();
	await lino.getByTestId('user-dialog-confirm').click();
	await expect(lino.getByTestId('user-dialog-error')).toContainText('der letzte Inhaber von Muster Werkstatt');
	await expect(lino.getByTestId('user-dialog-error')).toContainText('Das kann nur diese Person selbst unter „Mitglieder“ ändern.');
	await shot(lino, '7-letzter-inhaber-bleibt');
	await lino.getByTestId('user-dialog-cancel').click();

	// 6. A new sign-in link ends her session; she gets in with it and sees in her account what happened.
	await row(lino, 'Paula Muster').getByTestId('user-actions').click();
	await lino.getByTestId('user-actions-link').click();
	await lino.getByTestId('user-dialog-confirm').click();
	const again = await lino.getByTestId('invite-link').innerText();
	await expect(row(lino, 'Paula Muster').getByTestId('user-state')).toHaveText(/^abgemeldet, zuletzt (heute|gestern)$/);
	await shot(lino, '7a-nach-neuem-link');
	await paula.goto('/dashboard');
	await expect(paula).toHaveURL(/\/login/);
	await paula.goto(again);
	await expect(paula.getByText('Der Link gilt für das Konto von Paula Muster.')).toBeVisible();
	const other = await browser.newContext({ locale: 'de-DE' });
	const device = await other.newPage();
	await addVirtualAuthenticator(other, device);
	await device.goto(again);
	await device.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(device).toHaveURL(/\/dashboard$/);
	await device.goto('/settings/security');
	await expect(device.getByTestId('account-events')).toContainText('Neuer Anmelde-Link erzeugt, alle Sitzungen beendet');
	await expect(device.getByTestId('passkey-list').getByRole('listitem')).toHaveCount(2);
	await shot(device, '8-paula-sieht-den-vorgang');

	// 7. Signed in again, then signed out everywhere: her row follows.
	await lino.goto('/settings/users');
	await expect(row(lino, 'Paula Muster').getByTestId('user-state')).toHaveText('gerade aktiv');
	await row(lino, 'Paula Muster').getByTestId('user-actions').click();
	await lino.getByTestId('user-actions-signOut').click();
	await lino.getByTestId('user-dialog-confirm').click();
	await expect(lino.getByTestId('users-done')).toHaveText('Paula Muster ist überall abgemeldet.');
	await expect(row(lino, 'Paula Muster').getByTestId('user-state')).toHaveText(/^abgemeldet, zuletzt (heute|gestern)$/);
	await shot(lino, '9-nach-ueberall-abmelden');
	await other.close();
	await paula.context().close();
});
