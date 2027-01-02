import { mkdirSync } from 'node:fs';
import AxeBuilder from '@axe-core/playwright';
import type { Browser, Page } from '@playwright/test';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 093FA4B6: the operator manages accounts, people found their own company or are invited with their account.
const dir = process.env.SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	if (dir) test.setTimeout(150_000);
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page) {
	await addVirtualAuthenticator(page.context(), page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('robin');
	await page.getByLabel('Anzeigename').fill('Robin Muster');
	await page.getByLabel('Name der Firma').fill('Tischlerei Ahorn');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

/** 390 px, tablet and desktop, light and dark; every state is checked for accessibility in passing. */
async function pictures(page: Page, name: string) {
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		// transitions of colours would be measured half way
		await page.waitForTimeout(350);
		const { violations } = await new AxeBuilder({ page }).analyze();
		expect(violations.map((v) => `${mode} ${v.id}: ${v.nodes.map((n) => n.target).join(', ')}`)).toEqual([]);
		if (!dir) continue;
		mkdirSync(dir, { recursive: true });
		for (const [width, height] of [[1280, 900], [820, 1180], [390, 844]] as const) {
			await page.setViewportSize({ width, height });
			await page.waitForTimeout(300);
			await page.screenshot({ path: `${dir}/${name}-${width}-${mode}.png`, animations: 'disabled' });
		}
		await page.setViewportSize({ width: 1280, height: 720 });
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

const row = (page: Page, name: string) => page.getByTestId('user-row').filter({ hasText: name });

async function act(page: Page, name: string, action: string) {
	await row(page, name).getByTestId('user-actions').click();
	await page.getByTestId(`user-actions-${action}`).click();
}

async function add(page: Page, name: string, mayCreate = true) {
	await page.goto('/settings/users');
	await page.getByTestId('users-add').click();
	await page.getByTestId('users-name').fill(name);
	if (!mayCreate) await page.getByTestId('users-may-create').uncheck();
	await page.getByTestId('users-create').click();
	await expect(page.getByTestId('invite-result')).toContainText(`Link für ${name}`);
	return page.getByTestId('invite-link').innerText();
}

async function signIn(browser: Browser, link: string, handle: string) {
	const context = await browser.newContext({ locale: 'de-DE' });
	const guest = await context.newPage();
	await addVirtualAuthenticator(context, guest);
	await guest.goto(link);
	await expect(guest.getByRole('heading', { level: 1 })).toContainText('Willkommen');
	await guest.getByLabel('Kennung').fill(handle);
	await guest.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(guest).toHaveURL(/\/dashboard$/);
	return guest;
}

test('a person without a company founds her own and is invited into another one with her account', async ({ page, browser }) => {
	await bootstrap(page);
	await page.goto('/settings/users');
	await expect(page.getByTestId('users-only-you')).toBeVisible();
	await page.getByTestId('users-add').click();
	await page.getByTestId('users-create').click();
	await expect(page.locator('#user-name-error')).toBeVisible();
	await expect(page.getByTestId('users-name')).toBeFocused();
	await pictures(page, '01-nutzer-hinzufuegen');

	const link = await add(page, 'Paula Muster');
	await expect(row(page, 'Paula Muster')).toContainText('noch keine Kennung');
	await expect(row(page, 'Paula Muster')).toContainText('Keine Firma');
	await expect(row(page, 'Paula Muster').getByTestId('user-state')).toHaveText('Link noch offen');
	await pictures(page, '02-nutzer-link');

	const paula = await signIn(browser, link, 'paula');
	await expect(paula.getByTestId('dashboard-heading')).toHaveText('Willkommen, Paula Muster');
	await expect(paula.getByTestId('invitations-empty')).toContainText('paula');
	await expect(paula.getByTestId('settings-tab-users')).toHaveCount(0);

	// Invited with the handle: waits on the start page; declining asks nobody and tells nobody.
	await page.goto('/settings/members');
	await page.getByTestId('invite-person').fill('paula');
	await page.getByTestId('invite-create').click();
	await expect(page.getByTestId('invite-result')).toContainText('Einladung für paula');
	await expect(page.getByTestId('open-invitation')).toContainText('paula');
	await pictures(page, '03-mitglieder-einladen');
	await paula.reload();
	await expect(paula.getByTestId('my-invitation')).toContainText('Tischlerei Ahorn möchte dich aufnehmen. Deine Rolle: Mitglied.');
	await pictures(paula, '04-start-ohne-firma');
	await paula.getByTestId('invitation-decline').click();
	await expect(paula.getByTestId('invitation-declined')).toContainText('Tischlerei Ahorn');
	await expect(paula.getByTestId('my-invitation')).toHaveCount(0);

	// Her own company.
	await paula.getByTestId('found-create').click();
	await expect(paula.locator('#found-name-error')).toBeVisible();
	await paula.getByTestId('found-name').fill('Muster Werkstatt');
	await paula.getByTestId('found-create').click();
	await expect(paula.getByTestId('company-arrived')).toContainText('Muster Werkstatt ist angelegt und gehört nur dir');
	await expect(paula.getByTestId('tenant-name')).toHaveText('Muster Werkstatt');
	await expect(paula.getByTestId('company-start')).toHaveCount(0);

	// Once more, now with a company, and accepted.
	await page.getByTestId('invite-person').fill('paula');
	await page.getByTestId('invite-create').click();
	await expect(page.getByTestId('open-invitation')).toHaveCount(1);
	await paula.reload();
	await expect(paula.getByTestId('found-company')).toHaveCount(0);
	await paula.getByTestId('invitation-accept').click();
	await expect(paula.getByTestId('company-arrived')).toContainText('Du gehörst jetzt zu Tischlerei Ahorn');
	await expect(paula.getByTestId('tenant-switch').locator('option:checked')).toHaveText('Tischlerei Ahorn');

	// Leaves on her own and comes back with the link and the same account.
	await paula.goto('/settings/companies');
	await paula.getByTestId('company-item').filter({ hasText: 'Tischlerei Ahorn' }).getByTestId('company-leave').click();
	await paula.getByTestId('company-leave-dialog-confirm').click();
	await expect(paula.getByTestId('company-left')).toBeVisible();
	await page.reload();
	await page.getByTestId('invite-create').click();
	const back = await page.getByTestId('invite-link').innerText();
	// Signed out, the link offers the existing account too: sign in, and it leads back.
	await paula.getByTestId('logout').click();
	await expect(paula).toHaveURL(/\/login/);
	await paula.goto(back);
	await expect(paula.getByLabel('Kennung')).toBeVisible();
	await paula.getByTestId('invite-login').click();
	await paula.getByTestId('login-passkey').click();
	await expect(paula.getByTestId('invite-join')).toContainText('Paula Muster (paula)');
	await pictures(paula, '05-link-angemeldet');
	await paula.getByTestId('invite-join-submit').click();
	await expect(paula).toHaveURL(/\/dashboard$/);
	await expect(paula.getByTestId('tenant-switch').locator('option:checked')).toHaveText('Tischlerei Ahorn');
	await page.goto('/settings/users');
	await expect(row(page, 'Paula Muster')).toContainText('2 Firmen');
	await paula.context().close();
});

test('every action on an account says what it does before and what it did afterwards', async ({ page, browser }) => {
	test.setTimeout(60_000); // several accounts and sessions: 18 s on a CI runner, the default limit is 20 s
	await bootstrap(page);
	const jonas = await signIn(browser, await add(page, 'Jonas Beispiel', false), 'jonas');
	await expect(jonas.getByTestId('found-company')).toContainText('bitte den Betreiber');
	await expect(jonas.getByTestId('found-create')).toHaveCount(0);
	await add(page, 'Mira Probe');
	const dialog = page.getByTestId('user-dialog');
	const confirm = page.getByTestId('user-dialog-confirm');
	const done = page.getByTestId('users-done');

	// The own account offers only the name.
	await row(page, 'Robin Muster').getByTestId('user-actions').click();
	await expect(page.getByRole('menuitem')).toHaveText(['Name ändern']);
	await page.keyboard.press('Escape');
	await expect(page.getByRole('menu')).toHaveCount(0);
	await expect(row(page, 'Robin Muster').getByTestId('user-actions')).toBeFocused();

	await row(page, 'Jonas Beispiel').getByTestId('user-actions').click();
	await expect(page.getByRole('menuitem')).toHaveText(['Name ändern', 'Neuen Anmelde-Link erzeugen', 'Überall abmelden', 'Eigene Firma erlauben', 'Zum Betreiber machen', 'Sperren', 'Konto löschen …']);
	await page.keyboard.press('ArrowDown');
	await expect(page.getByRole('menuitem', { name: 'Neuen Anmelde-Link' })).toBeFocused();
	await pictures(page, '06-aktionen');
	await page.keyboard.press('Escape');

	await act(page, 'Jonas Beispiel', 'company');
	await expect(done).toHaveText('Jonas Beispiel darf jetzt eine eigene Firma anlegen.');

	await act(page, 'Jonas Beispiel', 'rename');
	await page.getByTestId('users-new-name').fill('Jonas Neu');
	await confirm.click();
	await expect(done).toHaveText('Der Name ist jetzt Jonas Neu.');

	await act(page, 'Jonas Neu', 'grant');
	await expect(dialog).toContainText('auch dich sperren oder löschen');
	await expect(dialog).toContainText('sieht ein Betreiber nicht');
	await pictures(page, '07-betreiber-fragen');
	await confirm.click();
	await expect(done).toHaveText('Jonas Neu ist jetzt Betreiber.');
	await expect(row(page, 'Jonas Neu').getByTestId('user-state')).toContainText('Betreiber');
	await act(page, 'Jonas Neu', 'revoke');
	await expect(dialog).toContainText('keine Nutzer mehr verwalten');
	await confirm.click();
	await expect(done).toHaveText('Jonas Neu ist kein Betreiber mehr.');

	await act(page, 'Jonas Neu', 'signOut');
	await expect(dialog).toContainText('enden sofort');
	await confirm.click();
	await expect(done).toHaveText('Jonas Neu ist überall abgemeldet.');
	await expect(row(page, 'Jonas Neu').getByTestId('user-state')).toHaveText('abgemeldet, zuletzt heute');
	await pictures(page, '14-nach-abmelden');
	await jonas.goto('/dashboard');
	await expect(jonas).toHaveURL(/\/login/);

	await act(page, 'Jonas Neu', 'link');
	await expect(dialog).toContainText('sieht den Vorgang im eigenen Konto');
	await confirm.click();
	await expect(page.getByTestId('invite-result')).toContainText('Link für Jonas Neu');
	await expect(row(page, 'Jonas Neu').getByTestId('user-state')).toHaveText('abgemeldet, zuletzt heute');
	await pictures(page, '15-nach-neuem-link');
	await jonas.goto(await page.getByTestId('invite-link').innerText());
	await expect(jonas.getByRole('heading', { level: 1 })).toHaveText('Neuen Passkey anlegen');
	await expect(jonas.getByLabel('Kennung')).toHaveCount(0);
	await jonas.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(jonas).toHaveURL(/\/dashboard$/);
	await jonas.goto('/settings/security');
	await expect(jonas.getByTestId('account-events')).toContainText('Neuer Anmelde-Link erzeugt, alle Sitzungen beendet');
	await pictures(jonas, '08-eigenes-konto');

	await act(page, 'Jonas Neu', 'block');
	await expect(dialog).toContainText('wird sofort überall abgemeldet');
	await expect(dialog).toContainText('bleiben erhalten');
	await pictures(page, '09-sperren-fragen');
	// Cancelling changes nothing.
	await page.getByTestId('user-dialog-cancel').click();
	await expect(row(page, 'Jonas Neu').getByTestId('user-state')).not.toHaveText('Gesperrt');
	await act(page, 'Jonas Neu', 'block');
	await confirm.click();
	await expect(done).toHaveText('Jonas Neu ist gesperrt.');
	await expect(row(page, 'Jonas Neu').getByTestId('user-state')).toHaveText('Gesperrt');
	await jonas.goto('/dashboard');
	await expect(jonas).toHaveURL(/\/login/);
	await pictures(page, '10-nutzerliste');
	await act(page, 'Jonas Neu', 'unblock');
	await expect(done).toHaveText('Jonas Neu kann sich wieder anmelden.');

	// A link not used yet: a new one replaces it.
	await act(page, 'Mira Probe', 'link');
	await expect(dialog).toContainText('Der bisherige Link gilt dann nicht mehr.');
	await confirm.click();
	await expect(page.getByTestId('invite-result')).toContainText('Link für Mira Probe');

	await act(page, 'Jonas Neu', 'delete');
	await expect(dialog).toContainText('Zurücknehmen lässt sich das nicht');
	await expect(dialog).toContainText('Die Kennung wird nicht neu vergeben');
	await pictures(page, '11-loeschen-fragen');
	await confirm.click();
	await expect(done).toHaveText('Das Konto von Jonas Neu ist gelöscht.');
	await expect(row(page, 'Jonas Neu')).toHaveCount(0);
	await jonas.context().close();
});

test('refusals and failures name their reason', async ({ page, browser }) => {
	await bootstrap(page);
	const link = await add(page, 'Paula Muster');

	// The link is for somebody else than the person signed in here.
	await page.goto(link);
	await expect(page.getByText('Dieser Link ist für Paula Muster. Du bist gerade als Robin Muster angemeldet.')).toBeVisible();
	await expect(page.getByRole('heading', { level: 1 })).toHaveText('Link für Paula Muster');
	await pictures(page, '12-link-fremdes-konto');

	const paula = await signIn(browser, link, 'paula');
	await paula.getByTestId('found-name').fill('Muster Werkstatt');
	await paula.getByTestId('found-create').click();
	await expect(paula.getByTestId('company-arrived')).toBeVisible();

	await page.goto('/settings/users');
	await act(page, 'Paula Muster', 'block');
	// A red button keeps its warning colour under the pointer (card 6B529634).
	const confirm = page.getByTestId('user-dialog-confirm');
	const colour = () => confirm.evaluate((el) => getComputedStyle(el).color);
	for (const mode of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: mode });
		await page.mouse.move(0, 0);
		await page.waitForTimeout(400);
		const resting = await colour();
		await confirm.hover();
		await page.waitForTimeout(400);
		expect.soft(await colour(), `hover, ${mode}`).toBe(resting);
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await confirm.click();
	await expect(page.getByTestId('user-dialog-error')).toContainText('letzte Inhaber einer Firma');
	await expect(page.getByTestId('user-dialog-error')).toContainText('Das kann nur diese Person selbst unter „Mitglieder“ ändern. Hat sie ihr Gerät verloren, nutze „Überall abmelden“ oder einen neuen Anmelde-Link.');
	await pictures(page, '13-letzter-inhaber');
	await page.getByTestId('user-dialog-cancel').click();

	// Used once: the link says so and leads on.
	await page.goto(link);
	await expect(page.getByRole('alert').first()).toBeVisible();
	await expect(page.getByRole('link', { name: 'Zur Startseite' })).toBeVisible();

	// Withdrawing closes the invitation and its link.
	await page.goto('/settings/members');
	await page.getByTestId('invite-person').fill('tippfehler');
	await page.getByTestId('invite-create').click();
	const typo = await page.getByTestId('invite-link').innerText();
	await page.getByTestId('invitation-withdraw').click();
	await expect(page.getByTestId('invitation-withdrawn')).toBeVisible();
	await expect(page.getByTestId('open-invitation')).toHaveCount(0);
	await expect(page.getByTestId('invite-result')).toHaveCount(0);
	await paula.goto(typo);
	await expect(paula.getByRole('alert').first()).toBeVisible();

	// The list cannot be loaded: a sentence and a way to try again.
	await page.route('**/api/v1/operator/users', (route) => route.fulfill({ status: 503, json: { type: 'about:blank', title: 'x', status: 503, code: 'unavailable' } }));
	await page.goto('/settings/users');
	await expect(page.getByTestId('users-load-error')).toContainText('konnten nicht geladen werden');
	await page.unroute('**/api/v1/operator/users');
	await page.getByTestId('users-load-error-retry').click();
	await expect(page.getByTestId('user-list')).toBeVisible();
	// The server sends whole seconds: two equal changes in the same one are two lines, not a broken page.
	const twice = { action: 'user.renamed', at: '2027-01-01T10:00:00Z' };
	await paula.route('**/api/v1/me/account-events', (route) => route.fulfill({ json: { items: [twice, twice] } }));
	await paula.goto('/settings/security');
	await expect(paula.getByTestId('account-events').getByRole('listitem')).toHaveCount(2);
	await paula.goto('/settings/users');
	await expect(paula.getByTestId('users-forbidden')).toBeVisible();
	await paula.context().close();
});

test('an answer that gets lost while adding never adds the person twice', async ({ page }) => {
	await bootstrap(page);
	await page.goto('/settings/users');
	let lost = 0;
	await page.route('**/api/v1/operator/users', async (route) => {
		if (route.request().method() !== 'POST' || lost++) return route.fallback();
		await route.fetch(); // the server adds the person, only the answer does not arrive
		await route.abort('connectionreset');
	});
	await page.getByTestId('users-add').click();
	await page.getByTestId('users-name').fill('Paula Muster');
	await page.getByTestId('users-create').click();
	const form = page.getByTestId('users-form');
	await expect(form.getByTestId('error-banner')).toContainText('Ob Paula Muster angelegt wurde, ist unklar.');
	await expect(form.getByTestId('error-banner')).toContainText('noch einmal auf „Link erzeugen“');
	await expect(row(page, 'Paula Muster')).toHaveCount(1);
	await pictures(page, '16-antwort-verloren');

	await page.getByTestId('users-create').click();
	await expect(page.getByTestId('invite-result')).toContainText('Link für Paula Muster');
	await expect(row(page, 'Paula Muster')).toHaveCount(1);
	await expect(form).toHaveCount(0);
	await pictures(page, '17-zweiter-versuch');

	// The next person is somebody new, even with the same name.
	await add(page, 'Paula Muster');
	await expect(row(page, 'Paula Muster')).toHaveCount(2);
});

test('with doubled letters on a phone the button stays inside its card', async ({ page }) => {
	await bootstrap(page);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.goto('/settings/users');
	await page.addStyleTag({ content: 'html { font-size: 200% !important; }' });
	const inside = await page.getByTestId('users-add').evaluate((b) => b.getBoundingClientRect().right <= b.closest('[data-slot="card"]')!.getBoundingClientRect().right);
	expect(inside).toBe(true);
});
