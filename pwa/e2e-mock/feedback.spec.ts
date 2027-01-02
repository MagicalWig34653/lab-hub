import AxeBuilder from '@axe-core/playwright';
import { expect, test } from '../e2e/systemprotokolle';
import type { BrowserContext, Locator, Page } from '@playwright/test';
import { addVirtualAuthenticator } from '../e2e/virtual-authenticator';
import { MOCK_SETUP_TOKEN } from '../mock/api';

// Card E0C68776: feedback with a marked picture of the page. What the backend sends to Todolino is covered by FeedbackTests and pwa/e2e/feedback.spec.ts.
interface Card {
	message: string;
	page: string;
	device: boolean;
	picture: string | null;
}
const ON = { connected: true, project: 'p1', address: 'https://todolino.example.org' };

test.beforeEach(async ({ request }) => {
	expect((await request.post('/api/__mock/reset')).status()).toBe(204);
});

const mock = async (page: Page, change: object = {}) => (await (await page.request.post('/api/__mock/feedback', { data: change })).json()) as Card[];

async function bootstrap(page: Page, context: BrowserContext, change: object = ON) {
	await addVirtualAuthenticator(context, page);
	await mock(page, change);
	await page.goto('/setup');
	await page.getByLabel('Setup-Token').fill(MOCK_SETUP_TOKEN);
	await page.getByLabel('Kennung').fill('root');
	await page.getByLabel('Anzeigename').fill('Root');
	await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
	await expect(page).toHaveURL(/\/dashboard$/);
}

async function open(page: Page) {
	await page.getByTestId('feedback-open').click();
	await expect(page.getByTestId('feedback-picture')).toBeVisible();
}

async function expectFitsAndAccessible(page: Page) {
	await expect.poll(() => page.evaluate(() => document.getAnimations().filter((a) => a instanceof CSSTransition).length)).toBe(0);
	expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
	const result = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
	expect(result.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical').map((v) => v.id)).toEqual([]);
}

/** Draws from one point of the surface to another; both as a share of its size. */
async function drag(page: Page, surface: Locator, from: [number, number], to: [number, number]) {
	await surface.scrollIntoViewIfNeeded();
	// on a phone the picture is taller than the screen: the middle of the stroke goes to the middle of the screen
	await surface.evaluate((el, middle) => {
		const shown = el.getBoundingClientRect();
		el.closest('dialog')!.scrollTop += shown.top + shown.height * middle - innerHeight / 2;
	}, (from[1] + to[1]) / 2);
	const box = (await surface.boundingBox())!;
	await page.mouse.move(box.x + box.width * from[0], box.y + box.height * from[1]);
	await page.mouse.down();
	await page.mouse.move(box.x + box.width * ((from[0] + to[0]) / 2), box.y + box.height * ((from[1] + to[1]) / 2));
	await page.mouse.move(box.x + box.width * to[0], box.y + box.height * to[1]);
	await page.mouse.up();
}

/** Size and single pixels of a PNG (base64), points as a share of the size. */
const look = (page: Page, png: string, points: [number, number][]) =>
	page.evaluate(
		async ({ png, points }) => {
			const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
			const bitmap = await createImageBitmap(new Blob([bytes], { type: 'image/png' }));
			const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
			const to = canvas.getContext('2d')!;
			to.drawImage(bitmap, 0, 0);
			return {
				width: bitmap.width,
				height: bitmap.height,
				pixels: points.map(([x, y]) => [...to.getImageData(Math.floor(x * (bitmap.width - 1)), Math.floor(y * (bitmap.height - 1)), 1, 1).data])
			};
		},
		{ png, points }
	);

/** A picture of four coloured quarters to choose as own picture, with a text chunk as metadata. */
const quarters = (page: Page) =>
	page.evaluate(async () => {
		const canvas = new OffscreenCanvas(800, 600);
		const to = canvas.getContext('2d')!;
		for (const [color, x, y] of [['#ff0000', 0, 0], ['#00ff00', 400, 0], ['#0000ff', 0, 300], ['#ffff00', 400, 300]] as const) {
			to.fillStyle = color;
			to.fillRect(x, y, 400, 300);
		}
		const bytes = new Uint8Array(await (await canvas.convertToBlob({ type: 'image/png' })).arrayBuffer());
		return btoa(String.fromCharCode(...bytes));
	});

async function chooseQuarters(page: Page) {
	const png = Buffer.from(await quarters(page), 'base64');
	// a tEXt chunk right before IEND; the checksum is not looked at for this kind of chunk
	const text = Buffer.from('tEXtComment\0SECRET-METADATA');
	const size = Buffer.alloc(4);
	size.writeUInt32BE(text.length - 4);
	const withText = Buffer.concat([png.subarray(0, -12), size, text, Buffer.alloc(4), png.subarray(-12)]);
	const before = await page.getByTestId('feedback-picture').getAttribute('src');
	await page.getByTestId('feedback-file').setInputFiles({ name: 'customer-name.png', mimeType: 'image/png', buffer: withText });
	await expect(page.getByTestId('feedback-picture')).not.toHaveAttribute('src', before!);
}

const RED = [255, 0, 0, 255];
const GREEN = [0, 255, 0, 255];

test('without a connection there is no button; with one it is at the same place on every page', async ({ page, context }) => {
	await bootstrap(page, context, {});
	await expect(page.getByTestId('logout')).toBeVisible();
	await expect(page.getByTestId('feedback-open')).toHaveCount(0);

	await mock(page, ON);
	for (const size of [{ width: 1280, height: 800 }, { width: 1024, height: 768 }, { width: 820, height: 1180 }, { width: 390, height: 844 }, { width: 320, height: 640 }]) {
		await page.setViewportSize(size);
		const places = [];
		for (const path of ['/dashboard', '/settings/profile', '/settings/members', '/settings/feedback']) {
			await page.goto(path);
			const button = page.getByTestId('feedback-open');
			await expect(button).toBeVisible();
			const box = (await button.boundingBox())!;
			expect(Math.min(box.width, box.height)).toBeGreaterThanOrEqual(44);
			places.push([Math.round(box.x), Math.round(box.y)]);
			expect(await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth)).toBeLessThanOrEqual(0);
		}
		expect(new Set(places.map(String)).size).toBe(1);
	}
});

