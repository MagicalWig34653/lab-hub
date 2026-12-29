import type { Page } from '@playwright/test';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

const eventType = 'invoice.document.finalized';
const url = 'https://ablage.example.org/hub';
const exampleSecret = 'synthetic-signing-value';
const webhooks = '**/api/v1/tenants/*/webhooks';

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page) {
	await addVirtualAuthenticator(page.context(), page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Mara Muster');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

// AK-K7-4: one-time secret, readable delivery history and removal.
test('an owner connects a service, copies the secret, reads deliveries and removes the service', async ({ page, context }) => {
	await bootstrap(page);
	await context.grantPermissions(['clipboard-read', 'clipboard-write']);
	const id = '1c2a1058-4beb-47f3-987d-1c3e66c64c6c';
	const endpoint = { id, url, event_types: [eventType], created_at: '2026-12-29T10:00:00Z' };
	let connected = false;
	await page.route(webhooks, async (route) => {
		if (route.request().method() === 'POST') {
			expect(route.request().postDataJSON()).toEqual({ url, event_types: [eventType] });
			connected = true;
			return route.fulfill({ status: 201, json: { ...endpoint, secret: exampleSecret } });
		}
		return route.fulfill({ json: { items: connected ? [endpoint] : [], event_types: [eventType] } });
	});
	await page.route(`${webhooks}/${id}`, async (route) => {
		expect(route.request().method()).toBe('DELETE');
		connected = false;
		await route.fulfill({ status: 204 });
	});
	await page.route(`${webhooks}/${id}/deliveries`, async (route) => {
		await route.fulfill({ json: { items: [{
			id: 'bf7e4570-10fd-4da5-8a46-6cb2f1850bf6', event_id: id, event_type: eventType,
			state: 'pending', attempts: 2, last_status: 503, last_error: 'http_status',
			created_at: '2026-12-29T10:00:00Z', next_attempt_at: '2026-12-29T10:10:00Z', delivered_at: null
		}] } });
	});

	await page.getByTestId('nav-settings').click();
	await page.getByRole('link', { name: 'Verbundene Dienste' }).click();
	await expect(page.getByRole('heading', { name: 'Verbundene Dienste' })).toBeVisible();
	await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
	await page.getByRole('button', { name: 'Dienst verbinden' }).click();
	await page.getByLabel('Zieladresse').fill(url);
	await page.getByRole('checkbox', { name: 'Rechnung abgeschlossen' }).check();
	await page.getByRole('button', { name: 'Verbinden', exact: true }).click();

	const secret = page.getByRole('dialog', { name: 'Signaturgeheimnis sichern' });
	await expect(secret).toContainText(exampleSecret);
	await secret.getByRole('button', { name: 'Geheimnis kopieren' }).click();
	expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(exampleSecret);
	await secret.getByRole('button', { name: 'Fertig' }).click();
	await expect(page.getByText(exampleSecret)).toHaveCount(0);
	await page.reload();
	await expect(page.getByText(exampleSecret)).toHaveCount(0);
	await page.getByRole('button', { name: 'Zustellungen anzeigen' }).click();
	await expect(page.getByText('Erneuter Versuch geplant')).toBeVisible();
	await expect(page.getByText(/Der Dienst antwortete mit HTTP 503/)).toBeVisible();
	await expect(page.getByText('http_status', { exact: true })).toHaveCount(0);

	await page.getByRole('button', { name: 'Verbindung löschen' }).click();
	const removal = page.getByRole('alertdialog');
	await expect(removal).toContainText(url);
	await removal.getByRole('button', { name: 'Abbrechen' }).click();
	await expect(page.getByText(url, { exact: true })).toBeVisible();
	await page.getByRole('button', { name: 'Verbindung löschen' }).click();
	await removal.getByRole('button', { name: 'Löschen', exact: true }).click();
	await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
});

// AK-K7-5: a member cannot access the direct URL or fetch another role's list through the page.
test('a member gets an explanation on direct navigation without requesting webhooks', async ({ page, browser }) => {
	await bootstrap(page);
	const session = await (await page.request.get('/api/v1/auth/session')).json();
	const invitation = await page.request.post(`/api/v1/tenants/${session.memberships[0].tenant_id}/invitations`, {
		headers: { 'X-CSRF-Token': session.csrf_token },
		data: { role: 'member' }
	});
	const { token } = await invitation.json();
	const other = await browser.newContext({ locale: 'de-DE' });
	try {
		const member = await other.newPage();
		await addVirtualAuthenticator(other, member);
		await member.goto(`/invite/${token}`);
		await member.getByLabel('Kennung').fill('guest');
		await member.getByLabel('Anzeigename').fill('Jan Muster');
		await member.getByRole('button', { name: 'Passkey anlegen' }).click();
		await expect(member).toHaveURL(/\/dashboard$/);
		let requested = false;
		await member.route(webhooks, (route) => {
			requested = true;
			return route.fulfill({ status: 403, json: { code: 'forbidden' } });
		});
		await member.goto('/settings/webhooks');
		await expect(member.getByText('Nur Personen mit der passenden Berechtigung können die verbundenen Dienste sehen.')).toBeVisible();
		await expect(member.getByRole('link', { name: 'Verbundene Dienste' })).toHaveCount(0);
		expect(requested).toBe(false);
	} finally {
		await other.close();
	}
});
