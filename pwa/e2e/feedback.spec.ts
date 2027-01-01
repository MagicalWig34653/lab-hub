import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { mkdirSync } from 'node:fs';
import { createServer, type IncomingMessage } from 'node:http';
import type { AddressInfo } from 'node:net';
import type { Page } from '@playwright/test';
import { expect, test } from './systemprotokolle';
import { addVirtualAuthenticator } from './virtual-authenticator';

const setupToken = process.env.E2E_SETUP_TOKEN;
const shots = process.env.E2E_SCREENSHOT_DIR;

test.skip(process.env.E2E_SPEC !== 'e2e/feedback.spec.ts' || !setupToken, 'Needs a fresh hub database, SECRET_KEY and WEBHOOK_ALLOW_INTERNAL_TARGETS=true');

interface Card {
	title: string;
	description: string;
	pictures: Buffer[];
}

/** A stand-in for Todolino on loopback: consent page, keys, one project, cards and their attachments; its page shows the cards. */
async function startTodolino() {
	const cards = new Map<string, Card>();
	const codes = new Map<string, URLSearchParams>();
	const uploads = new Map<string, { card: string; checksum: string; data?: Buffer }>();
	let access = '';
	let url = '';
	let scope = '';
	const read = async (request: IncomingMessage) => {
		const parts: Buffer[] = [];
		for await (const part of request) parts.push(part as Buffer);
		return Buffer.concat(parts);
	};
	const escape = (text: string) => text.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);
	const server = createServer(async (request, response) => {
		const at = new URL(request.url ?? '/', url);
		const json = (value: unknown, status = 200) => response.writeHead(status, { 'Content-Type': 'application/json' }).end(JSON.stringify(value));
		const body = await read(request);
		if (at.pathname === '/oauth/register') return json({ client_id: 'client-1' }, 201);
		if (at.pathname === '/oauth/authorize') {
			const code = randomUUID();
			codes.set(code, at.searchParams);
			scope = at.searchParams.get('scope') ?? '';
			const back = new URL(at.searchParams.get('redirect_uri')!);
			back.search = new URLSearchParams({ code, state: at.searchParams.get('state')! }).toString();
			return response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' }).end(`<h1>Todolino (Testdouble)</h1><p>${escape(scope)}</p><a href="${escape(back.href)}">Erlauben</a>`);
		}
		if (at.pathname === '/oauth/token') {
			const form = new URLSearchParams(body.toString());
			const asked = codes.get(form.get('code') ?? '');
			const challenge = createHash('sha256').update(form.get('code_verifier') ?? '').digest('base64url');
			if (!asked || asked.get('code_challenge') !== challenge) return json({ error: 'invalid_grant' }, 400);
			codes.delete(form.get('code')!);
			access = randomUUID();
			return json({ access_token: access, refresh_token: randomUUID(), expires_in: 3600, token_type: 'Bearer' });
		}
		const upload = uploads.get(at.pathname.split('/')[3] ?? '');
		if (request.method === 'PUT' && upload) {
			upload.data = body;
			return response.writeHead(204).end();
		}
		if (at.pathname === '/mcp') {
			if (request.headers.authorization !== `Bearer ${access}`) return json({}, 401);
			const { params } = JSON.parse(body.toString()) as { params: { name: string; arguments: Record<string, string> } };
			const answer = (value: unknown) => json({ jsonrpc: '2.0', id: 1, result: { content: [{ type: 'text', text: JSON.stringify(value) }] } });
			const id = randomUUID();
			if (params.name === 'list_projects') return answer([{ id: '11111111-1111-4111-8111-111111111111', name: 'Rückmeldungen' }, { id: '22222222-2222-4222-8222-222222222222', name: 'Ideen' }]);
			if (params.name === 'create_task') {
				cards.set(id, { title: params.arguments.title, description: params.arguments.description, pictures: [] });
				return answer({ id });
			}
			if (params.name === 'begin_task_upload') {
				uploads.set(id, { card: params.arguments.taskID, checksum: params.arguments.checksum });
				return answer({ attachmentID: id, uploadURL: `${url}/v1/attachments/${id}/upload`, method: 'PUT', token: 'once' });
			}
			const done = uploads.get(params.arguments.attachmentID);
			if (!done?.data || createHash('sha256').update(done.data).digest('hex') !== done.checksum) return json({ jsonrpc: '2.0', id: 1, result: { isError: true, content: [{ type: 'text', text: 'upload_incomplete' }] } });
			cards.get(done.card)!.pictures.push(done.data);
			return answer({ status: 'complete' });
		}
		const list = [...cards.values()].map(
			(card) => `<article><h2>${escape(card.title)}</h2><pre>${escape(card.description)}</pre>${card.pictures.map((p) => `<img src="data:image/png;base64,${p.toString('base64')}">`).join('')}</article>`
		);
		response
			.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' })
			.end(`<title>Todolino (Testdouble)</title><style>body{font:16px system-ui;margin:2rem}article{border:1px solid #999;border-radius:12px;padding:1rem}pre{white-space:pre-wrap}img{max-width:100%;max-height:420px;border:1px solid #999}</style><h1>Todolino (Testdouble): Rückmeldungen</h1>${list.join('')}`);
	});
	server.listen(0, '127.0.0.1');
	await once(server, 'listening');
	url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
	return { url, cards, scope: () => scope, stop: () => server.close() };
}

