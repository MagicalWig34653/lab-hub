import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card 3388EE4C / 150CC483: start page with warning strip, quick actions, open items, two cards and the menu button.
// E2E_SCREENSHOT_DIR=<dir> writes pictures in light and dark. Synthetic data only.
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

async function bootstrap(page: Page, context: Parameters<typeof addVirtualAuthenticator>[0]) {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

async function enableModules(page: Page) {
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeAttached();
}

const setCodes = async (page: Page, remaining: number) =>
	expect((await page.request.post('/api/__mock/recovery-codes', { data: { remaining } })).status()).toBe(204);

/** One final invoice per due date, created through the mock's own helper. */
const seedInvoices = async (page: Page, dueInDays: (number | null)[]) =>
	expect((await page.request.post('/api/__mock/invoice/open-items', { data: { due_in_days: dueInDays } })).status()).toBe(204);

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

async function shots(page: Page, name: string, fullPage = true) {
	if (!shotDir) return;
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		await page.waitForLoadState('networkidle');
		await page.evaluate(() => document.fonts.ready);
		await page.mouse.move(0, 0);
		await page.screenshot({ path: `${shotDir}/${name}-${scheme}.png`, fullPage, animations: 'disabled' });
	}
	await page.emulateMedia({ colorScheme: 'light' });
}

test('warning strip: yellow with few codes, red with its own text at zero, button leads to the codes', async ({ page, context }) => {
	await bootstrap(page, context);
	const hint = page.getByTestId('recovery-hint');
	await setCodes(page, 2);
	await page.reload();
	await expect(hint).toHaveAttribute('data-level', 'low');
	await expect(hint).toContainText('Nur noch wenige Recovery-Codes');
	await expectNoSeriousA11y(page);
	await shots(page, 'start-desktop-few-codes', false);

	await setCodes(page, 0);
	await page.reload();
	await expect(hint).toHaveAttribute('data-level', 'none');
	await expect(hint).toContainText('Keine Recovery-Codes vorhanden');
	await expect(hint).not.toContainText('wenige');
	await expectNoSeriousA11y(page);
	await page.emulateMedia({ colorScheme: 'dark' });
	await expectNoSeriousA11y(page);
	await page.emulateMedia({ colorScheme: 'light' });
	await shots(page, 'start-desktop-no-codes', false);
	await hint.getByRole('link', { name: 'Codes erzeugen', exact: true }).click();
	await expect(page).toHaveURL(/\/settings\/security$/);

	await setCodes(page, 8);
	await page.goto('/dashboard');
	await expect(page.getByTestId('dashboard-heading')).toBeVisible();
	await expect(hint).toHaveCount(0);
});

