import AxeBuilder from '@axe-core/playwright';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';
import { webhookPictures } from './webhook-pictures';

const setupToken = process.env.E2E_SETUP_TOKEN;

test.skip(process.env.E2E_SPEC !== 'e2e/webhook-https.spec.ts' || !setupToken,
	'Needs a fresh hub database and the default webhook policy');

// AK-K7-4: a valid HTTP address is denied by policy, with an actionable error at the field.
test('connecting a service explains why HTTPS is required and who can allow HTTP', async ({ context, page }) => {
	test.setTimeout(35_000);
	await addVirtualAuthenticator(context, page);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(setupToken!);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Mara Muster');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);

	await page.goto('/settings/webhooks');
	await expect(page.getByText('Noch keine Dienste verbunden.')).toBeVisible();
	await page.getByRole('button', { name: 'Dienst verbinden' }).click();
	const dialog = page.getByRole('dialog', { name: 'Dienst verbinden' });
	const address = dialog.getByLabel('Zieladresse');
	const plainHTTP = 'http://ablage.example.org/hub';
	await address.fill(plainHTTP);
	const event = dialog.getByRole('checkbox', { name: 'Rechnung abgeschlossen' });
	await event.check();
	const submit = dialog.getByRole('button', { name: 'Verbinden', exact: true });
	await submit.click();

	await expect(address).toHaveAccessibleDescription(/HTTPS nötig.*die Person, die den Hub betreibt/);
	await expect(address).toBeFocused();
	await expect.poll(() => address.evaluate((input) => getComputedStyle(input).backgroundSize.split(',')[1].trim())).toBe('0px 0px');
	await expect(submit).not.toHaveAttribute('data-done', 'ok');
	await expect(address).toHaveValue(plainHTTP);
	await expect(event).toBeChecked();
	const accessibility = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(accessibility.violations.filter(({ impact }) => impact === 'serious' || impact === 'critical').map(({ id }) => id)).toEqual([]);
	await webhookPictures(page, 'https-erforderlich');

	await address.fill('https://ablage.example.org/hub');
	await expect(dialog.getByRole('alert')).toHaveCount(0);
	await submit.click();
	await expect(page.getByRole('dialog', { name: 'Signaturgeheimnis sichern' })).toBeVisible();
});