test('sends text and the picture of the page, and shows what goes along', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await expect(page.getByTestId('feedback-along')).toContainText('Start');
	await expect(page.getByTestId('feedback-along')).toContainText('Chrome auf dem Mac');
	await expectFitsAndAccessible(page);
	await page.getByTestId('feedback-device').uncheck();
	await expect(page.getByTestId('feedback-along')).not.toContainText('Chrome auf dem Mac');

	await page.getByTestId('feedback-send').click();
	await expect(page.getByText('Schreib kurz, worum es geht.')).toBeVisible();
	expect(await mock(page)).toHaveLength(0);

	await page.getByTestId('feedback-message').fill('Die Liste springt beim Laden.');
	const shown = await page.getByTestId('feedback-picture').evaluate(async (img: HTMLImageElement) => {
		const bytes = new Uint8Array(await new Promise<ArrayBuffer>((done) => {
			const canvas = document.createElement('canvas');
			canvas.width = img.naturalWidth;
			canvas.height = img.naturalHeight;
			canvas.getContext('2d')!.drawImage(img, 0, 0);
			done(canvas.getContext('2d')!.getImageData(0, 0, canvas.width, canvas.height).data.buffer as ArrayBuffer);
		}));
		return { width: img.naturalWidth, height: img.naturalHeight, colours: new Set(new Uint32Array(bytes.buffer)).size };
	});
	expect(shown.colours).toBeGreaterThan(20); // a page, not an empty area
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeFocused();
	const [card] = await mock(page);
	expect(card).toMatchObject({ message: 'Die Liste springt beim Laden.', page: 'Start', device: false });
	const sent = await look(page, card.picture!, [[0, 0]]);
	expect([sent.width, sent.height]).toEqual([shown.width, shown.height]);

	await page.getByTestId('feedback-done').click();
	await open(page);
	await expect(page.getByTestId('feedback-message')).toHaveValue('');
});

