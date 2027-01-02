import { createHash, randomUUID } from 'node:crypto';
import type { DmsContext } from './dms.ts';

/** Mock of the invoice layout routes (contracts/openapi.yaml: invoice/layouts, layout-assignments/invoice, previews) with the rules the page depends on. Synthetic data only. */
interface MockLayout {
	id: string;
	tenant: string;
	name: string;
	version: number;
	logo: string | null;
	fonts: Record<string, string | null>;
	file: Buffer;
	created_at: string;
}
const USES = [
	{ area: 'letterhead', name: 'Beispiel-300', substitute: 'Nunito Sans' },
	{ area: 'document', name: 'Beispiel-Light', substitute: 'Roboto' }
];

/** One white page with a few words, so that the browser really shows a PDF. */
function samplePdf(): Buffer {
	const text = 'BT /F1 22 Tf 60 760 Td (RECHNUNG) Tj /F1 11 Tf 0 -40 Td (Vorschau mit erfundenen Daten) Tj ET';
	const objects = [
		'<</Type/Catalog/Pages 2 0 R>>', '<</Type/Pages/Kids[3 0 R]/Count 1>>',
		'<</Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>',
		`<</Length ${text.length}>>\nstream\n${text}\nendstream`, '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>'
	];
	let out = '%PDF-1.4\n';
	const offsets = objects.map((body, i) => {
		const at = out.length;
		out += `${i + 1} 0 obj\n${body}\nendobj\n`;
		return at;
	});
	const xref = out.length;
	out += `xref\n0 6\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}trailer\n<</Size 6/Root 1 0 R>>\nstartxref\n${xref}\n%%EOF\n`;
	return Buffer.from(out, 'latin1');
}

