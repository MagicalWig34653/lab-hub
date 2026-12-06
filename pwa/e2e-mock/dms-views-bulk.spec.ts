import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// WP-PA5 against the mock backend (CI): save a view, open it, delete it; select several documents and set type, correspondent
// and a tag for all of them; bulk trash. The same path runs against the real backend in e2e/dms-views-bulk.spec.ts. Synthetic data only.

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
	await expect(page.getByTestId('nav-dms')).toBeAttached();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

test('AK-PA5-1/2 mock: saved view and bulk edit', async ({ page, context, request }) => {
	await bootstrap(page, context);
	for (const title of ['Stromrechnung Januar', 'Stromrechnung Februar', 'Mietvertrag Werkstatt']) {
		expect((await request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
	}
	await page.goto('/dms');
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await expect(page.getByTestId('dms-views-empty')).toBeVisible();

	// save the search "Strom" as a view, leave it, open it again
	await page.getByTestId('dms-search').fill('Stromrechnung');
	await page.getByTestId('dms-search-submit').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(2);
	await page.getByTestId('dms-view-save').click();
	await page.getByTestId('dms-view-name').fill('Strom');
	await page.getByTestId('dms-view-submit').click();
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Strom“ gespeichert.');
	await expect(page.getByTestId('dms-view')).toHaveAttribute('aria-current', 'page');
	await page.getByTestId('dms-filter-reset').click();
	await expect(page.getByTestId('dms-row')).toHaveCount(3);
	await page.getByTestId('dms-view').filter({ hasText: 'Strom' }).click();
	await expect(page).toHaveURL(/q=Stromrechnung/);
	await expect(page.getByTestId('dms-row')).toHaveCount(2);

	// select both, set type, correspondent and a tag
	await page.getByTestId('dms-select-all').check();
	await expect(page.getByTestId('dms-bulk-count')).toHaveText('2 ausgewählt');
	await expect(page.getByTestId('dms-bulk-apply')).toBeDisabled();
	await page.getByTestId('dms-bulk-type').selectOption({ label: 'Rechnung' });
	await page.getByTestId('dms-bulk-corr').selectOption({ label: 'Muster GmbH' });
	await page.getByTestId('dms-bulk-add-tag').selectOption({ label: 'Steuer' });
	await expectNoSeriousA11y(page);
	await page.getByTestId('dms-bulk-apply').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('2 Dokumente geändert.');
	await expect(page.getByTestId('dms-bulk')).toHaveCount(0);
	for (const row of await page.getByTestId('dms-row').all()) {
		await expect(row.getByTestId('dms-row-sender')).toHaveText('Muster GmbH');
		await expect(row).toContainText('Rechnung');
	}

	// one document to the trash via the bulk bar
	await page.getByTestId('dms-row-select').first().check();
	await page.getByTestId('dms-bulk-trash').click();
	await page.getByTestId('dms-bulk-trash-reason').fill('Doppelt abgelegt');
	await page.getByTestId('dms-bulk-trash-dialog-confirm').click();
	await expect(page.getByTestId('dms-bulk-notice')).toHaveText('Ein Dokument liegt jetzt im Papierkorb.');
	await expect(page.getByTestId('dms-row')).toHaveCount(1);

	// delete the view
	await page.getByTestId('dms-view-delete').click();
	await page.getByTestId('dms-view-delete-dialog-confirm').click();
	await expect(page.getByTestId('dms-view')).toHaveCount(0);
	await expect(page.getByTestId('dms-views-notice')).toHaveText('Ansicht „Strom“ gelöscht.');
});
