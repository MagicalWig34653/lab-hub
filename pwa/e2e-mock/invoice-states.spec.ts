import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';
import { chooseCustomer } from '../e2e/choose-customer';

// WP-F6b follow-up (acceptance f-96a0d5cd): the editor and PDF states beyond the happy path. Failures are produced by
// intercepting requests; synthetic data only. E2E_STATES_DIR=<dir> writes every state at 1280/390 px, light and dark.
const shotDir = process.env.E2E_STATES_DIR;
// the full Chromium (not the headless shell) formats native date fields in the browser language
test.use({ locale: 'de-DE', channel: 'chromium', launchOptions: { args: ['--lang=de-DE'], env: { ...process.env, LANG: 'de_DE.UTF-8', LANGUAGE: 'de_DE' } } });
test.setTimeout(120_000);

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
	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeVisible();
	await page.getByTestId('nav-invoice').click();
	await expect(page.getByTestId('invoice-title')).toBeVisible();
}

async function expectNoSeriousA11y(page: Page) {
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	const bad = result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
	expect(bad.map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(' | ')}`)).toEqual([]);
}

/** Colours fade after a scheme or width change; axe and the picture must see the final ones. */
async function settled(page: Page) {
	await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
	// Asked anew each time: waiting for `finished` of each transition once hung in CI until the test ran out of time.
	await expect.poll(() => page.evaluate(() => document.getAnimations().filter((a) => a instanceof CSSTransition).length)).toBe(0);
}

/** State check: axe in light and dark at 1280 and 390 px, plus a picture of each. */
async function state(page: Page, name: string) {
	for (const width of [1280, 390]) {
		for (const scheme of ['light', 'dark'] as const) {
			await page.setViewportSize({ width, height: width === 390 ? 844 : 900 });
			await page.emulateMedia({ colorScheme: scheme });
			await settled(page);
			await expectNoSeriousA11y(page);
			// nothing may stick out of the screen sideways
			if (width === 390) expect(await page.evaluate(() => [...document.querySelectorAll('main a, main button')].filter((e) => e.getBoundingClientRect().right > 390).map((e) => e.textContent?.trim()))).toEqual([]);
			if (!shotDir) continue;
			// a window as tall as the page: sticky bars rest where they belong instead of floating mid-picture
			const height = await page.evaluate(() => document.documentElement.scrollHeight);
			await page.setViewportSize({ width, height: Math.max(height, width === 390 ? 844 : 900) });
			await page.evaluate(() => window.scrollTo(0, 0));
			// the enlarged window must be painted first, or the picture repeats the old frame at the bottom
			await settled(page);
			await page.waitForTimeout(250);
			await page.screenshot({ path: `${shotDir}/${name}-${width}-${scheme}.png`, animations: 'disabled' });
			await page.setViewportSize({ width, height: width === 390 ? 844 : 900 });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });
	await page.emulateMedia({ colorScheme: 'light' });
}

async function createDraft(page: Page) {
	await page.getByTestId('invoice-new-quote').click();
	await chooseCustomer(page, 'Muster GmbH');
	await page.getByTestId('invoice-line-description').fill('Flyer A5, 500 Stück');
	await page.getByTestId('invoice-line-price').fill('200');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-edit')).toBeVisible();
	return new URL(page.url()).pathname;
}

const problem = (status: number, code: string) => ({ status, contentType: 'application/problem+json', body: JSON.stringify({ type: 'about:blank', title: code, status, code }) });
const DOCUMENT = /\/api\/v1\/tenants\/[^/]+\/invoice\/documents\/[0-9a-fA-F-]{36}$/;
const CALCULATE = /\/invoice\/documents\/[^/]+\/calculate$/;
const PDF = /\/invoice\/documents\/[^/]+\/pdf(\?.*)?$/;

async function withoutPermissions(page: Page, ...denied: string[]) {
	await page.route(/\/api\/v1\/tenants\/[^/]+(\/[a-z-]+)?$/, async (route) => {
		const response = await route.fetch();
		const body = await response.json().catch(() => null);
		if (!body?.permissions) return route.fulfill({ response });
		await route.fulfill({ response, json: { ...body, permissions: body.permissions.filter((p: string) => !denied.includes(p)) } });
	});
}

test('AK-F6b-N1 editor states: loading, load error with retry, preview error with retry, save conflict without dead end', async ({ page, context }) => {
	await bootstrap(page, context);
	const path = await createDraft(page);
	await state(page, 'detail-entwurf');

	let release = () => {};
	const held = new Promise<void>((resolve) => (release = resolve));
	await page.route(DOCUMENT, async (route) => {
		await held;
		await route.fallback();
	});
	await page.goto(`${path}/edit`);
	await expect(page.getByText('Lade …')).toBeVisible();
	await state(page, 'editor-laden');
	release();
	await page.unroute(DOCUMENT);
	await expect(page.getByTestId('invoice-editor')).toBeVisible();

	await page.route(DOCUMENT, (route) => route.fulfill(problem(500, 'internal_error')));
	await page.goto(`${path}/edit`);
	await expect(page.getByTestId('invoice-load-error')).toContainText('Der Entwurf konnte nicht geladen werden.');
	await state(page, 'editor-ladefehler');
	await page.unroute(DOCUMENT);
	await page.getByTestId('invoice-load-retry').click();
	await expect(page.getByTestId('invoice-editor')).toBeVisible();
	await expect(page.getByTestId('invoice-preview-state')).toContainText('wie gespeichert');

	// keyboard: Tab from the price reaches "save" past the totals
	await page.getByTestId('invoice-line-price').focus();
	let reached = false;
	for (let i = 0; i < 10 && !reached; i++) {
		await page.keyboard.press('Tab');
		reached = await page.getByTestId('invoice-save').evaluate((el) => el === document.activeElement);
	}
	expect(reached).toBe(true);

	let answer = () => {};
	const slow = new Promise<void>((resolve) => (answer = resolve));
	await page.route(CALCULATE, async (route) => {
		await slow;
		await route.fallback();
	});
	await page.getByTestId('invoice-line-price').fill('250');
	await expect(page.getByTestId('invoice-preview-state')).toContainText('Wird berechnet');
	await state(page, 'editor-wird-berechnet');
	answer();
	await page.unroute(CALCULATE);

	// phone: the effect of typing is on screen without scrolling
	await page.setViewportSize({ width: 390, height: 844 });
	await page.getByTestId('invoice-line-price').fill('300');
	await expect(page.getByTestId('invoice-mobile-totals')).toContainText('357,00');
	await expect(page.getByTestId('invoice-mobile-totals')).toBeInViewport();
	const field = (await page.getByTestId('invoice-line-price').boundingBox())!;
	const bar = (await page.getByTestId('invoice-mobile-totals').boundingBox())!;
	expect(field.y + field.height).toBeLessThanOrEqual(bar.y);
	for (const scheme of ['light', 'dark'] as const) {
		await page.emulateMedia({ colorScheme: scheme });
		await settled(page);
		await expectNoSeriousA11y(page);
		if (shotDir) await page.screenshot({ path: `${shotDir}/handy-tippen-390-${scheme}.png`, animations: 'disabled' });
	}
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });

	await page.getByTestId('invoice-line-price').fill('abc');
	await expect(page.getByTestId('invoice-preview-incomplete')).toBeVisible();
	await state(page, 'editor-unvollstaendig');
	await page.setViewportSize({ width: 390, height: 844 });
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-problems')).toBeInViewport();
	await expect(page.getByTestId('invoice-problems')).toBeFocused();
	if (shotDir) await page.screenshot({ path: `${shotDir}/handy-pruefmeldung-390-light.png`, animations: 'disabled' });
	await page.emulateMedia({ colorScheme: 'dark' });
	await settled(page);
	if (shotDir) await page.screenshot({ path: `${shotDir}/handy-pruefmeldung-390-dark.png`, animations: 'disabled' });
	await page.emulateMedia({ colorScheme: 'light' });
	await page.setViewportSize({ width: 1280, height: 900 });
	await state(page, 'editor-pruefmeldungen');

	await page.route(CALCULATE, (route) => route.fulfill(problem(500, 'internal_error')));
	await page.getByTestId('invoice-line-price').fill('310');
	await expect(page.getByTestId('invoice-preview-state')).toContainText('Deine Eingaben bleiben erhalten');
	await state(page, 'editor-vorschaufehler');
	await page.unroute(CALCULATE);
	await page.getByTestId('invoice-preview-retry').click();
	await expect(page.getByTestId('invoice-preview-totals')).toContainText('368,90');

	// someone else saves in the meantime (second tab changes the footer text)
	const other = await context.newPage();
	await other.goto(`${path}/edit`);
	await other.getByTestId('invoice-note').fill('Lieferung frei Haus');
	await other.getByTestId('invoice-save').click();
	await expect(other).toHaveURL(new RegExp(`${path}$`));
	await other.close();

	await page.route(DOCUMENT, (route) => (route.request().method() === 'PATCH' ? route.fulfill(problem(412, 'precondition_failed')) : route.fallback()));
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-conflict')).toContainText('Deine Eingaben stehen noch im Formular');
	await expect(page.getByTestId('invoice-line-price')).toHaveValue('310');
	await expect(page.getByTestId('invoice-conflict-view')).toHaveAttribute('target', '_blank');
	// saving the stale revision again cannot work, so it is not offered
	await expect(page.getByTestId('invoice-save')).toHaveCount(0);
	await state(page, 'editor-speicherkonflikt');
	await page.unroute(DOCUMENT);

	// the own change lands on the newly loaded version, nothing to retype; the other change stays
	await page.getByTestId('invoice-conflict-apply').click();
	await expect(page.getByTestId('invoice-merged')).toContainText('Positionen');
	await expect(page.getByTestId('invoice-line-price')).toHaveValue('310');
	await expect(page.getByTestId('invoice-note')).toHaveValue('Lieferung frei Haus');
	await expect(page.getByTestId('invoice-merged-both')).toHaveCount(0);
	await expect(page.getByTestId('invoice-conflict')).toHaveCount(0);
	await state(page, 'editor-konflikt-uebernommen');
	await page.getByTestId('invoice-save').click();
	await expect(page).toHaveURL(new RegExp(`${path}$`));

	// both changed the same field: the own version is in the form, and the page says so
	await page.getByTestId('invoice-edit').click();
	await page.getByTestId('invoice-note').fill('Zahlbar in 14 Tagen');
	const third = await context.newPage();
	await third.goto(`${path}/edit`);
	await third.getByTestId('invoice-note').fill('Abholung im Laden');
	await third.getByTestId('invoice-save').click();
	await expect(third).toHaveURL(new RegExp(`${path}$`));
	await third.close();
	await page.route(DOCUMENT, (route) => (route.request().method() === 'PATCH' ? route.fulfill(problem(412, 'precondition_failed')) : route.fallback()));
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-conflict-apply').click();
	await expect(page.getByTestId('invoice-merged-both')).toContainText('Abholung im Laden');
	await expect(page.getByTestId('invoice-note')).toHaveValue('Zahlbar in 14 Tagen');
	await state(page, 'editor-konflikt-beide');

	// the other way out: drop the own input
	await page.getByTestId('invoice-save').click();
	await page.getByTestId('invoice-conflict-reload').click();
	await expect(page.getByTestId('invoice-note')).toHaveValue('Abholung im Laden');
	await expect(page.getByTestId('invoice-conflict')).toHaveCount(0);
	await expect(page.getByTestId('invoice-merged')).toHaveCount(0);
	await page.unroute(DOCUMENT);

	// finalized in the meantime: nothing can be taken over
	await page.getByTestId('invoice-note').fill('zu spät');
	await page.route(DOCUMENT, (route) => (route.request().method() === 'PATCH' ? route.fulfill(problem(409, 'document_final_immutable')) : route.fallback()));
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-conflict')).toContainText('abgeschlossen');
	await expect(page.getByTestId('invoice-conflict-apply')).toHaveCount(0);
	await expect(page.getByTestId('invoice-save')).toHaveCount(0);
	await state(page, 'editor-inzwischen-abgeschlossen');
});

test('AK-F6b-N2 unsaved changes ask first; saving does not; final document and missing permission explain themselves', async ({ page, context }) => {
	await bootstrap(page, context);
	const path = await createDraft(page);
	await page.getByTestId('invoice-edit').click();
	await expect(page.getByTestId('invoice-form-title')).toContainText('Angebot für Muster GmbH');
	await page.getByTestId('invoice-line-price').fill('220');
	await page.getByRole('link', { name: 'Abbrechen' }).click();
	await expect(page.getByTestId('invoice-leave')).toBeVisible();
	await expect(page.getByTestId('invoice-leave-cancel')).toHaveText('Weiter bearbeiten');
	if (shotDir) await page.screenshot({ path: `${shotDir}/editor-verwerfen-1280-light.png` });
	await state(page, 'editor-verwerfen');
	await page.getByTestId('invoice-leave-cancel').click();
	await expect(page.getByTestId('invoice-line-price')).toHaveValue('220');
	await page.getByRole('link', { name: 'Abbrechen' }).click();
	await page.getByTestId('invoice-leave-confirm').click();
	await expect(page).toHaveURL(new RegExp(`${path}$`));

	await page.getByTestId('invoice-edit').click();
	await page.getByTestId('invoice-line-price').fill('230');
	await page.getByTestId('invoice-save').click();
	await expect(page).toHaveURL(new RegExp(`${path}$`));
	await expect(page.getByTestId('invoice-detail-totals')).toContainText('273,70');
	await expect(page.getByTestId('invoice-saved')).toHaveText('Änderungen gespeichert.');
	await state(page, 'detail-nach-speichern');

	await withoutPermissions(page, 'invoice.document.update');
	await page.goto(`${path}/edit`);
	await expect(page.getByRole('heading', { name: 'Entwurf bearbeiten' })).toBeVisible();
	await expect(page.getByTestId('invoice-forbidden')).toContainText('ansehen, aber nicht bearbeiten');
	await expect(page.getByTestId('invoice-forbidden')).toContainText('wer Belege bearbeiten darf');
	await expect(page.getByRole('link', { name: 'Zurück zu den Belegen' })).toBeVisible();
	await expect(page.getByRole('link', { name: 'Zum Beleg' })).toHaveAttribute('href', path);
	await expect(page.getByTestId('invoice-editor')).toHaveCount(0);
	await state(page, 'editor-ohne-recht');
	await page.unrouteAll({ behavior: 'wait' });

	await page.goto(path);
	// save, then finalize right away: the "saved" notice belongs to the draft only
	await page.getByTestId('invoice-edit').click();
	await page.getByTestId('invoice-line-price').fill('240');
	await page.getByTestId('invoice-save').click();
	await expect(page.getByTestId('invoice-saved')).toBeVisible();
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-pdf')).toBeVisible();
	await expect(page.getByTestId('invoice-saved')).toHaveCount(0);
	await page.goto(`${path}/edit`);
	await expect(page.getByTestId('invoice-not-draft')).toBeVisible();
	await state(page, 'editor-abgeschlossen');
});

test('AK-F6b-N3 PDF states, with and without the right to create it', async ({ page, context }) => {
	await bootstrap(page, context);
	const path = await createDraft(page);
	await page.getByTestId('invoice-finalize').click();
	await expect(page.getByTestId('invoice-pdf-view')).toBeVisible();

	await page.clock.install();
	await page.route(PDF, (route) => route.fulfill(problem(409, 'render_pending')));
	await page.goto(path);
	await expect(page.getByTestId('invoice-pdf-status')).toContainText('wird erzeugt');
	await state(page, 'pdf-wird-erzeugt');
	await expect(async () => {
		await page.clock.runFor(10_000);
		await expect(page.getByTestId('invoice-pdf-status')).toContainText('noch nicht fertig', { timeout: 100 });
	}).toPass({ timeout: 60_000, intervals: [50] });
	await state(page, 'pdf-zu-langsam');

	for (const [code, name] of [['render_failed', 'pdf-fehlgeschlagen'], ['render_not_started', 'pdf-noch-keins']] as const) {
		await page.unrouteAll({ behavior: 'wait' });
		await page.route(PDF, (route) => route.fulfill(problem(409, code)));
		await page.goto(path);
		await expect(page.getByTestId('invoice-pdf-create')).toBeVisible();
		await state(page, `${name}-mit-recht`);
		await withoutPermissions(page, 'invoice.document.finalize');
		await page.goto(path);
		await expect(page.getByTestId('invoice-pdf-who')).toContainText('Belege abschließen darf');
		await expect(page.getByTestId('invoice-pdf-create')).toHaveCount(0);
		await expect(page.getByTestId('invoice-pdf').getByRole('button', { name: 'Erneut prüfen' })).toBeVisible();
		await state(page, `${name}-ohne-recht`);
	}
});