test('what is cut off or blacked out is not in the file, nor is its metadata', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await chooseQuarters(page);
	await page.getByTestId('feedback-message').fill('Hier');
	await page.getByTestId('feedback-edit').click();
	const surface = page.getByTestId('markup-surface');
	// keep the upper half: red and green; blue and yellow are cut off
	await page.getByTestId('markup-crop').click();
	await drag(page, surface, [0.001, 0.001], [0.999, 0.49]);
	// black out most of the green quarter
	await page.getByTestId('markup-cover').click();
	await drag(page, surface, [0.55, 0.05], [0.95, 0.45]);
	await page.getByTestId('feedback-apply').click();
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeVisible();

	const [card] = await mock(page);
	const file = Buffer.from(card.picture!, 'base64');
	expect(file.includes('SECRET-METADATA')).toBe(false);
	expect(file.includes('tEXt')).toBe(false);
	const sent = await look(page, card.picture!, [[0.2, 0.5], [0.52, 0.5], [0.75, 0.5]]);
	expect(sent.width).toBeGreaterThan(780);
	expect(sent.height).toBeLessThan(300);
	expect(sent.pixels[0]).toEqual(RED);
	expect(sent.pixels[1]).toEqual(GREEN);
	expect(sent.pixels[2]).toEqual([17, 17, 17, 255]);
	const colours = await page.evaluate(async (png) => {
		const bitmap = await createImageBitmap(new Blob([Uint8Array.from(atob(png), (c) => c.charCodeAt(0))]));
		const to = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d')!;
		to.drawImage(bitmap, 0, 0);
		const data = to.getImageData(0, 0, bitmap.width, bitmap.height).data;
		let blue = 0;
		let covered = 0;
		for (let i = 0; i < data.length; i += 4) {
			if (data[i + 2] - data[i] > 60) blue++; // grey is the rim of the covered area
			const x = (i / 4) % bitmap.width;
			const y = Math.floor(i / 4 / bitmap.width);
			if (x > bitmap.width * 0.57 && x < bitmap.width * 0.93 && y > bitmap.height * 0.15 && y < bitmap.height * 0.85 && data[i + 1] > 20) covered++;
		}
		return { blue, covered };
	}, card.picture!);
	expect(colours).toEqual({ blue: 0, covered: 0 });
});

test('marks with frame, arrow and freehand, takes back and can be used with the keyboard alone', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await page.getByTestId('feedback-edit').click();
	await expect(page.getByTestId('markup-frame')).toBeFocused();
	const surface = page.getByTestId('markup-surface');
	await expect(page.getByTestId('markup-undo')).toBeDisabled();
	for (const tool of ['frame', 'arrow', 'line']) {
		await page.getByTestId(`markup-${tool}`).click();
		await drag(page, surface, [0.3, 0.3], [0.6, 0.6]);
		await expect(page.getByTestId('markup-undo')).toBeEnabled();
	}
	for (let i = 0; i < 3; i++) await page.getByTestId('markup-undo').click();
	await expect(page.getByTestId('markup-undo')).toBeDisabled();
	await expectFitsAndAccessible(page);

	// keyboard: black out an area, without the mouse
	await page.getByTestId('markup-cover').focus();
	await page.keyboard.press('Enter');
	await surface.focus();
	await page.keyboard.press('Enter');
	for (let i = 0; i < 3; i++) await page.keyboard.press('Shift+ArrowRight');
	for (let i = 0; i < 3; i++) await page.keyboard.press('Shift+ArrowDown');
	await page.keyboard.press('Enter');
	await expect(page.getByTestId('markup-undo')).toBeEnabled();
	// Escape while drawing ends only the drawing; afterwards it asks before marks are lost
	await page.keyboard.press('Enter');
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('feedback-leave')).toBeHidden();
	await page.keyboard.press('Escape');
	await expect(page.getByTestId('feedback-leave')).toBeVisible();
	await page.keyboard.press('Escape');
	await page.getByTestId('feedback-apply').focus();
	await page.keyboard.press('Enter');
	await expect(page.getByTestId('feedback-edit')).toBeFocused();
	await page.getByTestId('feedback-message').fill('Tastatur');
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeVisible();
	const [card] = await mock(page);
	expect((await look(page, card.picture!, [[0.54, 0.54]])).pixels[0]).toEqual([17, 17, 17, 255]);
});

