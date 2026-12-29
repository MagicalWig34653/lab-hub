import AxeBuilder from '@axe-core/playwright';
import type { Page } from '@playwright/test';
import { expect, test } from '../e2e/systemprotokolle';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';
import { webhookPictures } from '../e2e/webhook-pictures';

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
	const endpoint = { id, url, event_types: [eventType], active: true, created_at: '2026-12-29T10:00:00Z' };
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
		}, {
			id: '41808808-a509-403b-b22b-578d770dc25f', event_id: id, event_type: eventType,
			state: 'failed', attempts: 8, last_status: 403, last_error: 'http_status',
			created_at: '2026-12-28T10:00:00Z', next_attempt_at: null, delivered_at: null
		}] } });
	});

	await page.getByTestId('nav-settings').click();
	await page.getByRole('link', { name: 'Verbundene Dienste' }).click();
	await expect(page.getByRole('heading', { name: 'Verbundene Dienste' })).toBeVisible();
	await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
	await page.getByRole('button', { name: 'Dienst verbinden' }).click();
	await expect(page.getByRole('dialog')).toContainText('Der Dienst erhält bei diesen Ereignissen Daten aus der aktuellen Firma.');
	await page.getByRole('button', { name: 'Verbinden', exact: true }).click();
	await expect(page.getByLabel('Zieladresse')).toBeFocused();
	await expect(page.getByText('Wähle mindestens ein Ereignis.')).toBeVisible();
	await page.getByLabel('Zieladresse').fill(url);
	await page.getByRole('checkbox', { name: 'Rechnung abgeschlossen' }).check();
	await page.getByRole('button', { name: 'Verbinden', exact: true }).click();

	const secret = page.getByRole('dialog', { name: 'Signaturgeheimnis sichern' });
	await expect(secret).toContainText(exampleSecret);
	await expect(secret.getByRole('button', { name: 'Geheimnis kopieren' })).toBeFocused();
	await secret.getByRole('button', { name: 'Geheimnis kopieren' }).click();
	expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(exampleSecret);
	await secret.getByRole('button', { name: 'Fertig' }).click();
	await expect(page.getByText(exampleSecret)).toHaveCount(0);
	await page.reload();
	await expect(page.getByText(exampleSecret)).toHaveCount(0);
	await page.getByRole('button', { name: 'Zustellungen anzeigen' }).click();
	await expect(page.getByText('Erneuter Versuch geplant')).toBeVisible();
	await expect(page.getByText(/Der Dienst war vorübergehend nicht verfügbar/)).toBeVisible();
	await expect(page.getByText('Endgültig fehlgeschlagen')).toBeVisible();
	await expect(page.getByText('Der Dienst hat die Anfrage abgelehnt.')).toBeVisible();
	await expect(page.getByText('Prüfe die Zieladresse und die Einstellungen beim verbundenen Dienst.')).toBeVisible();
	await expect(page.getByText(/HTTP 50[0-9]/)).toHaveCount(0);
	await expect(page.getByText('http_status', { exact: true })).toHaveCount(0);
	await expect(page.getByRole('button', { name: 'Aktualisieren' })).toHaveCount(0);
	await webhookPictures(page, 'endgueltig-fehlgeschlagen');
	const a11y = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(a11y.violations.filter((violation) => ['serious', 'critical'].includes(violation.impact ?? '')).map((violation) => violation.id)).toEqual([]);

	endpoint.active = false;
	await page.reload();
	await expect(page.getByText('Der Dienst erhält keine weiteren Nachrichten. Die Person, die ihn verbunden hat, gehört nicht mehr zur Firma.')).toBeVisible();
	await page.getByRole('button', { name: 'Zustellungen anzeigen' }).click();
	await expect(page.getByText('Zustellung pausiert')).toBeVisible();
	await expect(page.getByText(/Nächster Versuch/)).toHaveCount(0);
	await webhookPictures(page, 'inaktiv');

	await page.getByRole('button', { name: 'Verbindung löschen' }).click();
	const removal = page.getByRole('dialog', { name: 'Verbindung löschen?' });
	await expect(removal).toContainText(url);
	await removal.getByRole('button', { name: 'Abbrechen' }).click();
	await expect(page.getByText(url, { exact: true })).toBeVisible();
	await page.getByRole('button', { name: 'Verbindung löschen' }).click();
	await removal.getByRole('button', { name: 'Löschen', exact: true }).click();
	await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
});

test('a failed load can be retried and does not masquerade as an empty list', async ({ page }) => {
	await bootstrap(page);
	let attempt = 0;
	let reply!: () => void;
	const firstReply = new Promise<void>((resolve) => (reply = resolve));
	await page.route(webhooks, async (route) => {
		if (++attempt === 1) {
			await firstReply;
			return route.fulfill({ status: 503, json: { code: 'internal_error' } });
		}
		return route.fulfill({ json: { items: [], event_types: [eventType] } });
	});

	try {
		await page.goto('/settings/webhooks');
		await expect(page.getByTestId('webhooks-loading')).toBeVisible();
		await expect(page.getByText('Noch keine Dienste verbunden.')).toHaveCount(0);
		await webhookPictures(page, 'ladend');
	} finally {
		reply();
	}
	await expect(page.getByTestId('error-banner')).toContainText('Die verbundenen Dienste konnten nicht geladen werden.');
	await expect(page.getByText('Noch keine Dienste verbunden.')).toHaveCount(0);
	await webhookPictures(page, 'ladefehler');
	await page.getByRole('button', { name: 'Erneut versuchen' }).click();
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
		await expect(member.getByText('Die Person, die diese Firma verwaltet, kann dir weiterhelfen.')).toBeVisible();
		await expect(member.getByRole('link', { name: 'Verbundene Dienste' })).toHaveCount(0);
		expect(requested).toBe(false);
		await webhookPictures(member, 'ohne-recht');
	} finally {
		await other.close();
	}
});
