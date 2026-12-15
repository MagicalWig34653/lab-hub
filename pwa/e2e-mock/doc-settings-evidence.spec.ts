import { mkdirSync } from 'node:fs';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Locator, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Self-explaining pictures for card 22D52A15 (document settings in the UI): one composite per page, viewport (390 px / 1280 px) and
// colour mode (light / dark), with a title, numbered panels and a "Hier prüfen" line. Synthetic data only. Runs only with SCREENSHOT_DIR set:
//   VITE_MOCK=1 npm run build && SCREENSHOT_DIR=../docs/screenshots/dokument-einstellungen npx playwright test -c playwright.mock.config.ts e2e-mock/doc-settings-evidence.spec.ts
const dir = process.env.SCREENSHOT_DIR;
test.skip(!dir, 'SCREENSHOT_DIR not set');

const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };
type Panel = { label: string; png: Buffer };

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
	mkdirSync(dir!, { recursive: true });
});

async function bootstrap(page: Page, context: BrowserContext) {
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
	for (const title of ['Rechnung Alpha', 'Vertrag Gamma', 'Brief Delta']) {
		expect((await page.request.post('/api/__mock/dms/seed', { data: { count: 1, title } })).status()).toBe(204);
	}
}

/** Full-page screenshot of the real app; `mark` gets a red frame (drawn on top, the page itself is unchanged). */
async function capture(page: Page, mark?: Locator): Promise<Buffer> {
	await page.waitForLoadState('networkidle');
	await page.mouse.move(0, 0);
	if (mark) {
		await mark.scrollIntoViewIfNeeded();
		const box = await mark.boundingBox();
		expect(box, 'marked element is visible').not.toBeNull();
		await page.evaluate((b) => {
			const frame = document.createElement('div');
			frame.id = '__evidence-mark';
			Object.assign(frame.style, {
				position: 'absolute', left: `${b.x + window.scrollX - 5}px`, top: `${b.y + window.scrollY - 5}px`, width: `${b.width + 10}px`, height: `${b.height + 10}px`,
				border: '3px solid #e11d48', borderRadius: '10px', zIndex: '2147483647', pointerEvents: 'none'
			});
			document.body.appendChild(frame);
		}, box!);
	}
	await page.evaluate(() => window.scrollTo(0, 0));
	const png = await page.screenshot({ animations: 'disabled', fullPage: true });
	await page.evaluate(() => document.getElementById('__evidence-mark')?.remove());
	return png;
}

/** Renders title, panels and the "Hier prüfen" line into one PNG (plain HTML on about:blank, no app involved). */
async function compose(context: BrowserContext, file: string, title: string, check: string, panels: Panel[], panelWidth: number) {
	const stacked = panelWidth >= 1000;
	const sheet = await context.newPage();
	const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
	const cells = panels
		.map(
			(p, i) => `<figure><figcaption><b>${i + 1}</b> ${esc(p.label)}</figcaption>
			<img src="data:image/png;base64,${p.png.toString('base64')}" width="${panelWidth}"></figure>`
		)
		.join('');
	await sheet.setViewportSize({ width: (stacked ? 1 : panels.length) * (panelWidth + 24) + 24, height: 400 });
	await sheet.setContent(`<!doctype html><html><head><meta charset="utf-8"><style>
		body { margin: 0; padding: 20px 12px; background: #f1f5f9; color: #0f172a; font: 16px/1.4 -apple-system, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; }
		h1 { font-size: 22px; margin: 0 12px 6px; }
		.check { margin: 0 12px 16px; padding: 10px 14px; background: #fff7ed; border-left: 4px solid #e11d48; font-size: 17px; }
		.row { display: flex; align-items: flex-start; flex-direction: ${stacked ? 'column' : 'row'}; gap: ${stacked ? 20 : 0}px; }
		figure { margin: 0 12px; width: ${panelWidth}px; }
		figcaption { min-height: ${stacked ? 0 : 4.8}em; margin-bottom: 6px; font-size: 15px; }
		figcaption b { display: inline-block; min-width: 1.6em; padding: 0 4px; margin-right: 4px; text-align: center; color: #fff; background: #0f172a; border-radius: 999px; }
		img { display: block; border: 1px solid #94a3b8; border-radius: 6px; }
	</style></head><body><h1>${esc(title)}</h1><p class="check"><b>Hier prüfen:</b> ${esc(check)}</p><div class="row">${cells}</div></body></html>`);
	await sheet.screenshot({ path: `${dir}/${file}`, fullPage: true });
	await sheet.close();
}

