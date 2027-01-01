import { expect, test } from '../e2e/systemprotokolle';
import type { APIRequestContext, BrowserContext, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card E48E431C, point 6, against the mock backend: lists of the document module do not end at a round number.

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: BrowserContext) {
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

const seed = async (request: APIRequestContext, data: Record<string, unknown>) =>
	expect((await request.post('/api/__mock/dms/seed', { data: { created_days_ago: 9, status: 'archived', ...data } })).status()).toBe(204);

/** Answers a paged route with `all`, `size` items at a time. */
async function paged(page: Page, url: string, all: unknown[], size: number) {
	await page.route(url, (r) => {
		const start = Number(new URL(r.request().url()).searchParams.get('cursor') ?? 0);
		return r.fulfill({ json: { items: all.slice(start, start + size), next_cursor: start + size < all.length ? String(start + size) : null } });
	});
}

test('E48-6: the rule list shows every rule', async ({ page, context }) => {
	await bootstrap(page, context);
	const at = '2026-12-01T10:00:00Z';
	const rules = Array.from({ length: 230 }, (_, i) => ({
		id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`,
		name: `Regel ${i + 1}`,
		enabled: true,
		priority: 0,
		mode: 'suggest',
		confidence: 0.8,
		version: 1,
		conditions: { version: 1, match: 'all', conditions: [{ type: 'text_contains', value: 'x' }] },
		actions: { title_template: 'x' },
		created_at: at,
		updated_at: at,
		stats: { suggested: 0, open: 0, accepted: 0, rejected: 0, automatic: 0 }
	}));
	await paged(page, '**/dms/rules?*', rules, 200);
	await page.goto('/dms/rules');
	await expect(page.getByTestId('rule-row')).toHaveCount(230);
});

test('E48-6: the integrity report shows every finding step by step', async ({ page, context, request }) => {
	await bootstrap(page, context);
	await seed(request, { count: 250, tamper: true });
	await page.goto('/dms/integrity');
	await page.getByTestId('integrity-start').click();
	await expect(page.getByTestId('integrity-finding')).toHaveCount(100, { timeout: 15_000 });
	await expect(page.getByTestId('integrity-more')).toHaveText('100 von 250 angezeigt, weitere zeigen');
	await page.getByTestId('integrity-more').click();
	await page.getByTestId('integrity-more').click();
	await expect(page.getByTestId('integrity-finding')).toHaveCount(250);
	await expect(page.getByTestId('integrity-more')).toHaveCount(0);
});

test('E48-6: the deletion log loads older entries', async ({ page, context }) => {
	await bootstrap(page, context);
	const log = Array.from({ length: 70 }, (_, i) => ({
		id: `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`,
		document_id: `10000000-0000-4000-8000-${String(i).padStart(12, '0')}`,
		asn: i + 1,
		original_sha256: 'a'.repeat(64),
		original_size: 1000,
		file_count: 1,
		purged_at: '2026-12-01T10:00:00Z'
	}));
	await paged(page, '**/dms/deletion-log*', log, 50);
	await page.goto('/dms/trash');
	await expect(page.getByTestId('deletion-log-row')).toHaveCount(50);
	await page.getByTestId('deletion-log-more').click();
	await expect(page.getByTestId('deletion-log-row')).toHaveCount(70);
	await expect(page.getByTestId('deletion-log-more')).toHaveCount(0);
});