export function createLayoutsMock() {
	let layouts: MockLayout[] = [];
	let fonts: { tenant: string; sha256: string; label: string; size: number }[] = [];
	const chosen = new Map<string, string>();
	const standard = new Map<string, { version: number; logo: string | null }>();
	const previews = new Map<string, number>();
	const logos = new Map<string, { type: string; data: Buffer }>();
	const sha = (b: Buffer) => createHash('sha256').update(b).digest('hex');

	const startPreview = () => {
		const preview = randomUUID();
		previews.set(preview, 0);
		return { id: preview, status: 'pending', expires_at: new Date(Date.now() + 15 * 60_000).toISOString() };
	};

	const standardView = (tenant: string) => {
		const s = standard.get(tenant) ?? { version: 0, logo: null };
		return { version: s.version, logo_sha256: s.logo, is_default: !chosen.has(tenant) };
	};

	const view = (l: MockLayout) => ({
		id: l.id, name: l.name, is_default: chosen.get(l.tenant) === l.id, version: l.version, version_id: `${l.id}-${l.version}`,
		created_at: l.created_at, updated_at: l.created_at, version_created_at: l.created_at,
		params: {
			schema: 2, document_kind: 'invoice', hidden: [], logo_place: true, logo_sha256: l.logo, warnings: [],
			fonts: USES.map((u) => {
				const own = l.fonts[`${u.area}:${u.name}`] ?? null;
				return { ...u, sha256: own, label: fonts.find((f) => f.sha256 === own)?.label ?? null };
			})
		}
	});

	function handle(ctx: DmsContext): boolean {
		const [, resource, id, action] = ctx.parts;
		const need = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const refuse = (field: string, code: string) => {
			ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field, code }] });
			return true;
		};
		const send = (status: number, body?: unknown) => {
			ctx.send(status, body);
			return true;
		};
		if (resource === 'previews') {
			const polls = previews.get(id) ?? ctx.fail(404, 'not_found', 'Nicht gefunden');
			previews.set(id, polls + 1);
			// the first look comes too early, like with the real worker
			if (polls === 0) ctx.fail(409, 'render_pending', 'In Arbeit');
			ctx.sendRaw(200, samplePdf(), { 'content-type': 'application/pdf', 'cache-control': 'private, no-store' });
			return true;
		}
		if (resource === 'layout-assignments' && id === 'invoice' && ctx.method === 'PUT') {
			need('invoice.master.manage');
			const wanted = ctx.json.layout_id as string | null;
			if (wanted === null) chosen.delete(ctx.tenantId);
			else if (layouts.some((l) => l.id === wanted && l.tenant === ctx.tenantId)) chosen.set(ctx.tenantId, wanted);
			else return refuse('layout_id', 'not_found');
			return send(200, { items: wanted ? [{ document_kind: 'invoice', series_id: null, layout_id: wanted }] : [] });
		}
		if (resource !== 'layouts') return false;
		need(ctx.method === 'GET' || action === 'preview' ? 'invoice.master.read' : 'invoice.master.manage');
		const mine = layouts.filter((l) => l.tenant === ctx.tenantId);
		if (!id) return send(200, { items: mine.map(view), standard: standardView(ctx.tenantId) });
		if (id === 'standard') {
			if (action === 'preview') return send(202, startPreview());
			if (ctx.method === 'PATCH') {
				const logo = ctx.json.logo_sha256 as string | null, before = standard.get(ctx.tenantId) ?? { version: 0, logo: null };
				if (logo !== before.logo) standard.set(ctx.tenantId, { version: before.version + 1, logo });
			}
			return send(200, standardView(ctx.tenantId));
		}
		if (id === 'import') {
			let name = '';
			try {
				const file = JSON.parse(ctx.raw.toString('utf8'));
				if (file.format === 'lab.layout') name = file.name;
			} catch {
				// not a layout
			}
			if (!name) return refuse('file', 'not_a_layout');
			for (let n = 2, base = name; mine.some((l) => l.name === name); n++) name = `${base} (${n})`;
			const layout: MockLayout = { id: randomUUID(), tenant: ctx.tenantId, name, version: 1, logo: null, fonts: {}, file: ctx.raw, created_at: new Date().toISOString() };
			layouts.push(layout);
			return send(201, view(layout));
		}
		// a JPEG with four colours (print file) is refused like on the server
		if (id === 'logos' && ctx.headers['content-type'] === 'image/jpeg' && ctx.raw.includes(Buffer.from('CMYK'))) return refuse('logo', 'cmyk');
		if (id === 'logos' && ctx.method === 'GET') {
			const logo = logos.get(action) ?? ctx.fail(404, 'not_found', 'Nicht gefunden');
			ctx.sendRaw(200, logo.data, { 'content-type': logo.type, 'x-content-type-options': 'nosniff', 'content-security-policy': "default-src 'none'; sandbox" });
			return true;
		}
		if (id === 'logos' && ctx.raw.includes(Buffer.from('<text'))) return refuse('logo', 'text');
		if (id === 'logos') {
			// a PDF is shown as the SVG the worker makes of it
			const type = ctx.headers['content-type'] as string;
			const drawn = Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 120" width="300" height="120"><rect width="120" height="120" fill="#123a5a"/></svg>');
			logos.set(sha(ctx.raw), type === 'application/pdf' ? { type: 'image/svg+xml', data: drawn } : { type, data: ctx.raw });
		}
		if (id === 'logos') return send(201, { sha256: sha(ctx.raw), content_type: ctx.headers['content-type'], width: 1, height: 1, size: ctx.raw.length });
		if (id === 'fonts') {
			const own = fonts.filter((f) => f.tenant === ctx.tenantId);
			if (ctx.method === 'GET') return send(200, { items: own.map(({ tenant: _, ...f }) => f) });
			if (ctx.method === 'POST') {
				if (ctx.raw.readUInt32BE(0) !== 0x00010000) return refuse('font', 'invalid');
				const font = { tenant: ctx.tenantId, sha256: sha(ctx.raw), label: 'Beispiel Regular', size: ctx.raw.length };
				if (!own.some((f) => f.sha256 === font.sha256)) fonts.push(font);
				return send(201, { sha256: font.sha256, label: font.label, size: font.size });
			}
			if (mine.some((l) => Object.values(l.fonts).includes(action))) ctx.fail(409, 'conflict', 'In Verwendung');
			fonts = fonts.filter((f) => f.sha256 !== action);
			return send(204);
		}
		const layout = mine.find((l) => l.id === id) ?? ctx.fail(404, 'not_found', 'Nicht gefunden');
		if (action === 'export') {
			ctx.sendRaw(200, layout.file, { 'content-type': 'application/json', 'content-disposition': 'attachment; filename="layout.taxlayout"' });
			return true;
		}
		if (action === 'preview') return send(202, startPreview());
		if (ctx.method === 'DELETE') {
			layouts = layouts.filter((l) => l !== layout);
			if (chosen.get(ctx.tenantId) === layout.id) chosen.delete(ctx.tenantId);
			return send(204);
		}
		if (ctx.method === 'PATCH') {
			const body = ctx.json as { name?: string; logo_sha256?: string | null; fonts?: { area: string; name: string; sha256: string | null }[] };
			if (body.name !== undefined) layout.name = body.name;
			if (body.logo_sha256 !== undefined) layout.logo = body.logo_sha256;
			for (const f of body.fonts ?? []) layout.fonts[`${f.area}:${f.name}`] = f.sha256;
			if (body.logo_sha256 !== undefined || body.fonts) layout.version++;
		}
		return send(200, view(layout));
	}

	return {
		handle,
		startPreview,
		reset() {
			layouts = [];
			fonts = [];
			chosen.clear();
			standard.clear();
			previews.clear();
			logos.clear();
		}
	};
}