for (const mode of ['light', 'dark'] as const) {
	for (const [viewport, suffix, width] of [[PHONE, 'handy', 390], [DESKTOP, 'desktop', 1280]] as const) {
		const modeWord = mode === 'light' ? 'hell' : 'dunkel';
		test(`Beleg Dokument-Einstellungen, ${viewport.width} px, ${modeWord}`, async ({ page, context }) => {
			test.setTimeout(90_000);
			await page.emulateMedia({ colorScheme: mode });
			await page.setViewportSize(viewport);
			await bootstrap(page, context);

			// 1. Operator: card "Dokumente der Installation" with the note about the one-time takeover, then saved
			await page.goto('/settings/modules');
			await expect(page.getByTestId('installation-documents')).toBeVisible();
			const notice = page.getByTestId('docop-env-imported');
			const operatorStart = await capture(page, notice);
			await page.getByTestId('docop-max-upload').fill('50');
			await page.getByTestId('docop-retention').fill('6');
			const retentionField = await capture(page, page.getByTestId('docop-retention'));
			await page.getByTestId('docop-save').click();
			await expect(page.getByTestId('docop-shorter')).toBeVisible();
			const operatorShorter = await capture(page, page.getByTestId('docop-shorter'));
			await page.getByTestId('docop-shorter-confirm').click();
			await expect(page.getByTestId('docop-saved')).toBeVisible();
			const operatorSaved = await capture(page, page.getByTestId('docop-saved'));
			await compose(
				context,
				`dokument-einstellungen-betreiber-${suffix}-${mode}.png`,
				`Betreiber: Einstellungen > Module, Karte „Dokumente der Installation“, ${viewport.width} px, ${modeWord}`,
				'Bild 1: Der rot umrandete Hinweis nennt, was beim ersten Start aus der Umgebung übernommen wurde (hier die Speichergrenze von 5 GiB, sie steht im Feld). Bild 2: Das Feld „Aufbewahrung, Standard“ mit dem Hinweis zur Folge (rot). Bild 3: Vor dem Kürzen von 10 auf 6 Jahre fragt die Karte nach und nennt die Folge für alle Mandanten ohne eigenen Wert (rot). Bild 4: Nach „Ja, Frist kürzen“ steht „Gespeichert.“ (rot umrandet), die geänderten Werte 50 MiB und 6 Jahre stehen in den Feldern. Texte lesbar, nichts abgeschnitten, Eingabefelder und Rahmen auch im ' + modeWord + 'en Modus erkennbar.',
				[
					{ label: 'Vorher: Hinweis zur einmaligen Übernahme (rot), Standardwerte darunter', png: operatorStart },
					{ label: 'Aufbewahrung Standard: neue Frist 6 Jahre, Hinweis zur Folge darunter (rot)', png: retentionField },
					{ label: 'Rückfrage vor dem Kürzen von 10 auf 6 Jahre: Folge für alle Mandanten, Bestätigen oder Abbrechen (rot)', png: operatorShorter },
					{ label: 'Nachher: Dateigröße 50 MiB, Aufbewahrung 6 Jahre gespeichert, „Gespeichert.“ (rot)', png: operatorSaved }
				],
				width
			);

			// 2. Tenant (owner): page "Dokumente" with read-only storage, a refused value and the saved state
			await page.goto('/settings/documents');
			await expect(page.getByTestId('docset-save')).toBeVisible();
			const tenantStart = await capture(page, page.getByTestId('docset-quota'));
			await page.getByTestId('docset-max-upload').fill('500');
			await page.getByTestId('docset-save').click();
			const refused = page.getByTestId('document-settings').locator('[role="alert"]').first();
			await expect(refused).toContainText('Mehr als der Betreiber erlaubt');
			const tenantRefused = await capture(page, refused);
			await page.getByTestId('docset-max-upload').fill('20');
			await page.getByTestId('docset-retention').fill('3');
			await page.getByTestId('docset-save').click();
			await expect(page.getByTestId('docset-shorter')).toBeVisible();
			const tenantShorter = await capture(page, page.getByTestId('docset-shorter'));
			await page.getByTestId('docset-shorter-confirm').click();
			await expect(page.getByTestId('docset-saved')).toBeVisible();
			const tenantSaved = await capture(page, page.getByTestId('docset-saved'));
			await compose(
				context,
				`dokument-einstellungen-mandant-${suffix}-${mode}.png`,
				`Mandant (Eigentümer): Einstellungen > Dokumente, ${viewport.width} px, ${modeWord}`,
				'Bild 1: Der Speicherplatz (rot) ist nur Text, ohne Eingabefeld: die Grenze legt der Betreiber fest. Bild 2: 500 MiB liegen über der Obergrenze, die Meldung „Mehr als der Betreiber erlaubt.“ (rot) steht am Feld. Bild 3: Die Frist von 6 auf 3 Jahre zu kürzen wirkt sofort auch auf vorhandene Dokumente; die Rückfrage (rot) erklärt das, erst „Ja, Frist kürzen“ speichert. Bild 4: 20 MiB und 3 Jahre sind gespeichert, „Gespeichert.“ (rot).',
				[
					{ label: 'Vorher: Speicherplatz nur lesbar (rot), Betreiberwerte als Hinweise unter den Feldern', png: tenantStart },
					{ label: '500 MiB eingegeben: Meldung am Feld (rot), nichts gespeichert', png: tenantRefused },
					{ label: '3 Jahre eingegeben: Rückfrage zur kürzeren Frist (rot), noch nichts gespeichert', png: tenantShorter },
					{ label: '20 MiB und 3 Jahre gespeichert: „Gespeichert.“ (rot)', png: tenantSaved }
				],
				width
			);
		});
	}
}


