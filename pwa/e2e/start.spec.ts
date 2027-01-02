import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

// Card 3388EE4C / 150CC483 against the real backend: real balances, real due dates, one click to each place.
// Needs a fresh database (the bootstrap window closes after the first user), like auth.spec.ts.
const setupToken = process.env.E2E_SETUP_TOKEN;
const shotDir = process.env.E2E_SCREENSHOT_DIR;

test.skip(!setupToken || !process.env.E2E_START, 'E2E_START and E2E_SETUP_TOKEN not set: needs its own fresh backend');

test('start page: warning at zero codes, quick actions, open invoices and both cards', async ({ page, context }) => {
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Robin Beispiel');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);

	// A new account has no recovery codes: red strip with its own text.
	const hint = page.getByTestId('recovery-hint');
	await expect(hint).toHaveAttribute('data-level', 'none');
	await expect(hint).toContainText('Keine Recovery-Codes vorhanden');

	await page.goto('/settings/modules');
	await page.getByTestId('module-toggle-dms').click();
	await expect(page.getByTestId('nav-dms')).toBeAttached();
	await page.getByTestId('module-toggle-invoice').click();
	await expect(page.getByTestId('nav-invoice')).toBeAttached();

	const session = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
	const tenant = `/api/v1/tenants/${session.memberships[0].tenant_id}`;
	const send = async (method: 'post' | 'put', path: string, data: unknown) => {
		const res = await context.request[method](tenant + path, { headers: { 'X-CSRF-Token': session.csrf_token }, data });
		expect(res.ok(), `${path} ${await res.text()}`).toBeTruthy();
		return (await res.json()) as { id: string };
	};
	await send('put', '/invoice/settings', { sender_name: 'Beispiel Druck GmbH', city: 'Musterstadt', currency: 'EUR' });
	const series = await send('post', '/invoice/series', { code: 're', name: 'Rechnungen', number_format: 'RE-{N:4}' });
	const type = await send('post', '/invoice/document-types', { code: 'invoice', name: 'Rechnung', kind: 'invoice', default_series_id: series.id });
	const contact = await send('post', '/contacts', { kind: 'organization', display_name: 'Muster AG' });
	const day = (offset: number) => new Date(Date.now() + offset * 86_400_000).toISOString().slice(0, 10);
	for (const [index, due] of [-12, -3, 4, 30].entries()) {
		const doc = await send('post', '/invoice/documents', {
			document_type_id: type.id,
			contact_id: contact.id,
			issue_date: day(-20),
			due_date: day(due),
			delivery_date: day(-20),
			currency: 'EUR',
			lines: [{ kind: 'item', description: 'Flyer A5, 500 Stück', quantity: '1', unit_price: String(100 + index * 25), tax_rate: '19' }]
		});
		await send('post', `/invoice/documents/${doc.id}/finalize`, {});
	}

	await page.goto('/dashboard');
	await expect(page.getByTestId('open-items-open')).toContainText('4');
	await expect(page.getByTestId('open-items-overdue')).toContainText('2');
	await expect(page.getByTestId('open-items-due-soon')).toContainText('1');
	await expect(page.getByTestId('recent-documents').getByRole('listitem')).toHaveCount(4);
	await expect(page.getByTestId('fo-card-link')).toHaveText('Alle Fremdaufträge anzeigen');
	for (const [name, width, height] of [['desktop', 1280, 900], ['phone', 390, 844]] as const) {
		if (!shotDir) break;
		await page.setViewportSize({ width, height });
		for (const scheme of ['light', 'dark'] as const) {
			await page.emulateMedia({ colorScheme: scheme });
			await page.waitForLoadState('networkidle');
			await page.screenshot({ path: `${shotDir}/real-start-${name}-${scheme}.png`, fullPage: true, animations: 'disabled' });
		}
	}
	await page.setViewportSize({ width: 1280, height: 900 });

	await page.getByTestId('open-items-overdue').click();
	await expect(page.getByTestId('invoice-row')).toHaveCount(2);
	await page.goto('/dashboard');
	await page.getByTestId('quick-new-document').click();
	await expect(page.getByTestId('invoice-new-quote')).toBeVisible();
	await page.goto('/dashboard');
	await page.getByTestId('quick-upload').click();
	await expect(page.getByTestId('dms-upload')).toBeInViewport();
	await page.goto('/dashboard');
	await page.getByTestId('fo-card-link').click();
	await expect(page).toHaveURL(/\/invoice\/foreign-orders$/);
	await page.goto('/dashboard');
	await hint.getByRole('link', { name: 'Codes erzeugen', exact: true }).click();
	await expect(page).toHaveURL(/\/settings\/security$/);
});