test('quick actions, open items and both cards, each one click away', async ({ page, context }) => {
	await bootstrap(page, context);
	await enableModules(page);
	await setCodes(page, 0);
	await seedInvoices(page, [-12, -3, 4, 30, null]);
	await page.goto('/dashboard');

	await expect(page.getByTestId('kpis')).toHaveCount(0);
	await expect(page.getByTestId('open-items-open')).toContainText('5');
	await expect(page.getByTestId('open-items-overdue')).toContainText('2');
	await expect(page.getByTestId('open-items-due-soon')).toContainText('1');
	await expect(page.getByTestId('recent-documents').getByRole('listitem')).toHaveCount(5);
	await expect(page.getByTestId('fo-card-link')).toHaveText('Alle Fremdaufträge anzeigen');

	// Order on the page: greeting, quick actions, strip, open items, cards.
	const top = async (id: string) => (await page.getByTestId(id).boundingBox())!.y;
	const order = ['dashboard-heading', 'quick-actions', 'recovery-hint', 'open-items', 'recent-documents'];
	const positions = [];
	for (const id of order) positions.push(await top(id));
	expect(positions).toEqual([...positions].sort((a, b) => a - b));
	const left = (await page.getByTestId('recent-documents').boundingBox())!;
	const right = (await page.getByTestId('fo-card-dashboard').boundingBox())!;
	expect(right.y).toBe(left.y);
	expect(Math.abs(right.height - left.height)).toBeLessThanOrEqual(1);
	await expectNoSeriousA11y(page);
	await shots(page, 'start-desktop');

	await page.getByTestId('open-items-overdue').click();
	await expect(page).toHaveURL(/\/invoice\?open=overdue$/);
	await expect(page.getByTestId('invoice-title')).toHaveText('Überfällige Rechnungen');
	await expect(page.getByTestId('invoice-row')).toHaveCount(2);
	await shots(page, 'invoices-overdue', false);
	await page.getByTestId('invoice-chips').getByRole('button', { name: 'Filter entfernen: Überfällige Rechnungen' }).click();
	await expect(page.getByTestId('invoice-title')).toHaveText('Belege');

	await page.goto('/dashboard');
	await page.getByTestId('quick-new-document').click();
	await expect(page).toHaveURL(/\/invoice\/new$/);
	await expect(page.getByTestId('invoice-new-quote')).toBeVisible();
	await shots(page, 'new-document', false);
	await page.getByTestId('invoice-new-order_confirmation').click();
	await expect(page).toHaveURL(/\/invoice\/new\?kind=order_confirmation$/);
	await expect(page.getByTestId('invoice-contact')).toBeVisible();

	await page.goto('/dashboard');
	await page.getByTestId('quick-upload').click();
	await expect(page).toHaveURL(/\/dms\?add=1$/);
	await expect(page.getByTestId('dms-upload')).toBeInViewport();
});

test('empty hub and a failing open-items request are said in words', async ({ page, context }) => {
	await bootstrap(page, context);
	await enableModules(page);
	await setCodes(page, 8);
	await page.goto('/dashboard');
	await expect(page.getByTestId('recent-documents')).toContainText('Noch keine Belege');
	await expect(page.getByTestId('open-items-open')).toContainText('0');
	await shots(page, 'start-desktop-empty', false);

	await page.route('**/invoice/open-items/summary', (route) => route.fulfill({ status: 500, body: '' }));
	await page.reload();
	await expect(page.getByTestId('open-items')).toContainText('konnten nicht geladen werden');
	await shots(page, 'start-desktop-error', false);
	await page.unroute('**/invoice/open-items/summary');
	await page.getByTestId('open-items-retry').click();
	await expect(page.getByTestId('open-items-open')).toContainText('0');
});

test('no active module: the start page says why it is empty and where to go next', async ({ page, context }) => {
	await bootstrap(page, context);
	await setCodes(page, 8);
	await page.goto('/dashboard');
	const empty = page.getByTestId('dashboard-empty');
	await expect(empty).toBeVisible();
	await expect(empty).toContainText('Noch ist kein Bereich eingeschaltet');
	await expect(empty).toContainText('Schalte unter „Module“ ein');
	await expectNoSeriousA11y(page);
	await shots(page, 'start-desktop-no-modules', false);
	await page.setViewportSize({ width: 390, height: 844 });
	await page.reload();
	await expect(empty).toBeVisible();
	await shots(page, 'start-phone-no-modules', false);
	await page.setViewportSize({ width: 1280, height: 800 });
	await empty.getByRole('link', { name: 'Module öffnen' }).click();
	await expect(page).toHaveURL(/\/settings\/modules$/);

	// With the modules on, the empty state is gone.
	await enableModules(page);
	await page.goto('/dashboard');
	await expect(page.getByTestId('quick-actions')).toBeVisible();
	await expect(empty).toHaveCount(0);
});

test('modules on but no read right: the start page names the missing access, without a button', async ({ page, context }) => {
	await bootstrap(page, context);
	await enableModules(page);
	await setCodes(page, 8);
	await page.route(/\/api\/v1\/tenants\/[^/]+$/, async (route) => {
		const res = await route.fetch();
		await route.fulfill({ response: res, json: { ...(await res.json()), permissions: ['tenant.module.read'] } });
	});
	await page.goto('/dashboard');
	const empty = page.getByTestId('dashboard-empty');
	await expect(empty).toContainText('Für die eingeschalteten Bereiche fehlen dir noch Rechte');
	await expect(empty).toContainText('Bitte die Person, die diesen Hub verwaltet');
	await expect(empty.getByRole('link')).toHaveCount(0);
	await expectNoSeriousA11y(page);
	await shots(page, 'start-desktop-no-access', false);
});