// Acceptance f-4fdf9c1a: the states the first pictures did not show.
for (const mode of ['light', 'dark'] as const) {
	for (const [viewport, suffix, width] of [[PHONE, 'handy', 390], [DESKTOP, 'desktop', 1280]] as const) {
		const modeWord = mode === 'light' ? 'hell' : 'dunkel';
		test(`Beleg Zustände Dokument-Einstellungen, ${viewport.width} px, ${modeWord}`, async ({ page, context }) => {
			test.setTimeout(120_000);
			await page.emulateMedia({ colorScheme: mode });
			await page.setViewportSize(viewport);
			await bootstrap(page, context);
			const s = (await (await context.request.get('/api/v1/auth/session')).json()) as { csrf_token: string; memberships: { tenant_id: string }[] };
			const headers = { 'X-CSRF-Token': s.csrf_token };
			// a taken-over value that is not a round number
			expect((await context.request.put('/api/v1/operator/dms/settings', { headers, data: { max_upload_bytes: 50_000_000 } })).status()).toBe(200);

			// 1. Operator: value stays exactly as stored; a limit of 0 for one tenant is refused at that tenant; load error with retry
			await page.goto('/settings/modules');
			await expect(page.getByTestId('docop-max-upload')).toHaveValue('47.68');
			await page.getByTestId('docop-retention').fill('8');
			await page.getByTestId('docop-save').click();
			await page.getByTestId('docop-shorter-confirm').click();
			await expect(page.getByTestId('docop-saved')).toBeVisible();
			const kept = await capture(page, page.getByTestId('docop-max-upload'));
			const row = page.getByTestId('docop-tenants').locator('li').first();
			await row.locator('input').fill('0');
			await row.getByRole('button').click();
			const rowError = row.locator('[role="alert"]');
			await expect(rowError).toBeVisible();
			const zero = await capture(page, rowError);
			let fail = true;
			await page.route('**/api/v1/operator/dms/settings', async (route) => {
				if (route.request().method() !== 'GET' || !fail) return route.continue();
				return route.fulfill({ status: 500, contentType: 'application/problem+json', body: JSON.stringify({ type: 'about:blank', title: 'Fehler', status: 500, code: 'internal' }) });
			});
			await page.goto('/settings/modules');
			await expect(page.getByTestId('docop-retry')).toBeVisible();
			const loadError = await capture(page, page.getByTestId('docop-retry'));
			await compose(
				context,
				`dokument-einstellungen-zustaende-betreiber-${suffix}-${mode}.png`,
				`Betreiber: Sonderfälle der Karte „Dokumente der Installation“, ${viewport.width} px, ${modeWord}`,
				'Bild 1: Der übernommene Wert 50 000 000 Bytes steht als 47.68 MiB im Feld (rot); Speichern der Aufbewahrung ändert ihn nicht. Bild 2: Die Grenze 0 für einen Mandanten wird an dessen Zeile abgelehnt (rot). Bild 3: Schlägt das Laden fehl, steht eine Meldung da und „Erneut versuchen“ (rot).',
				[
					{ label: 'Übernommener Wert bleibt, nur die Aufbewahrung wurde gespeichert', png: kept },
					{ label: 'Grenze 0 je Mandant: Meldung an der Zeile (rot)', png: zero },
					{ label: 'Laden fehlgeschlagen: Meldung und „Erneut versuchen“ (rot)', png: loadError }
				],
				width
			);

			// 2. Accountant: read only, with the note who can change the values
			const invite = await context.request.post(`/api/v1/tenants/${s.memberships[0].tenant_id}/invitations`, { headers, data: { role: 'accountant' } });
			const { token } = (await invite.json()) as { token: string };
			await page.unroute('**/api/v1/operator/dms/settings');
			if (viewport.width < 1000) {
				await page.getByTestId('menu-toggle').click(); // phone: the sign-out button is in the drawer
				await page.getByTestId('drawer-logout').click();
			} else {
				await page.getByTestId('logout').click();
			}
			await page.goto(`/invite/${token}`);
			await page.getByLabel('Kennung').fill('buchhaltung');
			await page.getByLabel('Anzeigename').fill('Bea Buchhaltung');
			await page.getByRole('button', { name: 'Passkey anlegen' }).click();
			await expect(page).toHaveURL(/\/dashboard$/);
			await page.goto('/settings/documents');
			await expect(page.getByTestId('docset-readonly')).toBeVisible();
			const readOnly = await capture(page, page.getByTestId('docset-readonly'));
			await compose(
				context,
				`dokument-einstellungen-zustaende-buchhaltung-${suffix}-${mode}.png`,
				`Buchhaltung (nur Lesen): Einstellungen > Dokumente, ${viewport.width} px, ${modeWord}`,
				'Der rot umrandete Hinweis sagt, dass die Werte nur angesehen werden können und wer sie ändern darf; die Felder sind gesperrt, es gibt keinen Speichern-Knopf.',
				[{ label: 'Nur-Lesen-Ansicht mit Hinweis (rot), gesperrte Felder', png: readOnly }],
				width
			);
		});
	}
}