test('cutting by the corners and back to the whole picture', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await chooseQuarters(page);
	await page.getByTestId('feedback-edit').click();
	const surface = page.getByTestId('markup-surface');
	await page.getByTestId('markup-crop').click();
	await drag(page, surface, [0.1, 0.1], [0.5, 0.5]);
	const corner = page.getByTestId('markup-corner-se');
	const from = (await corner.boundingBox())!;
	const area = (await surface.boundingBox())!;
	await page.mouse.move(from.x + from.width / 2, from.y + from.height / 2);
	await page.mouse.down();
	await page.mouse.move(area.x + area.width * 0.9, area.y + area.height * 0.9);
	await page.mouse.up();
	await page.getByTestId('feedback-apply').click();
	const size = () => page.getByTestId('feedback-picture').evaluate((img: HTMLImageElement) => img.decode().then(() => [img.naturalWidth, img.naturalHeight]));
	const [width, height] = await size();
	expect(Math.abs(width - 640)).toBeLessThan(12);
	expect(Math.abs(height - 480)).toBeLessThan(12);
	await page.getByTestId('feedback-edit').click();
	await page.getByTestId('markup-crop').click();
	await page.getByTestId('markup-whole').click();
	await page.getByTestId('feedback-apply').click();
	await expect.poll(size).toEqual([800, 600]);
});

test('the picture can be left out', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await page.getByTestId('feedback-leave-out').click();
	await expect(page.getByTestId('feedback-left-out')).toBeVisible();
	await page.getByTestId('feedback-message').fill('Nur Text');
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeVisible();
	expect((await mock(page))[0].picture).toBeNull();
});

test('a picture that did not arrive is sent again without a second card', async ({ page, context }) => {
	await bootstrap(page, context, { ...ON, trouble: { on: 'picture', code: 'feedback_image_failed' } });
	await open(page);
	await page.getByTestId('feedback-message').fill('Mit Bild');
	await page.getByTestId('feedback-send').click();
	const missing = page.getByTestId('feedback-picture-missing');
	await expect(missing).toContainText('Dein Text ist angekommen, das Bild noch nicht.');
	// said once; the reference stands there as with every error of the server
	await expect(page.getByTestId('error-banner')).toHaveCount(0);
	await expect(missing).toBeFocused();
	const reference = page.getByTestId('feedback-reference');
	await expect(reference).toHaveText(/^\(Referenz: [0-9a-f-]{36}\)$/);
	const first = await reference.textContent();
	await page.getByTestId('feedback-send').click();
	await expect(reference).not.toHaveText(first!);
	await expect(missing).toBeFocused();
	await expectFitsAndAccessible(page);
	// another reason is still named
	await mock(page, { trouble: { on: 'picture', code: 'payload_too_large', status: 413 } });
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('error-banner')).toBeVisible();
	await expect(reference).toHaveCount(0);
	await mock(page, { trouble: null });
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeVisible();
	const cards = await mock(page);
	expect(cards).toHaveLength(1);
	expect(cards[0].picture).not.toBeNull();
});

test('the text stays when nothing arrived, over closing and a reload', async ({ page, context }) => {
	await bootstrap(page, context, { ...ON, trouble: { on: 'message', code: 'todolino_unreachable' } });
	await open(page);
	await page.getByTestId('feedback-message').fill('Das soll bleiben');
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('error-banner')).toContainText('Es wurde nichts gesendet');
	await page.getByTestId('feedback-cancel').click();
	await page.reload();
	await open(page);
	await expect(page.getByTestId('feedback-message')).toHaveValue('Das soll bleiben');
});

test('the begun text outlives the end of the sign-in, but not a sign-out', async ({ page, context }) => {
	await bootstrap(page, context);
	await open(page);
	await page.getByTestId('feedback-message').fill('Angefangen');
	await context.clearCookies({ name: 'lh_session' });
	await page.getByTestId('feedback-send').click();
	await expect(page).toHaveURL(/\/login/);
	await page.getByRole('button', { name: /Passkey/ }).first().click();
	await expect(page.getByTestId('feedback-message')).toHaveValue('Angefangen');
	await expect(page.getByTestId('feedback-picture')).toBeVisible();

	await page.getByTestId('feedback-cancel').click();
	await page.getByTestId('logout').click();
	await expect(page).toHaveURL(/\/login/);
	expect(await page.evaluate(() => sessionStorage.getItem('lh.feedback'))).toBeNull();
});

