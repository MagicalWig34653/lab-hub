import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 97103914: the notice texts for e-invoice, backup target and AI client say what the hub really does.
// E2E_SHOTS=<dir> additionally writes pictures of the three places (phone and desktop, light and dark). Synthetic data only.

const REQUEST = '3f2b8c1e-9d4a-4e6b-8a57-1c2d3e4f5a6b';

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext, module: 'invoice' | 'dms') {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	if (module === 'invoice') {
		await page.getByTestId('module-toggle-invoice').click();
		await expect(page.getByTestId('nav-invoice')).toBeAttached();
	}
}

/** Pictures of the place in question, only when E2E_SHOTS is set. */
async function shots(page: Page, name: string, testid: string) {
	const dir = process.env.E2E_SHOTS;
	if (!dir) return;
	mkdirSync(dir, { recursive: true });
	for (const [device, size] of [['desktop', { width: 1280, height: 900 }], ['phone', { width: 390, height: 844 }]] as const) {
		await page.setViewportSize(size);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			await page.getByTestId(testid).scrollIntoViewIfNeeded();
			await page.screenshot({ path: `${dir}/${name}-${device}-${mode}.png`, animations: 'disabled' });
			await page.getByTestId(testid).screenshot({ path: `${dir}/${name}-${device}-${mode}-part.png`, animations: 'disabled' });
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
}

async function expectFitsAndAccessible(page: Page) {
	await page.addStyleTag({ content: '*, *::before, *::after { transition: none !important; }' });
	for (const width of [390, 1280]) {
		await page.setViewportSize({ width, height: 900 });
		expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
		for (const mode of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: mode });
			const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
			expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
		}
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

test('e-invoice requirement: the text matches the behaviour and the switch goes on and off', async ({ page, context }) => {
	await bootstrap(page, context, 'invoice');
	// start with the requirement on
	const loaded = page.waitForResponse((r) => r.url().endsWith('/invoice/settings'));
	await page.goto('/invoice/sender');
	const settings = new URL((await loaded).url()).pathname;
	const session = (await (await page.request.get('/api/v1/auth/session')).json()) as { csrf_token: string };
	const headers = { 'x-csrf-token': session.csrf_token };
	expect((await page.request.patch(settings, { headers, data: { require_einvoice: true } })).status()).toBe(200);
	await page.reload();
	await expect(page.getByTestId('sender-form')).toBeVisible();
	await shots(page, 'einvoice', 'sender-einvoice');

	const duty = page.getByRole('checkbox', { name: 'Nur mit E-Rechnung abschließen' });
	await expect(duty).toBeChecked();
	await expect(page.getByTestId('sender-einvoice')).toContainText(
		'Rechnungen lassen sich nur abschließen, wenn eine E-Rechnung entsteht. Fehlt etwas, zum Beispiel deine USt-IdNr., sagt dir der Hub beim Abschließen, was. Zwischen Unternehmen in Deutschland ist die E-Rechnung für Leistungen ab 2027 Pflicht. Bei höchstens 800.000 Euro Vorjahresumsatz gilt das erst für Leistungen ab 2028. Kleinunternehmer sind ausgenommen.'
	);
	await expect(page.getByTestId('sender-einvoice-off')).toHaveCount(0);
	await expectFitsAndAccessible(page);

	for (const on of [false, true]) {
		await duty.setChecked(on);
		await expect(page.getByTestId('sender-einvoice-off')).toHaveCount(on ? 0 : 1);
		await page.getByTestId('sender-save').click();
		await expect(page.getByTestId('sender-status')).toContainText('Gespeichert');
		expect((await (await page.request.get(settings)).json()).require_einvoice).toBe(on);
		await page.reload();
		await expect(duty).toBeChecked({ checked: on });
	}
});

test('backup target: the text says the copy is readable and nothing is deleted there', async ({ page, context }) => {
	await bootstrap(page, context, 'dms');
	expect((await page.request.post('/api/__mock/backup', { data: { state: 'ok', interval_hours: 24, last_success_at: new Date().toISOString() } })).status()).toBe(204);
	await page.goto('/settings/backup');
	await expect(page.getByTestId('backup-save')).toBeVisible();
	await page.getByTestId('backup-target').selectOption('sftp');
	await shots(page, 'backup', 'backup-note');
	await expect(page.getByTestId('backup-note')).toHaveText(
		'Die Kopie ist nicht verschlüsselt. Wähle nur ein Ziel, dem du deine Kundendaten anvertrauen darfst. Am Ziel wird nichts gelöscht: Richte dort eine Löschregel ein, sonst bleiben auch gelöschte Daten erhalten. Zum Zurückspielen brauchst du zusätzlich den geheimen Schlüssel des Servers. Er schützt nur gespeicherte Passwörter und ist nie Teil der Sicherung. Bewahre ihn getrennt auf.'
	);
	await expectFitsAndAccessible(page);
});

test('AI client consent: says that what the client reads can reach its provider', async ({ page, context }) => {
	await bootstrap(page, context, 'dms');
	await page.goto(`/oauth-consent?request=${REQUEST}`);
	await expect(page.getByTestId('oauth-allow')).toBeVisible();
	await shots(page, 'ai-client', 'oauth-consent');
	await expect(page.getByTestId('oauth-data-note')).toHaveText(
		'Was der KI-Client liest, kann an dessen Anbieter gehen, auch Daten deiner Kunden. Kläre vorher, ob deine Firma das erlaubt und ein Vertrag zur Auftragsverarbeitung besteht.'
	);
	await expectFitsAndAccessible(page);
});
