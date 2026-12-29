import { mkdirSync } from 'node:fs';
import { expect, test } from './systemprotokolle';
import type { Browser, Page } from '@playwright/test';
import { totalsZip } from './totals-store';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 2197CF55 against the REAL backend: the operator sets LAB hub up, creates two companies and invites their owners; each owner takes
// over its own customers and sees nothing of the other. Everything through the interface, synthetic data only.
// Runs against the built images: `scripts/e2e-invoice-stack.sh <image> [shotdir] <worker-image>` (also in the Docker workflow).
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_TWO_COMPANIES, 'E2E_SETUP_TOKEN/E2E_TWO_COMPANIES not set: needs a fresh backend with SETUP_TOKEN');

async function shot(page: Page, name: string) {
	if (!shotDir) return;
	mkdirSync(shotDir, { recursive: true });
	for (const [suffix, width, height] of [['-handy', 390, 844], ['', 1280, 900]] as const) {
		await page.setViewportSize({ width, height });
		await page.waitForTimeout(400);
		await page.screenshot({ path: `${shotDir}/firmen-${name}${suffix}.png`, animations: 'disabled' });
	}
}

/** Both databases use the same keys (`uniqueID`): they must not get in each other's way. */
const file = (company: string, names: string[]) => ({
	name: `${company}.totalsdb3.zip`, mimeType: 'application/zip',
	buffer: totalsZip({
		Client: names.map((name, i) => ({ uniqueID: `c-${i + 1}`, company: name, isClient: 1, nr: `K-${i + 1}`, taxId: 'DE 123 456 789', comments: 'Erfunden' })),
		Address: names.map((_, i) => ({ label: 'Rechnung', streetNr: 'Hauptstraße 2', zip: '54321', city: 'Beispielort', country: 'Deutschland', client: i + 1 })),
		ClientContact: names.map((_, i) => ({ firstName: 'Erika', lastName: 'Beispiel', email: `kunde${i + 1}@example.org`, phone: '0123 456', client: i + 1 })),
		Item: [{ uniqueID: 'i-1', title: `Artikel von ${company}`, unit: 'Stk.', price: 12.5, tax: 19 }, { uniqueID: 'i-2', title: 'Kleinteil', price: 1 }]
	})
});

async function invite(page: Page, company: string) {
	await page.goto('/settings/companies');
	await page.getByTestId('company-name').fill(company);
	await page.getByTestId('company-create').click();
	await expect(page.getByTestId('company-created')).toContainText(`${company} ist angelegt`);
	if (company === 'Gärtnerei Birke') await shot(page, 'angelegt');
	await page.getByTestId('company-invite-owner').click();
	await expect(page.locator('#invite-role')).toHaveValue('owner');
	await page.getByTestId('invite-create').click();
	return page.getByTestId('invite-link').innerText();
}

async function join(browser: Browser, link: string, handle: string, name: string, company: string) {
	const context = await browser.newContext({ locale: 'de-DE' });
	const page = await context.newPage();
	await addVirtualAuthenticator(context, page);
	await page.goto(link);
	await page.getByLabel('Kennung').fill(handle);
	await page.getByLabel('Anzeigename').fill(name);
	await page.getByRole('button', { name: 'Passkey anlegen' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
	await expect(page.getByTestId('tenant-name')).toHaveText(company);
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	return page;
}

async function takeOver(page: Page, company: string, names: string[], picture?: string) {
	await page.goto('/invoice/customers');
	await page.getByTestId('customers-take-over').click();
	await page.getByTestId('takeover-file').setInputFiles(file(company, names));
	await expect(page.getByTestId('takeover-customers')).toContainText(`${names.length} neu`);
	await page.getByTestId('takeover-tax').selectOption('19');
	await expect(page.getByTestId('takeover-items')).toContainText('2 neu');
	if (picture) await shot(page, `${picture}-vorschau`);
	await page.getByTestId('takeover-take').click();
	await expect(page.getByTestId('takeover-done')).toBeVisible();
	await page.getByTestId('takeover-to-customers').click();
	await expect(page.getByTestId('customer-row')).toHaveCount(names.length);
	if (picture) await shot(page, `${picture}-kunden`);
	// the same file once more brings nothing
	await page.getByTestId('customers-take-over').click();
	await page.getByTestId('takeover-file').setInputFiles(file(company, names));
	await expect(page.getByTestId('takeover-nothing')).toBeVisible();
	await expect(page.getByTestId('takeover-customers')).toContainText(`${names.length} schon übernommen`);
}
const tenantOf = async (page: Page) => ((await (await page.request.get('/api/v1/auth/session')).json()) as { memberships: { tenant_id: string }[] }).memberships.map((m) => m.tenant_id);

test('two companies: created by the operator, owners invited, each with its own customers', async ({ page, browser }) => {
	test.setTimeout(180_000);
	await addVirtualAuthenticator(page.context(), page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('operator');
	await page.getByLabel('Anzeigename').fill('Robin Betrieb');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/, { timeout: 20_000 });

	const oak = await join(browser, await invite(page, 'Tischlerei Ahorn'), 'kim', 'Kim Beispiel', 'Tischlerei Ahorn');
	const birch = await join(browser, await invite(page, 'Gärtnerei Birke'), 'alex', 'Alex Muster', 'Gärtnerei Birke');
	await takeOver(oak, 'Tischlerei Ahorn', ['Birkenhof GmbH', 'Museum am Markt'], 'ahorn');
	await takeOver(birch, 'Gärtnerei Birke', ['Birkenhof GmbH', 'Hotel Seeblick', 'Kita Sonnenblume'], 'birke');

	// Each owner finds only the own customers, also when asking the server for the other company.
	for (const [who, foreign] of [[oak, 'Hotel Seeblick'], [birch, 'Museum am Markt']] as const) {
		await who.goto('/invoice/customers');
		await who.getByTestId('customers-search').fill(foreign);
		await expect(who.getByTestId('customers-no-hit')).toBeVisible();
	}
	const [[oakId], [birchId]] = [await tenantOf(oak), await tenantOf(birch)];
	expect(oakId).not.toBe(birchId);
	for (const [who, own, other] of [[oak, oakId, birchId], [birch, birchId, oakId]] as const) {
		for (const path of ['contacts', 'invoice/items']) {
			expect((await who.request.get(`/api/v1/tenants/${own}/${path}`)).status()).toBe(200);
			expect((await who.request.get(`/api/v1/tenants/${other}/${path}`)).status()).toBe(404);
		}
	}

	// The operator leaves both companies and then sees nothing of them either.
	for (const company of ['Tischlerei Ahorn', 'Gärtnerei Birke']) {
		await page.goto('/settings/companies');
		await page.getByTestId('company-item').filter({ hasText: company }).getByTestId('company-leave').click();
		await page.getByTestId('company-leave-dialog-confirm').click();
		await expect(page.getByTestId('company-left')).toContainText(`Du hast ${company} verlassen`);
	}
	await shot(page, 'verlassen');
	for (const id of [oakId, birchId]) expect((await page.request.get(`/api/v1/tenants/${id}/contacts`)).status()).toBe(404);
	await Promise.all([oak.context().close(), birch.context().close()]);
});