test('a page that cannot be copied says why and takes an own picture', async ({ page, context }) => {
	await bootstrap(page, context);
	await page.evaluate(() => {
		HTMLCanvasElement.prototype.toBlob = () => {
			throw new Error('blocked');
		};
	});
	await page.getByTestId('feedback-open').click();
	await expect(page.getByTestId('feedback-problem')).toContainText('konnte die Seite nicht abbilden');
	await expect(page.getByTestId('feedback-choose')).toBeVisible();
	await page.getByTestId('feedback-file').setInputFiles({ name: 'a.png', mimeType: 'image/png', buffer: Buffer.from('no picture') });
	await expect(page.getByTestId('feedback-problem')).toContainText('lässt sich nicht öffnen');
	await page.getByTestId('feedback-message').fill('Ohne Bild geht es auch');
	await page.getByTestId('feedback-send').click();
	await expect(page.getByTestId('feedback-sent')).toBeVisible();
});

test('the operator connects, chooses the project and disconnects', async ({ page, context }) => {
	await bootstrap(page, context, {});
	await page.goto('/settings/feedback');
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'off');
	await expectFitsAndAccessible(page);
	await page.getByTestId('feedback-address').fill('http://todolino.example.org');
	await page.getByTestId('feedback-connect').click();
	await expect(page.getByTestId('feedback-address-error')).toContainText('https://');
	await page.getByTestId('feedback-address').fill('https://todolino.example.org');
	await page.getByTestId('feedback-connect').click();
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'choose');
	await expect(page).toHaveURL(/\/settings\/feedback$/); // neither code nor state stays in the address
	await expect(page.getByTestId('feedback-open')).toHaveCount(0);
	await page.getByTestId('feedback-project').selectOption('p2');
	await page.getByTestId('feedback-project-save').click();
	await expect(page.getByTestId('feedback-state')).toContainText('Ideen');
	await expect(page.getByTestId('feedback-open')).toBeVisible();
	await expectFitsAndAccessible(page);

	await page.getByTestId('feedback-disconnect').click();
	await page.getByTestId('feedback-disconnect-confirm-confirm').click();
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'off');
	await expect(page.getByTestId('feedback-open')).toHaveCount(0);
});

test('the operator sees an expired and an unreachable Todolino', async ({ page, context }) => {
	await bootstrap(page, context, { ...ON, ended: true });
	await page.goto('/settings/feedback');
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'ended');
	await expect(page.getByTestId('feedback-connect')).toBeVisible();
	await mock(page, { ended: false, unreachable: true });
	await page.reload();
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'unreachable');
	await mock(page, { unreachable: false });
	await page.getByTestId('feedback-check').click();
	await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'on');
	await page.goto('/settings/feedback?error=access_denied&state=x');
	await expect(page.getByTestId('error-banner')).toContainText('Das Verbinden hat nicht geklappt');
});

const PHONE = { width: 390, height: 844 };

test('on a phone the button takes nothing away from the company name', async ({ page, context }) => {
	await bootstrap(page, context, { connected: false });
	for (const width of [390, 360]) {
		await page.setViewportSize({ width, height: 844 });
		await mock(page, { connected: false, project: null });
		await page.reload();
		await expect(page.getByTestId('tenant-switch')).toBeVisible();
		await expect(page.getByTestId('feedback-open')).toHaveCount(0);
		const before = (await page.getByTestId('tenant-switch').boundingBox())!.width;
		await mock(page, ON);
		await page.reload();
		const button = page.getByRole('button', { name: 'Rückmeldung geben', exact: true });
		await expect(button).toBeVisible();
		expect((await page.getByTestId('tenant-switch').boundingBox())!.width).toBeCloseTo(before, 0);
		const box = (await button.boundingBox())!;
		expect(Math.min(box.width, box.height)).toBeGreaterThanOrEqual(44);
	}
});