const shot = async (page: Page, name: string) => {
	if (!shots) return;
	mkdirSync(shots, { recursive: true });
	await expect.poll(() => page.evaluate(() => document.getAnimations().length)).toBe(0);
	await page.screenshot({ path: `${shots}/${name}.png` });
};

test('the operator connects Todolino, somebody sends a marked picture, and it lies there as one card', async ({ context, page }) => {
	test.setTimeout(90_000);
	const todolino = await startTodolino();
	try {
		await page.emulateMedia({ reducedMotion: 'reduce' });
		await addVirtualAuthenticator(context, page);
		await page.goto('/setup');
		await page.getByLabel('Setup-Token').fill(setupToken!);
		await page.getByLabel('Kennung').fill('root');
		await page.getByLabel('Anzeigename').fill('Mara Muster');
		await page.getByRole('button', { name: 'Passkey anlegen und starten' }).click();
		await expect(page).toHaveURL(/\/dashboard$/);
		await expect(page.getByTestId('logout')).toBeVisible();
		await expect(page.getByTestId('feedback-open')).toHaveCount(0);

		await page.goto('/settings/feedback');
		await page.getByTestId('feedback-address').fill(todolino.url);
		await shot(page, '1-operator-off');
		await page.getByTestId('feedback-connect').click();
		await page.getByRole('link', { name: 'Erlauben' }).click();
		await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'choose');
		await expect(page).toHaveURL(/\/settings\/feedback$/);
		expect(todolino.scope().split(' ').sort()).toEqual(['attachments:write', 'projects:read', 'tasks:write']);
		await page.getByTestId('feedback-project').selectOption({ label: 'Rückmeldungen' });
		await page.getByTestId('feedback-project-save').click();
		await expect(page.getByTestId('feedback-state')).toHaveAttribute('data-state', 'on');
		await shot(page, '2-operator-on');

		await page.goto('/settings/members?q=Geheimer+Kunde');
		await page.getByTestId('feedback-open').click();
		await expect(page.getByTestId('feedback-picture')).toBeVisible();
		await page.getByTestId('feedback-message').fill('Hier fehlt mir eine Sortierung.');
		await page.getByTestId('feedback-edit').click();
		const surface = page.getByTestId('markup-surface');
		await surface.scrollIntoViewIfNeeded();
		const box = (await surface.boundingBox())!;
		const drag = async (x1: number, y1: number, x2: number, y2: number) => {
			await page.mouse.move(box.x + box.width * x1, box.y + box.height * y1);
			await page.mouse.down();
			await page.mouse.move(box.x + box.width * x2, box.y + box.height * y2, { steps: 4 });
			await page.mouse.up();
		};
		await drag(0.3, 0.2, 0.8, 0.4);
		await page.getByTestId('markup-cover').click();
		await drag(0.3, 0.6, 0.7, 0.75);
		await shot(page, '3-marking');
		await page.getByTestId('feedback-apply').click();
		await shot(page, '4-panel');
		await page.getByTestId('feedback-send').click();
		await expect(page.getByTestId('feedback-sent')).toBeVisible();

		expect(todolino.cards.size).toBe(1);
		const [card] = [...todolino.cards.values()];
		expect(card.description).toContain('Hier fehlt mir eine Sortierung.');
		expect(card.description).toContain('Mara Muster');
		expect(card.description).toContain('Mitglieder');
		expect(JSON.stringify([card.title, card.description])).not.toMatch(/Geheimer|settings|127\.0\.0\.1/);
		expect(card.pictures).toHaveLength(1);
		expect(card.pictures[0].subarray(1, 4).toString()).toBe('PNG');
		await page.goto(todolino.url);
		await expect(page.locator('img')).toBeVisible();
		await shot(page, '5-card-at-the-operator');
	} finally {
		todolino.stop();
	}
});
