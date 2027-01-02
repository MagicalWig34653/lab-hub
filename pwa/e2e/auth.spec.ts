import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// AK-F1-2 against the real backend: setup token -> first user, invitation -> passkey -> dashboard, passkey login.
// Needs a fresh database: the bootstrap window closes after the first user.
const setupToken = process.env.E2E_SETUP_TOKEN;

test.skip(!setupToken, 'E2E_SETUP_TOKEN not set: real-backend E2E needs a fresh backend started with SETUP_TOKEN');

test('AK-F1-2 bootstrap, invitation -> passkey -> dashboard, passkey login', async ({ browser }) => {
	test.setTimeout(90_000);
	// 1. Operator: bootstrap with the setup token.
	const ownerContext = await browser.newContext();
	const owner = await ownerContext.newPage();
	await addVirtualAuthenticator(ownerContext, owner);
	await owner.goto('/setup');
	await owner.getByLabel('Setup-Token').fill(setupToken!);
	await owner.getByLabel('Kennung').fill('owner');
	await owner.getByLabel('Anzeigename').fill('Owner Test');
	await owner.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(owner).toHaveURL(/\/dashboard$/);
	await expect(owner.getByTestId('tenant-name').or(owner.getByTestId('tenant-switch'))).toBeVisible();
	// AK-ST6-1/2: product name and module names as the real backend lists them.
	await expect(owner).toHaveTitle(/· LAB hub$/);
	await owner.getByTestId('nav-settings').click();
	await owner.getByTestId('settings-tab-modules').click();
	await expect(owner.locator('li[data-module=dms] div.font-medium')).toHaveText('docs');
	await expect(owner.locator('li[data-module=invoice] div.font-medium')).toHaveText('invoice');
	await owner.getByTestId('module-toggle-dms').click();
	await expect(owner.getByTestId('nav-group-dms.documents')).toHaveText('docs');

	// 2. Owner creates an invitation through the API (the invitation UI follows with WP-F2).
	const session = (await (await ownerContext.request.get('/api/v1/auth/session')).json()) as {
		csrf_token: string;
		memberships: { tenant_id: string }[];
	};
	const created = await ownerContext.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: {}
	});
	expect(created.status()).toBe(201);
	const invitation = (await created.json()) as { token: string };

	// 3. Invited user in a fresh browser context: invitation -> passkey -> dashboard.
	const guestContext = await browser.newContext();
	const guest = await guestContext.newPage();
	await addVirtualAuthenticator(guestContext, guest);
	await guest.goto(`/invite/${invitation.token}`);
	await guest.getByLabel('Kennung').fill('guest');
	await guest.getByLabel('Anzeigename').fill('Guest Test');
	await guest.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(guest).toHaveURL(/\/dashboard$/);
	await expect(guest.getByTestId('dashboard-heading')).toContainText('Guest Test');

	// 4. Sign out and back in with the passkey.
	await guest.getByTestId('logout').click();
	await expect(guest).toHaveURL(/\/login$/);
	await guest.getByTestId('login-passkey').click();
	await expect(guest).toHaveURL(/\/dashboard$/);

	// AK-ST5-3 against the real backend: the module switch of the installation is for the operator only.
	await guest.goto('/settings/modules');
	await expect(guest.getByTestId('installation-modules')).toHaveCount(0);
	const guestSession = (await (await guestContext.request.get('/api/v1/auth/session')).json()) as { csrf_token: string };
	const refused = await guestContext.request.put('/api/v1/modules/dms', {
		headers: { 'X-CSRF-Token': guestSession.csrf_token },
		data: { enabled: false }
	});
	expect(refused.status()).toBe(403);
	await owner.goto('/settings/modules');
	await owner.getByTestId('installation-toggle-dms').click();
	await owner.getByTestId('installation-confirm-confirm').click();
	await expect(owner.getByTestId('installation-toggle-dms')).toHaveAttribute('aria-pressed', 'false');
	await expect(owner.getByTestId('module-toggle-dms')).toBeDisabled();
	await owner.getByTestId('installation-toggle-dms').click();
	await expect(owner.getByTestId('installation-toggle-dms')).toHaveAttribute('aria-pressed', 'true');
	// AK-ST5-2: the real backend speaks the API this build expects.
	await expect(owner.getByTestId('update-notice')).toHaveCount(0);

	// Pictures of WP-ST5 (real PWA, real backend, synthetic names), only with E2E_SCREENSHOT_DIR. The server error and the
	// other API version are provoked by intercepting that one request; everything else is the real answer.
	const shots = process.env.E2E_SCREENSHOT_DIR;
	if (shots) {
		for (const [width, suffix] of [[1280, ''], [390, '-handy']] as const) {
			for (const mode of ['light', 'dark'] as const) {
				await owner.setViewportSize({ width, height: width === 390 ? 844 : 900 });
				await owner.emulateMedia({ colorScheme: mode });
				const shot = async (name: string) => {
					await owner.mouse.move(0, 0);
					await owner.screenshot({ path: `${shots}/${name}${suffix}-${mode}.png`, animations: 'disabled', fullPage: name === 'module' });
				};
				await owner.goto('/settings/modules');
				await expect(owner.getByTestId('installation-toggle-invoice')).toBeVisible();
				await shot('module');
				await owner.getByTestId('installation-toggle-dms').click();
				await shot('abschalten');
				await owner.getByTestId('installation-confirm-cancel').click();
				await owner.route('**/api/v1/modules/invoice', (route) =>
					route.fulfill({ status: 500, contentType: 'application/problem+json', json: { code: 'internal_error', request_id: 'beispiel-4711' } })
				);
				await owner.getByTestId('installation-toggle-invoice').click();
				await owner.getByTestId('installation-confirm-confirm').click();
				await expect(owner.getByTestId('error-banner')).toContainText('beispiel-4711');
				await owner.getByTestId('error-banner').scrollIntoViewIfNeeded();
				await shot('fehler');
				await owner.unroute('**/api/v1/modules/invoice');
				await owner.route('**/api/version', (route) => route.fulfill({ json: { server: '9.0.0', api: '2', schema: null } }));
				await owner.goto('/dashboard');
				await expect(owner.getByTestId('update-notice')).toBeVisible();
				await shot('api-stand');
				await owner.unroute('**/api/version');
			}
		}
	}

	// 5. The invitation cannot be used twice, and the page says so at once.
	const again = await guestContext.newPage();
	await again.goto(`/invite/${invitation.token}`);
	await expect(again.getByTestId('form-error')).toBeVisible();
	await expect(again.getByLabel('Kennung')).toHaveCount(0);

	// 6. An open invitation stops working once its creator is removed from the tenant.
	const tenant = session.memberships[0].tenant_id;
	const invite = async (from: typeof ownerContext, role: string) => {
		const own = (await (await from.request.get('/api/v1/auth/session')).json()) as { csrf_token: string };
		const response = await from.request.post(`/api/v1/tenants/${tenant}/invitations`, {
			headers: { 'X-CSRF-Token': own.csrf_token },
			data: { role }
		});
		expect(response.status()).toBe(201);
		return ((await response.json()) as { token: string }).token;
	};
	const register = async (token: string, handle: string, name: string) => {
		const context = await browser.newContext();
		const page = await context.newPage();
		await addVirtualAuthenticator(context, page);
		await page.goto(`/invite/${token}`);
		await page.getByLabel('Kennung').fill(handle);
		await page.getByLabel('Anzeigename').fill(name);
		await page.getByRole('button', { name: 'Passkey anlegen' }).click();
		return { context, page };
	};
	const second = await register(await invite(ownerContext, 'owner'), 'second', 'Second Owner');
	await expect(second.page).toHaveURL(/\/dashboard$/);
	const openToken = await invite(second.context, 'owner');
	// Pictures of the invitation page on phone, tablet and desktop, light and dark, only with E2E_SCREENSHOT_DIR.
	const pictures = async (page: typeof owner, name: string) => {
		if (!shots) return;
		for (const [width, height, suffix] of [[1280, 800, ''], [820, 1180, '-tablet'], [390, 844, '-handy']] as const) {
			for (const mode of ['light', 'dark'] as const) {
				await page.setViewportSize({ width, height });
				await page.emulateMedia({ colorScheme: mode });
				await page.mouse.move(0, 0);
				await page.screenshot({ path: `${shots}/${name}${suffix}-${mode}.png`, animations: 'disabled' });
			}
		}
	};
	// Opened while the invitation is still good, sent after its creator is gone: the server decides.
	const lateContext = await browser.newContext({ locale: 'de-DE' });
	const late = await lateContext.newPage();
	await addVirtualAuthenticator(lateContext, late);
	await late.goto(`${new URL(owner.url()).origin}/invite/${openToken}`);
	await expect(late.getByRole('button', { name: 'Passkey anlegen' })).toBeVisible();
	await pictures(late, 'einladung-leer');
	// Card B2: the owner removes the member in the settings and is asked first.
	await owner.goto('/settings/members');
	const members = owner.getByTestId('member-list');
	await members.getByRole('button', { name: 'Second Owner entfernen' }).click();
	const dialog = owner.getByTestId('member-remove-dialog');
	await expect(dialog).toContainText('Second Owner');
	if (shots) {
		for (const [width, height] of [[1280, 800], [390, 844]] as const) {
			for (const mode of ['light', 'dark'] as const) {
				await owner.setViewportSize({ width, height });
				await owner.emulateMedia({ colorScheme: mode });
				await owner.screenshot({ path: `${shots}/member-remove-${width}-${mode}.png`, animations: 'disabled' });
			}
		}
		await owner.setViewportSize({ width: 1280, height: 720 });
	}
	await owner.getByTestId('member-remove-dialog-cancel').click();
	await expect(members.locator(`li[data-handle="second"]`)).toBeVisible();
	await members.getByRole('button', { name: 'Second Owner entfernen' }).click();
	await owner.getByTestId('member-remove-dialog-confirm').click();
	await expect(members.locator(`li[data-handle="second"]`)).toHaveCount(0);
	await late.getByLabel('Kennung').fill('late');
	await late.getByLabel('Anzeigename').fill('Late Guest');
	await late.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(late.getByTestId('form-error').or(late.getByTestId('dashboard-heading'))).toBeVisible();
	await pictures(late, 'einladung-abgelehnt');
	await expect(late.getByTestId('form-error')).toContainText('Die Einladung ist ungültig');
	await expect(late).toHaveURL(/\/invite\//);
	// Opened afterwards it does not even offer the form.
	await late.reload();
	await expect(late.getByTestId('form-error')).toContainText('Die Einladung ist ungültig');
	await expect(late.getByLabel('Kennung')).toHaveCount(0);

	await second.context.close();
	await lateContext.close();
	await ownerContext.close();
	await guestContext.close();
});