test('sending is in view without scrolling and covers nothing that has the focus', async ({ page, context }) => {
	await bootstrap(page, context);
	const send = page.getByTestId('feedback-send');
	for (const size of [{ width: 1280, height: 800 }, { width: 820, height: 1180 }, PHONE, { width: 320, height: 640 }]) {
		await page.setViewportSize(size);
		await open(page);
		await expect(page.getByTestId('feedback-along')).toBeVisible();
		await expect(send).toBeInViewport({ ratio: 1 });
		await page.getByTestId('feedback-choose').focus();
		await page.keyboard.press('Tab');
		const device = page.getByTestId('feedback-device');
		await expect(device).toBeFocused();
		const top = (await page.getByTestId('feedback-footer').boundingBox())!.y;
		const box = (await device.boundingBox())!;
		expect(box.y + box.height).toBeLessThanOrEqual(top);
		// at the very end the last sentence stands above the bar
		await page.getByTestId('feedback').evaluate((el) => el.scrollTo(0, el.scrollHeight));
		const last = (await page.getByTestId('feedback-where').boundingBox())!;
		expect(last.y + last.height).toBeLessThanOrEqual((await page.getByTestId('feedback-footer').boundingBox())!.y);
		await page.getByTestId('feedback-cancel').click();
	}
});

test('the keyboard hint shows only where there is a keyboard', async ({ page, context, browser, baseURL }) => {
	const hint = (on: Page) => on.locator('#image-markup-help');
	await bootstrap(page, context);
	await open(page);
	await page.getByTestId('feedback-edit').click();
	await expect(hint(page)).toBeVisible();
	await page.setViewportSize(PHONE);
	await expect(hint(page)).toBeHidden();
	const touch = await browser.newContext({ baseURL, locale: 'de-DE', hasTouch: true, isMobile: true, viewport: { width: 820, height: 1180 }, storageState: await context.storageState() });
	const tablet = await touch.newPage();
	await tablet.goto('/dashboard');
	await open(tablet);
	await tablet.getByTestId('feedback-edit').click();
	await expect(tablet.getByTestId('markup-surface')).toBeVisible();
	await expect(hint(tablet)).toBeHidden();
	await touch.close();
});

test.describe('on a phone', () => {
	test.use({ viewport: PHONE, hasTouch: true, isMobile: true });
	const SIZES = [PHONE, { width: 390, height: 664 }, { width: 360, height: 640 }, { width: 320, height: 568 }];

	test('everything to do with the picture is in view without scrolling', async ({ page, context }) => {
		await bootstrap(page, context);
		const inView = async () => {
			expect(await page.getByTestId('feedback').evaluate((el) => el.scrollTop)).toBe(0);
			const bar = (await page.getByTestId('feedback-footer').boundingBox())!.y;
			for (const id of ['feedback-edit', 'feedback-leave-out', 'feedback-choose']) {
				await expect(page.getByTestId(id)).toBeInViewport({ ratio: 1 });
				const box = (await page.getByTestId(id).boundingBox())!;
				expect(box.y + box.height).toBeLessThanOrEqual(bar);
			}
			for (const id of ['feedback-edit', 'feedback-leave-out', 'feedback-choose']) expect((await page.getByTestId(id).boundingBox())!.height).toBeGreaterThanOrEqual(44);
		};
		for (const size of SIZES) {
			await page.setViewportSize(size);
			await open(page);
			await expect(page.getByTestId('feedback-along')).toBeVisible();
			await inView();
			await expectFitsAndAccessible(page);
			await page.getByTestId('feedback-cancel').click();
		}
		await mock(page, { trouble: { on: 'picture', code: 'feedback_image_failed' } });
		await page.setViewportSize(SIZES[1]);
		await open(page);
		await page.getByTestId('feedback-message').fill('Mit Bild');
		await page.getByTestId('feedback-send').click();
		await expect(page.getByTestId('feedback-reference')).toBeVisible();
		await inView();
	});

	test('the picture to mark has the full width; one finger marks, two fingers move it', async ({ page, context }) => {
		await bootstrap(page, context);
		const surface = page.getByTestId('markup-surface');
		const dialog = page.getByTestId('feedback');
		for (const size of SIZES) {
			await page.setViewportSize(size);
			await open(page);
			await page.getByTestId('feedback-edit').click();
			// all but the 16 px at each side of the panel and its border
			expect((await surface.boundingBox())!.width).toBeGreaterThanOrEqual(size.width - 36);
			await expectFitsAndAccessible(page);
			await page.getByTestId('feedback-cancel').click();
			await page.getByTestId('feedback-cancel').click();
		}
		await page.setViewportSize(PHONE);
		await open(page);
		await page.getByTestId('feedback-edit').click();
		await expect(page.getByTestId('markup-touch-help')).toBeVisible();
		const cdp = await context.newCDPSession(page);
		const touch = (type: 'touchStart' | 'touchMove' | 'touchEnd', ...points: [number, number][]) =>
			cdp.send('Input.dispatchTouchEvent', { type, touchPoints: points.map(([x, y], id) => ({ x, y, id })) });
		const undo = page.getByTestId('markup-undo');
		await touch('touchStart', [120, 600]);
		await touch('touchStart', [120, 600], [240, 600]);
		for (const y of [550, 500, 450, 400, 350, 300]) await touch('touchMove', [120, y], [240, y]);
		await touch('touchEnd');
		await expect.poll(() => dialog.evaluate((el) => el.scrollTop)).toBeGreaterThan(150);
		await expect(undo).toBeDisabled();
		// the lower edge of the picture can be reached
		await dialog.evaluate((el) => el.scrollTo(0, el.scrollHeight));
		const shown = (await surface.boundingBox())!;
		expect(shown.y + shown.height).toBeLessThanOrEqual((await page.getByTestId('feedback-edit-footer').boundingBox())!.y);
		await touch('touchStart', [100, 300]);
		for (const y of [340, 380, 420]) await touch('touchMove', [100 + y / 4, y]);
		await touch('touchEnd');
		await expect(undo).toBeEnabled();
	});
});