// Card 34DBF0B2: no bar at the bottom any more, one labelled menu button at the top left below 1024 px.
for (const [device, viewport] of [['narrow', { width: 360, height: 780 }], ['phone', { width: 390, height: 844 }], ['tablet', { width: 820, height: 1180 }]] as const) {
	test(`${device}: the menu button at the top left opens the only menu, nothing sits at the bottom`, async ({ page, context }) => {
		await bootstrap(page, context);
		await enableModules(page);
		await setCodes(page, 0);
		await seedInvoices(page, [-12, 4, 30]);
		await page.setViewportSize(viewport);
		await page.goto('/dashboard');
		await expect(page.getByTestId('open-items-overdue')).toContainText('1');

		const toggle = page.locator('header').getByTestId('menu-toggle');
		await expect(toggle).toHaveText('Menü');
		await expect(page.getByTestId('tab-bar')).toHaveCount(0);
		expect(await page.locator('main').evaluate((el) => parseFloat(getComputedStyle(el).paddingBottom))).toBeLessThanOrEqual(36);

		// The company stands right of the button, in full.
		const button = (await toggle.boundingBox())!;
		const company = page.locator('header').getByTestId('tenant-name').or(page.locator('header').getByTestId('tenant-switch'));
		await expect(company).toBeVisible();
		const name = (await company.boundingBox())!;
		expect(button.x).toBeLessThanOrEqual(20);
		expect(name.x).toBeGreaterThanOrEqual(button.x + button.width);
		expect(name.x - (button.x + button.width)).toBeLessThanOrEqual(16);
		expect(await company.evaluate((el) => el.scrollWidth - el.clientWidth)).toBeLessThanOrEqual(0);
		expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(viewport.width);

		// Profile, appearance and sign-out live in the menu only.
		await expect(page.getByTestId('header-appearance')).toBeHidden();
		await expect(page.getByTestId('header-profile')).toBeHidden();
		await expect(page.getByTestId('logout')).toBeHidden();
		await expectNoSeriousA11y(page);
		await shots(page, `start-${device}-menu-closed`, false);

		await toggle.click();
		const close = page.getByTestId('menu-close');
		await expect(close).toBeFocused();
		await expect(close).toHaveText('Schließen');
		const sidebar = page.getByTestId('sidebar');
		// the name of the hub keeps one line next to "Schließen"
		expect((await sidebar.getByRole('link', { name: 'LAB hub' }).evaluate((el) => {
			const range = document.createRange();
			range.selectNodeContents(el.lastChild!);
			return range.getClientRects().length;
		}))).toBe(1);
		for (const id of ['settings-tab-profile', 'settings-tab-appearance', 'drawer-settings', 'drawer-logout']) {
			await expect(sidebar.getByTestId(id)).toBeAttached();
		}
		await expectNoSeriousA11y(page);
		await shots(page, `start-${device}-menu-open`, false);

		// Choosing a page closes the menu.
		await page.getByTestId('nav-invoice').click();
		await expect(page).toHaveURL(/\/invoice$/);
		await expect(sidebar).not.toBeInViewport();

		await toggle.click();
		await close.click();
		await expect(sidebar).not.toBeInViewport();
		await expect(toggle).toBeFocused();
		await toggle.click();
		await expect(close).toBeFocused();
		await page.keyboard.press('Escape');
		await expect(toggle).toBeFocused();
	});
}

test('computer: no menu button, profile, appearance and sign-out stay in the header', async ({ page, context }) => {
	await bootstrap(page, context);
	await expect(page.getByTestId('menu-toggle')).toBeHidden();
	await expect(page.getByTestId('menu-close')).toBeHidden();
	for (const id of ['header-appearance', 'header-profile', 'logout']) await expect(page.getByTestId(id)).toBeVisible();
});

