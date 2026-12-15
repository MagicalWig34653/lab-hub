// E2E-SYSTEMPROTOKOLLE (Karte 71E3020A): mailto:/tel:/sms: werden im Browser abgefangen, auch in selbst geöffneten
// Kontexten, und ein Test, der sie auslöst, ohne die Adresse zu prüfen, schlägt fehl.
import { expect, test } from '../e2e/systemprotokolle';

const links = ['mailto:info@example.invalid', 'tel:+490000000', 'sms:+490000000'];

async function klickeAlle(page: import('@playwright/test').Page) {
	await page.goto('/login');
	for (const href of links) {
		await page.evaluate((h) => {
			const a = document.createElement('a');
			a.href = h;
			a.textContent = h;
			document.body.prepend(a);
		}, href);
		await page.getByRole('link', { name: href }).click();
	}
}

test('AK-71E3-1: mailto/tel/sms werden abgefangen und prüfbar gemeldet', async ({ page, systemprotokolle }) => {
	await klickeAlle(page);
	await expect.poll(() => systemprotokolle.length).toBe(links.length);
	expect(systemprotokolle.splice(0)).toEqual(links);
});

test('AK-71E3-2: auch ein selbst geöffneter Kontext ist abgedeckt', async ({ browser, baseURL, systemprotokolle }) => {
	const context = await browser.newContext({ baseURL });
	await klickeAlle(await context.newPage());
	await expect.poll(() => systemprotokolle.length).toBe(links.length);
	systemprotokolle.length = 0;
	await context.close();
});

test('AK-71E3-3: ungeprüft ausgelöst lässt den Test fehlschlagen', async ({ page }) => {
	test.fail();
	await klickeAlle(page);
});