test('the operator sees that the project is missing', async ({ page, context }) => {
	await bootstrap(page, context, { ...ON, project: null });
	await page.goto('/settings/feedback');
	const state = page.getByTestId('feedback-state');
	await expect(state).toHaveAttribute('data-state', 'choose');
	await expect(page.getByTestId('feedback-project')).toBeVisible();
	await mock(page, { empty: true });
	await page.reload();
	await expect(state).toHaveAttribute('data-state', 'none');
	await expect(page.getByTestId('feedback-project')).toHaveCount(0);
	await expect(page.getByTestId('feedback-disconnect')).toBeVisible();
});

// Pictures of the real screens for the card; FEEDBACK_SHOTS names the directory.
for (const [name, size] of [['desktop', { width: 1280, height: 800 }], ['tablet', { width: 820, height: 1180 }], ['phone', { width: 390, height: 844 }]] as const) {
	for (const scheme of ['light', 'dark'] as const) test.describe(`${name} ${scheme}`, () => {
		test.use({ viewport: size, colorScheme: scheme, hasTouch: name !== 'desktop', isMobile: name !== 'desktop' });
		const shooter = (page: Page) => async (state: string) => {
			await expect.poll(() => page.evaluate(() => document.getAnimations().length)).toBe(0);
			if (process.env.FEEDBACK_SHOTS) await page.screenshot({ path: `${process.env.FEEDBACK_SHOTS}/${state}-${name}-${scheme}.png` });
		};
		test(`fits ${name} ${scheme}: button, panel, marking, operator page`, async ({ page, context }) => {
			const shot = shooter(page);
			await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' });
			await bootstrap(page, context);
			await page.goto('/settings/appearance');
			await expect(page.getByTestId('feedback-open')).toBeVisible();
			await shot('1-page');
			await open(page);
			await page.getByTestId('feedback-message').fill('Die Farbe für den Akzent finde ich schwer zu finden.');
			await expect(page.getByTestId('feedback-along')).toBeVisible();
			await expectFitsAndAccessible(page);
			await shot('2-panel');
			await page.getByTestId('feedback').evaluate((el) => el.scrollTo(0, el.scrollHeight));
			await shot('2b-panel-end');
			await page.getByTestId('feedback-edit').scrollIntoViewIfNeeded();
			await page.getByTestId('feedback-edit').click();
			const surface = page.getByTestId('markup-surface');
			await drag(page, surface, [0.3, 0.2], [0.8, 0.4]);
			await page.getByTestId('markup-arrow').click();
			await drag(page, surface, [0.85, 0.7], [0.6, 0.42]);
			await page.getByTestId('markup-cover').click();
			await drag(page, surface, [0.3, 0.75], [0.7, 0.85]);
			await expectFitsAndAccessible(page);
			await shot('3-marking-end');
			await page.getByTestId('feedback').evaluate((el) => el.scrollTo(0, 0));
			await shot('3-marking');
			await page.getByTestId('feedback-apply').click();
			await page.getByTestId('feedback-send').click();
			await expect(page.getByTestId('feedback-sent')).toBeVisible();
			await shot('4-sent');
			await page.getByTestId('feedback-done').click();
			await mock(page, { trouble: { on: 'picture', code: 'feedback_image_failed' } });
			await open(page);
			await page.getByTestId('feedback-message').fill('Noch eine');
			await page.getByTestId('feedback-send').click();
			await expect(page.getByTestId('feedback-picture-missing')).toBeVisible();
			await expect(page.getByTestId('feedback-reference')).toBeVisible();
			await expect(page.getByRole('heading', { name: 'Rückmeldung geben' })).toBeInViewport({ ratio: 1 });
			await shot('4b-picture-missing');
			await page.getByTestId('feedback-cancel').click();
			await mock(page, { connected: false, project: null, trouble: null });
			await page.goto('/settings/feedback');
			await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'off');
			await shot('5-operator-off');
			await mock(page, ON);
			await page.goto('/settings/feedback');
			await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'on');
			await expectFitsAndAccessible(page);
			await shot('5-operator');
		});

		test(`fits ${name} ${scheme}: cutting, no picture of the page, operator page in trouble`, async ({ page, context }) => {
			const shot = shooter(page);
			await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' });
			await bootstrap(page, context);
			await page.goto('/settings/appearance');
			await open(page);
			await page.getByTestId('feedback-edit').click();
			await page.getByTestId('markup-crop').click();
			await drag(page, page.getByTestId('markup-surface'), [0.2, 0.15], [0.85, 0.6]);
			await expect(page.getByTestId('markup-cut')).toBeVisible();
			await expect(page.getByTestId('markup-corner-se')).toBeVisible();
			// nothing disappears behind the bar with the button
			const bar = (await page.getByTestId('feedback-edit-footer').boundingBox())!.y;
			// on a phone the picture has the full width and is moved with two fingers
			await page.getByTestId('feedback').evaluate((el) => el.scrollTo(0, 0));
			for (const part of [page.getByTestId('markup-whole'), ...(name === 'phone' ? [] : [page.getByTestId('markup-surface')]), page.locator('#image-markup-help')]) {
				const box = await part.boundingBox();
				if (box) expect(box.y + box.height).toBeLessThanOrEqual(bar);
			}
			await expectFitsAndAccessible(page);
			await shot('3b-cutting');
			await page.evaluate(() => {
				HTMLCanvasElement.prototype.toBlob = () => {
					throw new Error('blocked');
				};
			});
			await page.getByTestId('feedback-cancel').click();
			await page.getByTestId('feedback-leave').getByRole('button', { name: 'Verwerfen' }).click();
			await page.getByTestId('feedback-cancel').click();
			await page.getByTestId('feedback-open').click();
			await expect(page.getByTestId('feedback-problem')).toBeVisible();
			await expect(page.getByTestId('feedback-along')).toBeVisible();
			await expectFitsAndAccessible(page);
			await shot('2c-no-capture');
			await page.getByTestId('feedback-cancel').click();
			for (const [state, change] of [['choose', { project: null }], ['none', { project: null, empty: true }], ['ended', { ...ON, empty: false, ended: true }], ['unreachable', { ended: false, unreachable: true }]] as const) {
				await mock(page, change);
				await page.goto('/settings/feedback');
				await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', state);
				await expectFitsAndAccessible(page);
				await shot(`5-operator-${state}`);
			}
		});
	});
}