// Card D0BA7A9F: the recovery-code status arrives late and must not push anything tappable away.
for (const [device, viewport] of [['desktop', { width: 1280, height: 800 }], ['phone', { width: 390, height: 844 }]] as const) {
	test(`${device}: a late recovery-code warning moves no button`, async ({ page, context }) => {
		await bootstrap(page, context);
		await enableModules(page);
		await setCodes(page, 0);
		await seedInvoices(page, [-12, 4, 30]);
		await page.setViewportSize(viewport);
		let release!: () => void;
		const held = new Promise<void>((resolve) => (release = resolve));
		await page.route('**/me/recovery-codes', async (route) => {
			await held;
			await route.continue();
		});
		await page.goto('/dashboard');

		const hint = page.getByTestId('recovery-hint');
		const actions = [page.getByTestId('quick-new-document'), page.getByTestId('quick-upload')];
		await expect(actions[0]).toBeVisible();
		await page.evaluate(() => document.fonts.ready);
		const before = await Promise.all(actions.map((a) => a.boundingBox()));
		await expect(hint).toHaveCount(0);
		// Whatever sits below the warning is not offered before the warning state is known.
		await expect.soft(page.getByTestId('open-items-overdue')).toBeHidden();
		// A slow answer is said with a placeholder, not with an empty page.
		await expect.soft(page.getByTestId('dashboard-loading')).toBeVisible();
		// Not shots(): it waits for an idle network, which the held request never gives.
		if (shotDir) {
			for (const scheme of ['light', 'dark'] as const) {
				await page.emulateMedia({ colorScheme: scheme });
				await page.screenshot({ path: `${shotDir}/start-${device}-status-pending-${scheme}.png`, animations: 'disabled' });
			}
			await page.emulateMedia({ colorScheme: 'light' });
		}

		release();
		await expect(hint).toBeVisible();
		expect.soft(await Promise.all(actions.map((a) => a.boundingBox()))).toEqual(before);
		await expect(page.getByTestId('open-items-overdue')).toBeVisible();
		await expect(page.getByTestId('dashboard-loading')).toHaveCount(0);
		await shots(page, `start-${device}-status-arrived`, false);
	});
}

test('a failing recovery-code request leaves the start page usable, without a warning', async ({ page, context }) => {
	await bootstrap(page, context);
	await enableModules(page);
	await page.route('**/me/recovery-codes', (route) => route.fulfill({ status: 500, body: '' }));
	await page.goto('/dashboard');
	await expect(page.getByTestId('open-items-open')).toBeVisible();
	await expect(page.getByTestId('recovery-hint')).toHaveCount(0);
});

test('a recovery-code request that never answers does not keep the start page empty', async ({ page, context }) => {
	await bootstrap(page, context);
	await enableModules(page);
	await setCodes(page, 0);
	let release!: () => void;
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route('**/me/recovery-codes', async (route) => {
		await held;
		await route.continue();
	});
	await page.goto('/dashboard');
	const action = page.getByTestId('quick-new-document');
	await expect(action).toBeVisible();
	const before = await action.boundingBox();
	await expect(page.getByTestId('open-items-open')).toBeVisible({ timeout: 12_000 });
	await expect(page.getByTestId('dashboard-loading')).toHaveCount(0);
	if (shotDir) await page.screenshot({ path: `${shotDir}/start-desktop-status-unanswered.png` });

	// The answer that comes after all must not push the content away any more.
	const tile = await page.getByTestId('open-items-open').boundingBox();
	const answered = page.waitForResponse('**/me/recovery-codes');
	release();
	await (await answered).finished();
	await page.evaluate(() => new Promise((resolve) => setTimeout(resolve, 300)));
	await expect(page.getByTestId('recovery-hint')).toHaveCount(0);
	expect(await action.boundingBox()).toEqual(before);
	expect(await page.getByTestId('open-items-open').boundingBox()).toEqual(tile);
});
