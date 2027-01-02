import { handleContacts, mockContact, type MockContact } from './contacts.ts';
import { handleTakeover } from './takeover.ts';
import { createHash, randomUUID } from 'node:crypto';
import { handleAdmin, newAdminState, onUploaded, type AdminState } from './dms-admin.ts';
import { handleImports, type ImportRun, type MockNote } from './dms-import.ts';
import { folderTree, hits, matches, newFolder, subtree, tableAnswer, type ListEntry, type MockFolder } from './dms-list.ts';
import { handleSources } from './dms-sources.ts';

/**
 * Mock of the DMS routes (contracts/openapi.yaml: dms/*). Test double with synthetic data only.
 *
 * Behaviour: an upload returns `ingest_item_id` and starts as status `processing`; after `MOCK_PROCESSING_MS` the status is
 * `needs_review`. `GET …/processing` reports the ingest phase (queued, processing, done, failed) and
 * `POST …/processing/retry` re-queues a quarantined document. Text of a file is searchable once processing is done.
 * Markers inside the file content steer the outcome: `MOCK-QUARANTINE` (fails permanently, also after a retry),
 * `MOCK-QUARANTINE-ONCE` (fails once, a retry succeeds), `MOCK-QUOTA` (upload answers 413 storage_quota_exceeded),
 * `MOCK-INTERRUPT` (the first upload per idempotency key answers 409 upload_interrupted).
 */

export const MOCK_MAX_UPLOAD_BYTES = 1024 * 1024;
export const MOCK_PROCESSING_MS = 700;
export const MOCK_QUARANTINE_MARKER = 'MOCK-QUARANTINE';
export const MOCK_QUARANTINE_ONCE_MARKER = 'MOCK-QUARANTINE-ONCE';
export const MOCK_QUOTA_MARKER = 'MOCK-QUOTA';
export const MOCK_INTERRUPT_MARKER = 'MOCK-INTERRUPT';
const START = '';
const END = '';

export interface DmsContext {
	method: string;
	parts: string[]; // path below /tenants/{t}/ e.g. ['dms','documents',id]
	query: URLSearchParams;
	headers: Record<string, string | string[] | undefined>;
	json: Record<string, unknown>;
	raw: Buffer;
	tenantId: string;
	permissions: string[];
	send: (status: number, body?: unknown, headers?: Record<string, string>) => void;
	sendRaw: (status: number, body: Buffer, headers: Record<string, string>) => void;
	fail: (status: number, code: string, title: string) => never;
}

export interface MockDoc {
	id: string;
	title: string;
	doc_date: string | null;
	received_at: string;
	document_type_id: string | null;
	/** Card C7552498: detected kind that disagreed with the chosen one when the two fields became one. */
	kind_conflict?: string | null;
	correspondent_id: string | null;
	asn: number | null;
	status: 'processing' | 'needs_review' | 'archived';
	trashed_at: string | null;
	trash_reason: string | null;
	created_at: string;
	updated_at: string;
	rev: number;
	tag_ids: string[];
	fields: Record<string, unknown>;
	file: { mime: string; bytes: Buffer; sha256: string; name: string };
	text: string;
	processingUntil: number;
	quarantined: boolean;
	ingestItemId: string | null;
	storage_path_id: string | null;
	legal_hold: boolean;
	retention_override: string | null;
	/** Origin (contract `DmsDocumentSource`). */
	source: string;
	/** Further details of the contract's `DmsOrigin` (Paperless number, mail head lines, person). */
	origin?: Record<string, unknown>;
	/** Card 62A39513: the folder, empty = inbox. */
	folder_id?: string | null;
	/** Filed for a finished invoice: id of the invoice. */
	invoiceId?: string;
	/** Recognition result (WP-D7 shape); visible once processing is done. */
	extraction?: MockExtraction | null;
	/** Mail document: the original is `message/rfc822`, the protected HTML part is a derivative. */
	html?: string;
	/** Core link: this document is an attachment of the mail with this id. */
	mailId?: string;
	/** Notes as the Paperless import creates them (WP-D6). */
	notes?: MockNote[];
}

export interface MockFact {
	type: string;
	value: string;
	currency?: string | null;
	confidence: number;
	reason: string;
	source: { offset: number; length: number; excerpt: string } | null;
}
export interface MockExtraction {
	kind: string;
	kind_score: number;
	kind_certain: boolean;
	extractor_version: number;
	amount: string | null;
	currency: string | null;
	extracted_date: string | null;
	due_date: string | null;
	reference: string | null;
	updated_at: string;
	reasons: string[];
	facts: MockFact[];
}
/** Seed input: a recognition result with only the overview values; facts are derived. */
export type SeedExtraction = Partial<Pick<MockExtraction, 'kind' | 'kind_certain' | 'amount' | 'currency' | 'extracted_date' | 'due_date' | 'reference'>> & {
	/** Additional facts of the kind (WP-D8), e.g. `{ type: 'notice_period', value: 'P3M' }`. */
	facts?: { type: string; value: string; currency?: string | null }[];
};

/**
 * Tiny stand-in for the real extractor: "Rechnung"/"Invoice" in the text = invoice, then amount ("Betrag: 119,00 EUR"),
 * due date ("Fällig: 2026-12-01"), number ("Rechnungsnummer: R-1"). Synthetic and deterministic; the real one lives in the backend.
 */
export function mockExtract(text: string): MockExtraction | null {
	const lower = text.toLowerCase();
	const kind = /mahnung/.test(lower) ? 'reminder' : /rechnung|invoice/.test(lower) ? 'invoice' : /vertrag|contract/.test(lower) ? 'contract' : 'other';
	const facts: MockFact[] = [];
	const find = (re: RegExp) => {
		const m = re.exec(text);
		return m ? { m, source: { offset: m.index, length: m[0].length, excerpt: m[0] } } : null;
	};
	const amountHit = find(/Betrag:\s*(\d+(?:[.,]\d{1,2})?)\s*([A-Z]{3})/);
	const dueHit = find(/F[aä]llig:\s*(\d{4}-\d{2}-\d{2})/);
	const numberHit = find(/Rechnungsnummer:\s*([A-Za-z0-9-]+)/);
	const raw = amountHit ? amountHit.m[1].replace(',', '.') : null;
	const money = raw === null ? null : !raw.includes('.') ? `${raw}.00` : raw.split('.')[1].length === 1 ? `${raw}0` : raw;
	if (amountHit && money) facts.push({ type: kind === 'invoice' ? 'amount_gross' : 'amount', value: money, currency: amountHit.m[2], confidence: 0.9, reason: 'Beschriftung "Betrag"', source: amountHit.source });
	if (dueHit) facts.push({ type: 'due_date', value: dueHit.m[1], confidence: 0.85, reason: 'Beschriftung "Fällig"', source: dueHit.source });
	if (numberHit) facts.push({ type: kind === 'invoice' ? 'invoice_number' : 'reference', value: numberHit.m[1], confidence: 0.9, reason: 'Beschriftung "Rechnungsnummer"', source: numberHit.source });
	if (kind === 'other' && facts.length === 0) return null;
	return {
		kind,
		kind_score: kind === 'other' ? 0.2 : 0.8,
		kind_certain: kind !== 'other',
		extractor_version: 1,
		amount: money,
		currency: amountHit ? amountHit.m[2] : null,
		extracted_date: null,
		due_date: dueHit ? dueHit.m[1] : null,
		reference: numberHit ? numberHit.m[1] : null,
		updated_at: new Date().toISOString(),
		reasons: kind === 'other' ? [] : [`Stichwort für ${kind} gefunden`],
		facts
	};
}

export interface TenantData {
	docs: MockDoc[];
	types: { id: string; name: string }[];
	tags: { id: string; name: string }[];
	contacts: MockContact[];
	fields: { id: string; name: string; code: string; data_type: string; options?: string[] }[];
	groups: { id: string; name: string; exclusive?: boolean }[];
	paths: { id: string; name: string; template: string }[];
	admin: AdminState;
	imports: ImportRun[];
	uploads: Map<string, { hash: string; body: unknown }>;
	interrupted: Set<string>;
	nextAsn: number;
	/** WP-PA5: saved views (the mock has one user per tenant); with `group_by` an automatic folder. */
	views: { id: string; name: string; filter: Record<string, string>; group_by?: string | null; created_at: string; updated_at: string }[];
	folders: MockFolder[];
}

function detectMime(b: Buffer): string | null {
	if (b.subarray(0, 5).toString('latin1') === '%PDF-') return 'application/pdf';
	if (b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return 'image/png';
	if (b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return 'image/jpeg';
	if (b.subarray(0, 4).toString('latin1') === 'RIFF' && b.subarray(8, 12).toString('latin1') === 'WEBP') return 'image/webp';
	return null;
}

function snippet(text: string, tokens: string[]): string | null {
	const lower = text.toLowerCase();
	const hit = tokens.map((t) => lower.indexOf(t)).filter((i) => i >= 0).sort((a, b) => a - b)[0];
	if (hit === undefined) return null;
	let out = text.slice(Math.max(0, hit - 30), hit + 80);
	for (const token of tokens) out = out.replace(new RegExp(token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi'), (m) => START + m + END);
	return out;
}

/** Card C7552498: own kinds named like a built-in one count as it (the backend stores this as counts_as). */
const BUILTIN_NAMES: Record<string, string> = {
	invoice: 'Rechnung', credit_note: 'Gutschrift', receipt: 'Beleg', contract: 'Vertrag', letter: 'Brief', bank_statement: 'Kontoauszug',
	insurance: 'Versicherung', tax_notice: 'Steuerbescheid', reminder: 'Mahnung', other: 'Sonstiges'
};

export function createDmsMock() {
	let data = new Map<string, TenantData>();

	function reset() {
		data = new Map();
	}

	function tenantData(tenantId: string): TenantData {
		let d = data.get(tenantId);
		if (!d) {
			d = {
				docs: [],
				types: ['Rechnung', 'Vertrag', 'Brief'].map((name) => ({ id: randomUUID(), name })),
				tags: ['Steuer', 'Privat', 'Wichtig'].map((name) => ({ id: randomUUID(), name })),
				// both also appear as sender of documents and as supplier of foreign orders
				contacts: ['Muster GmbH', 'Beispiel AG'].map((name, i) =>
					mockContact(name, { is_supplier: true, is_correspondent: true, addresses: [{ street: `Musterstraße ${12 + i}`, postal_code: '12345', city: 'Musterstadt', country: 'DE' }], emails: [{ email: `post${i + 1}@example.org` }] })
				),
				fields: [
					{ id: randomUUID(), name: 'Rechnungsnummer', code: 'invoice_no', data_type: 'string' },
					{ id: randomUUID(), name: 'Priorität', code: 'priority', data_type: 'select', options: ['niedrig', 'hoch'] }
				],
				groups: [],
				paths: [],
				admin: newAdminState(),
				imports: [],
				uploads: new Map(),
				interrupted: new Set(),
				nextAsn: 1,
				views: [],
				folders: []
			};
			data.set(tenantId, d);
		}
		return d;
	}

	/** Processing completes by time; reading advances the state (the real backend does it with a worker). */
	function settle(doc: MockDoc) {
		if (doc.status === 'processing' && Date.now() >= doc.processingUntil) doc.status = 'needs_review';
	}

	/** WP-PA4: PDFs get a thumbnail once processed (the real backend renders the first page with a worker). */
	function hasThumbnail(doc: MockDoc): boolean {
		return doc.file.mime === 'application/pdf' && doc.status !== 'processing' && !doc.quarantined;
	}

	/** A small page drawing as the mock thumbnail (white page, a coloured header band, grey text lines). */
	function thumbnailSvg(title: string): string {
		const hue = [...title].reduce((h, c) => (h * 31 + c.charCodeAt(0)) % 360, 7);
		const lines = Array.from({ length: 9 }, (_, i) => `<rect x="24" y="${120 + i * 26}" width="${200 - ((i * 37) % 90)}" height="9" rx="2" fill="#c9ccd1"/>`).join('');
		return `<svg xmlns="http://www.w3.org/2000/svg" width="283" height="400" viewBox="0 0 283 400"><rect width="283" height="400" fill="#fff"/><rect x="24" y="28" width="150" height="44" rx="4" fill="hsl(${hue} 55% 45%)"/><rect x="190" y="34" width="69" height="12" rx="2" fill="#9aa0a6"/>${lines}</svg>`;
	}

	/** The one kind of a document: what the chosen kind counts as, otherwise the detected one. */
	function effectiveKind(d: TenantData, doc: MockDoc): string | null {
		const name = d.types.find((t) => t.id === doc.document_type_id)?.name;
		const chosen = name === undefined ? null : (Object.keys(BUILTIN_NAMES).find((k) => BUILTIN_NAMES[k] === name) ?? 'other');
		// Like the server: a credit note filed with the invoices stays a credit note (card 87B0610A).
		if (chosen === 'invoice' && doc.extraction?.kind === 'credit_note') return 'credit_note';
		return chosen ?? doc.extraction?.kind ?? null;
	}

	function openSuggestions(d: TenantData, documentId: string): number {
		return d.admin.suggestions.filter((x) => x.document_id === documentId && x.state === 'open').length;
	}

	function publicDoc(d: TenantData, doc: MockDoc, detail: boolean) {
		settle(doc);
		const out: Record<string, unknown> = {
			id: doc.id,
			title: doc.title,
			doc_date: doc.doc_date,
			received_at: doc.received_at,
			document_type_id: doc.document_type_id,
			kind_id: doc.document_type_id,
			kind: effectiveKind(d, doc),
			kind_conflict: doc.kind_conflict ?? null,
			storage_path_id: doc.storage_path_id,
			folder_id: doc.folder_id ?? null,
			correspondent_id: doc.correspondent_id,
			asn: doc.asn,
			status: doc.status,
			trashed_at: doc.trashed_at,
			trash_reason: doc.trash_reason,
			created_at: doc.created_at,
			updated_at: doc.updated_at,
			rev: doc.rev,
			source: doc.source,
			open_suggestions: openSuggestions(d, doc.id),
			has_thumbnail: hasThumbnail(doc)
		};
		const ex = doc.extraction && doc.status !== 'processing' && !doc.quarantined ? doc.extraction : null;
		if (ex) {
			const { reasons, facts, ...overview } = ex;
			out.extraction = detail ? { ...overview, reasons, facts, ...(ex.kind === 'invoice' ? { invoice: { number: ex.reference, gross: ex.amount, currency: ex.currency, due_date: ex.due_date } } : {}) } : overview;
		}
		if (detail) {
			out.tag_ids = doc.tag_ids;
			if (doc.invoiceId) out.filed_record = { type: 'invoice.document', id: doc.invoiceId };
			out.origin = { kind: doc.source, at: doc.created_at, file_name: doc.file.name, ...doc.origin };
			out.fields = doc.fields;
			out.files = [
				{ role: 'original', mime: doc.file.mime, size_bytes: doc.file.bytes.length, sha256: doc.file.sha256, page_count: 1, original_name: doc.file.name }
			];
			if (doc.html !== undefined) {
				(out.files as unknown[]).push({ role: 'derivative', mime: 'text/html', size_bytes: Buffer.byteLength(doc.html), sha256: createHash('sha256').update(doc.html).digest('hex'), page_count: null, original_name: 'mail.html' });
			}
		}
		void d;
		return out;
	}

	function processingOf(doc: MockDoc) {
		const waiting = Date.now() < doc.processingUntil;
		const failed = !waiting && doc.quarantined;
		const none = doc.ingestItemId === null;
		const phase = none ? 'none' : waiting ? (Date.now() < doc.processingUntil - MOCK_PROCESSING_MS / 2 ? 'queued' : 'processing') : failed ? 'failed' : 'done';
		const at = doc.created_at;
		return {
			document_id: doc.id,
			ingest_item_id: doc.ingestItemId,
			state: none ? 'none' : failed ? 'failed_permanent' : waiting ? 'ocr_queued' : 'done',
			phase,
			error_code: failed ? 'pdf_encrypted' : null,
			steps: none ? [] : [{ state: 'received', at }],
			text: phase === 'done' ? { engine: 'pdftotext', lang: 'de', version: 1, characters: doc.text.length } : null,
			has_archive: false,
			updated_at: none ? null : at
		};
	}

	function page<T>(items: T[], query: URLSearchParams) {
		const limit = Math.min(200, Math.max(1, Number(query.get('limit') ?? 50)));
		const offset = query.get('cursor') ? Number(Buffer.from(query.get('cursor')!, 'base64url').toString()) : 0;
		const slice = items.slice(offset, offset + limit);
		const next = offset + limit < items.length ? Buffer.from(String(offset + limit)).toString('base64url') : null;
		return { items: slice, next_cursor: next, total: query.get('count') === 'true' ? items.length : null };
	}

	function find(d: TenantData, ctx: DmsContext, id: string): MockDoc {
		const doc = d.docs.find((x) => x.id === id);
		if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
		return doc;
	}

	function need(ctx: DmsContext, permission: string) {
		if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
	}

	function searchMatches(d: TenantData, ctx: DmsContext) {
		const q = (ctx.query.get('q') ?? '').trim();
		if (q.length > 200) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
		const tokens = q.toLowerCase().split(/\s+/).filter(Boolean);
		const tagIds = (ctx.query.get('tag_id') ?? '').split(',').filter(Boolean);
		const typeId = ctx.query.get('document_type_id');
		const corr = ctx.query.get('correspondent_id');
		const from = ctx.query.get('date_from');
		const to = ctx.query.get('date_to');
		const snippets = new Map<string, string | null>();
		const matched: MockDoc[] = [];
		for (const doc of d.docs) {
			settle(doc);
			if (doc.trashed_at) continue;
			// Text becomes searchable only after processing; title and metadata are searchable at once.
			const body = doc.status === 'processing' || doc.quarantined ? '' : doc.text;
			const haystack = `${doc.title} ${body}`.toLowerCase();
			if (!tokens.every((t) => haystack.includes(t))) continue;
			if (typeId && doc.document_type_id !== typeId) continue;
			if (corr && doc.correspondent_id !== corr) continue;
			if (!tagIds.every((t) => doc.tag_ids.includes(t))) continue;
			if (from && (!doc.doc_date || doc.doc_date < from)) continue;
			if (to && (!doc.doc_date || doc.doc_date > to)) continue;
			snippets.set(doc.id, tokens.length === 0 ? null : snippet(body || doc.title, tokens));
			matched.push(doc);
		}
		const newestFirst = [...matched].sort((a, b) => b.created_at.localeCompare(a.created_at) || b.id.localeCompare(a.id));
		// WP-D9: same extraction/source/suggestion filters and sorting as the list; `relevance` (default) = newest first in the mock.
		return { tokens, snippets, sorted: sortList(docFilter(d, extractionFilter(newestFirst, ctx), ctx), ctx) };
	}

	function search(d: TenantData, ctx: DmsContext) {
		const { tokens, snippets, sorted } = searchMatches(d, ctx);
		const result = page(
			sorted.map((doc) => {
				const pub = publicDoc(d, doc, false);
				return {
					id: doc.id,
					title: doc.title,
					doc_date: doc.doc_date,
					document_type_id: doc.document_type_id,
					storage_path_id: null,
					correspondent_id: doc.correspondent_id,
					asn: doc.asn,
					status: doc.status,
					created_at: doc.created_at,
					rev: doc.rev,
					score: tokens.length === 0 ? Date.parse(doc.created_at) / 1000 : 1.5,
					snippet: snippets.get(doc.id) ?? null,
					source: doc.source,
					open_suggestions: pub.open_suggestions,
					has_thumbnail: pub.has_thumbnail,
					...(pub.extraction ? { extraction: pub.extraction } : {})
				};
			}),
			ctx.query
		);
		if (ctx.query.get('facets') !== 'true') return result;
		const count = (values: (string | null)[]) => {
			const m = new Map<string, number>();
			for (const v of values) if (v) m.set(v, (m.get(v) ?? 0) + 1);
			return [...m].map(([value, c]) => ({ value, count: c })).sort((a, b) => b.count - a.count);
		};
		return {
			...result,
			facets: {
				document_type: count(sorted.map((x) => x.document_type_id)),
				tag: count(sorted.flatMap((x) => x.tag_ids)),
				correspondent: count(sorted.map((x) => x.correspondent_id)),
				storage_path: [],
				year: count(sorted.map((x) => x.doc_date?.slice(0, 4) ?? null))
			}
		};
	}

	/** Card 62A39513: every document as the list sees it. */
	function entries(d: TenantData, today: string): ListEntry[] {
		return d.docs.map((doc) => {
			settle(doc);
			const ex = doc.extraction && doc.status !== 'processing' && !doc.quarantined ? doc.extraction : null;
			const type = d.types.find((t) => t.id === doc.document_type_id);
			const kind = effectiveKind(d, doc);
			const correspondent = d.contacts.find((c) => c.id === doc.correspondent_id);
			return {
				id: doc.id,
				title: doc.title,
				rev: doc.rev,
				status: doc.quarantined ? 'quarantine' : doc.status,
				received_at: doc.received_at,
				kind_id: doc.document_type_id,
				kind,
				kind_label: type?.name ?? (kind ? `kind:${kind}` : null),
				folder_id: doc.folder_id ?? null,
				folder: d.folders.find((f) => f.id === doc.folder_id)?.name ?? '',
				source: doc.source,
				asn: doc.asn,
				tag_ids: doc.tag_ids,
				has_thumbnail: hasThumbnail(doc),
				open_suggestions: openSuggestions(d, doc.id),
				duplicate: d.docs.some((x) => x !== doc && !x.trashed_at && x.file.sha256 === doc.file.sha256),
				overdue: !!ex?.due_date && ex.due_date < today,
				kind_uncertain: !doc.document_type_id && ex?.kind_certain === false,
				detected_kind: doc.kind_conflict ?? null,
				kind_conflict: !!doc.kind_conflict,
				date: doc.doc_date ?? ex?.extracted_date ?? null,
				amount: ex?.amount ?? null,
				currency: ex?.currency ?? null,
				due_date: ex?.due_date ?? null,
				reference: ex?.reference ?? null,
				correspondent_id: doc.correspondent_id,
				correspondent: correspondent?.name ?? null,
				text: doc.status === 'processing' || doc.quarantined ? '' : doc.text,
				trashed: !!doc.trashed_at
			};
		});
	}

	const todayOf = (ctx: DmsContext) => ctx.query.get('today') || new Date().toISOString().slice(0, 10);

	function automaticOf(d: TenantData, ctx: DmsContext, id: string | null, today: string) {
		if (!id) return null;
		const view = d.views.find((v) => v.id === id);
		if (!view) ctx.fail(404, 'not_found', 'Nicht gefunden');
		const group = ctx.query.get('group');
		return (e: ListEntry) => matches(e, view.filter, d.folders, today) && (!group || groupKey(d, e, view.group_by) === group);
	}

	function groupKey(d: TenantData, e: ListEntry, by: string | null | undefined): string {
		const key = by === 'year' ? e.date?.slice(0, 4) : by === 'month' ? e.date?.slice(0, 7) : by === 'correspondent' ? e.correspondent_id : by === 'kind' ? e.kind : e.kind_id;
		void d;
		return key ?? 'none';
	}

	function list(d: TenantData, ctx: DmsContext, selection: boolean) {
		const today = todayOf(ctx);
		const automatic = automaticOf(d, ctx, ctx.query.get('auto'), today);
		const all = entries(d, today);
		if (!selection) return tableAnswer(all, ctx.query, d.folders, automatic, (id) => d.tags.find((t) => t.id === id)?.name ?? '', snippet);
		const found = hits(all, ctx.query, d.folders, automatic).found;
		return { items: found.map(({ id, rev, title }) => ({ id, rev, title })), total: found.length };
	}

	/** Folders and automatic folders; `false` = not one of these routes. */
	function folderRoutes(d: TenantData, ctx: DmsContext): boolean {
		const [, resource, id, action] = ctx.parts;
		const m = ctx.method;
		if (resource === 'folders') {
			need(ctx, m === 'GET' ? 'dms.document.read' : 'dms.folder.manage');
			if (m === 'GET' && !id) return ctx.send(200, folderTree(d.folders, d.docs)), true;
			const folder = d.folders.find((f) => f.id === id);
			if (id && !folder) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (m === 'DELETE' && folder) {
				const below = subtree(d.folders, folder.id);
				const inside = d.docs.filter((x) => !x.trashed_at && x.folder_id && below.has(x.folder_id));
				if (Number(ctx.query.get('expected_documents')) !== inside.length) ctx.fail(409, 'folder_count_changed', 'Anzahl geaendert');
				for (const doc of d.docs) if (doc.folder_id && below.has(doc.folder_id)) doc.folder_id = null;
				d.folders = d.folders.filter((f) => !below.has(f.id));
				return ctx.send(204), true;
			}
			const name = String(ctx.json.name ?? folder?.name ?? '').trim();
			const parent = (ctx.json.parent_id ?? folder?.parent_id ?? null) as string | null;
			if (!name) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			if (d.folders.some((f) => f !== folder && f.parent_id === parent && f.name.toLowerCase() === name.toLowerCase())) ctx.fail(409, 'folder_name_taken', 'Name vergeben');
			const saved = folder ?? newFolder(name, parent);
			Object.assign(saved, { name, parent_id: parent });
			if (!folder) d.folders.push(saved);
			return ctx.send(folder ? 200 : 201, folderTree(d.folders, d.docs).items.find((f) => f.id === saved.id)), true;
		}
		if (resource !== 'auto-folders') return false;
		need(ctx, 'dms.document.read');
		if (m === 'GET' && !id) return ctx.send(200, { items: [...d.views].sort((a, b) => a.name.localeCompare(b.name)) }), true;
		if (m === 'POST' && !id) return saveView(d, ctx), true;
		const view = d.views.find((v) => v.id === id);
		if (!view) ctx.fail(404, 'not_found', 'Nicht gefunden');
		if (m === 'DELETE') return d.views.splice(d.views.indexOf(view), 1), ctx.send(204), true;
		if (m === 'PATCH') return Object.assign(view, ctx.json, { updated_at: new Date().toISOString() }), ctx.send(200, view), true;
		if (m === 'GET' && action === 'groups') {
			const today = todayOf(ctx);
			const inside = entries(d, today).filter((e) => matches(e, view.filter, d.folders, today));
			const counts = new Map<string, number>();
			if (view.group_by) for (const e of inside) counts.set(groupKey(d, e, view.group_by), (counts.get(groupKey(d, e, view.group_by)) ?? 0) + 1);
			const name = (key: string) => d.contacts.find((c) => c.id === key)?.name ?? d.types.find((t) => t.id === key)?.name;
			const items = [...counts].sort(([a], [b]) => (a === 'none' ? 1 : b === 'none' ? -1 : b.localeCompare(a))).map(([key, documents]) => ({ key, ...(name(key) ? { name: name(key) } : {}), documents }));
			return ctx.send(200, { documents: inside.length, items }), true;
		}
		return false;
	}

	function saveView(d: TenantData, ctx: DmsContext) {
		const name = String(ctx.json.name ?? '').trim();
		if (!name || name.length > 100) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
		if (d.views.some((v) => v.name.toLowerCase() === name.toLowerCase())) ctx.fail(409, 'view_name_taken', 'Name vergeben');
		const now = new Date().toISOString();
		const view = { id: randomUUID(), name, filter: (ctx.json.filter ?? {}) as Record<string, string>, group_by: (ctx.json.group_by as string | undefined) ?? null, created_at: now, updated_at: now };
		d.views.push(view);
		ctx.send(201, view);
	}

	/** WP-D9 filters shared by list and search: `source` (validated) and `has_open_suggestions`. */
	function docFilter(d: TenantData, list: MockDoc[], ctx: DmsContext): MockDoc[] {
		const source = ctx.query.get('source');
		if (source && !['upload', 'mail', 'folder', 'share', 'import', 'api', 'unknown'].includes(source)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig: source');
		const open = ctx.query.get('has_open_suggestions');
		const kind = ctx.query.get('kind');
		const conflict = ctx.query.get('kind_conflict') === 'true';
		return list.filter((x) => (!kind || effectiveKind(d, x) === kind) && (!conflict || !!x.kind_conflict) && (!source || x.source === source) && (open === null || open === '' || (openSuggestions(d, x.id) > 0) === (open === 'true')));
	}

	/** Sum per currency of the filtered set (decimal strings from integer cents; amount without currency = `null` group). */
	function totalsOf(list: MockDoc[]) {
		const groups = new Map<string, { currency: string | null; cents: number; count: number }>();
		for (const x of list) {
			const e = x.extraction;
			const c = cents(e?.amount);
			if (!e || c === null || x.status === 'processing' || x.quarantined) continue;
			const key = e.currency ?? '';
			const g = groups.get(key) ?? { currency: e.currency, cents: 0, count: 0 };
			g.cents += c;
			g.count++;
			groups.set(key, g);
		}
		return [...groups.values()].map((g) => ({ currency: g.currency, sum: `${g.cents < 0 ? '-' : ''}${Math.floor(Math.abs(g.cents) / 100)}.${String(Math.abs(g.cents) % 100).padStart(2, '0')}`, count: g.count }));
	}

	/** `GET dms/stats` (WP-D9): in processing, quarantine, documents with open suggestions, overdue (not contracts), new in 7 days. */
	function stats(d: TenantData, ctx: DmsContext) {
		const today = ctx.query.get('today') ?? new Date().toISOString().slice(0, 10);
		if (!/^\d{4}-\d{2}-\d{2}$/.test(today)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig: today');
		const live = d.docs.filter((x) => (settle(x), x.trashed_at === null));
		const week = Date.now() - 7 * 86400000;
		return {
			queued: live.filter((x) => x.status === 'processing' && !x.quarantined).length,
			failed: live.filter((x) => x.quarantined).length,
			open_suggestions: live.filter((x) => openSuggestions(d, x.id) > 0).length,
			overdue: live.filter((x) => x.extraction && x.extraction.kind !== 'contract' && x.extraction.due_date && x.extraction.due_date < today).length,
			new_last_7_days: live.filter((x) => Date.parse(x.created_at) >= week).length
		};
	}

	const cents = (value: string | null | undefined) => (value === null || value === undefined ? null : Math.round(Number(value) * 100));

	/** Extraction filters of `GET …/documents` (WP-D7); documents without a recognition never match a filter on its values. */
	function extractionFilter(list: MockDoc[], ctx: DmsContext): MockDoc[] {
		const get = (k: string) => ctx.query.get(k) ?? '';
		for (const k of ['amount_min', 'amount_max']) if (get(k) && !/^-?\d{1,13}(\.\d{1,2})?$/.test(get(k))) ctx.fail(422, 'validation_failed', `Eingabe ungueltig: ${k}`);
		const min = cents(get('amount_min') || null);
		const max = cents(get('amount_max') || null);
		const keys = ['kind_certain', 'currency', 'amount_min', 'amount_max', 'extracted_from', 'extracted_to', 'due_from', 'due_to', 'reference'];
		if (!keys.some(get)) return list;
		return list.filter((x) => {
			const e = x.extraction;
			if (!e || x.status === 'processing' || x.quarantined) return false;
			if (get('kind_certain') && String(e.kind_certain) !== get('kind_certain')) return false;
			if (get('currency') && e.currency !== get('currency')) return false;
			const amount = cents(e.amount);
			if (min !== null && (amount === null || amount < min)) return false;
			if (max !== null && (amount === null || amount > max)) return false;
			const date = e.extracted_date ?? x.doc_date;
			if (get('extracted_from') && (!date || date < get('extracted_from'))) return false;
			if (get('extracted_to') && (!date || date > get('extracted_to'))) return false;
			if (get('due_from') && (!e.due_date || e.due_date < get('due_from'))) return false;
			if (get('due_to') && (!e.due_date || e.due_date > get('due_to'))) return false;
			if (get('reference') && e.reference !== get('reference')) return false;
			return true;
		});
	}

	/** Sorting like the contract: documents without the sorted value stay at the end, whatever the direction. Default: newest first (the mock's own order). */
	function sortList(list: MockDoc[], ctx: DmsContext): MockDoc[] {
		const sort = ctx.query.get('sort');
		if (!sort || sort === 'created_at' || sort === 'relevance') return (ctx.query.get('order') ?? '') === 'asc' ? [...list].reverse() : list;
		const dir = (ctx.query.get('order') ?? 'asc') === 'desc' ? -1 : 1;
		const key = (x: MockDoc): number | string | null =>
			sort === 'amount' ? cents(x.extraction?.amount) : sort === 'extracted_date' ? (x.extraction?.extracted_date ?? x.doc_date) : (x.extraction?.due_date ?? null);
		return [...list].sort((a, b) => {
			const ka = key(a);
			const kb = key(b);
			if (ka === null && kb === null) return a.id.localeCompare(b.id);
			if (ka === null) return 1;
			if (kb === null) return -1;
			const c = ka < kb ? -1 : ka > kb ? 1 : 0;
			return c !== 0 ? c * dir : a.id.localeCompare(b.id);
		});
	}

	/** Core links (K5) as far as the document pages need them: `mail_attachment` (from = attachment, to = mail). */
	function links(ctx: DmsContext) {
		const d = tenantData(ctx.tenantId);
		const id = ctx.query.get('id') ?? '';
		const items = d.docs
			.filter((x) => x.mailId && (x.id === id || x.mailId === id))
			.map((x) => ({ id: `link-${x.id}`, from_type: 'dms.document', from_id: x.id, to_type: 'dms.document', to_id: x.mailId as string, kind: 'mail_attachment', source: 'system', created_at: x.created_at }));
		const filed = d.docs
			.filter((x) => x.invoiceId && (x.id === id || x.invoiceId === id))
			.map((x) => ({ id: `filed-${x.id}`, from_type: 'invoice.document', from_id: x.invoiceId as string, to_type: 'dms.document', to_id: x.id, kind: 'attachment', source: 'rule', created_at: x.created_at }));
		ctx.send(200, { items: [...items, ...filed] });
	}

	function upload(d: TenantData, ctx: DmsContext) {
		need(ctx, 'dms.document.create');
		const key = ctx.headers['idempotency-key'];
		if (typeof key !== 'string' || !key) ctx.fail(400, 'idempotency_key_required', 'Idempotency-Key fehlt');
		if (ctx.raw.length > MOCK_MAX_UPLOAD_BYTES) ctx.fail(413, 'payload_too_large', 'Zu gross');
		const mime = detectMime(ctx.raw);
		if (!mime) ctx.fail(415, 'unsupported_media_type', 'Dateityp nicht unterstuetzt');
		const content = ctx.raw.toString('latin1');
		if (content.includes(MOCK_QUOTA_MARKER)) ctx.fail(413, 'storage_quota_exceeded', 'Speicherquota erreicht');
		if (content.includes(MOCK_INTERRUPT_MARKER) && !d.interrupted.has(key)) {
			d.interrupted.add(key);
			ctx.fail(409, 'upload_interrupted', 'Upload unterbrochen');
		}
		// A store that takes its time: the answer (success or failure) comes later than the last uploaded byte.
		const later = (answer: () => void) => (content.includes('MOCK-SLOW-STORE') ? void setTimeout(answer, 2_000) : answer());
		if (content.includes('MOCK-STORAGE-DOWN')) return later(() => ctx.send(503, { status: 503, code: 'storage_unavailable', title: 'Der Dokumentenspeicher ist gerade nicht erreichbar.' }));
		const sha256 = createHash('sha256').update(ctx.raw).digest('hex');
		const hash = `${sha256}:${ctx.query.get('filename') ?? ''}`;
		const stored = d.uploads.get(key);
		if (stored) {
			if (stored.hash !== hash) ctx.fail(422, 'idempotency_key_reused', 'Schluessel wiederverwendet');
			return ctx.send(201, stored.body);
		}
		const name = ctx.query.get('filename') ?? 'upload';
		const duplicates = d.docs.filter((x) => x.file.sha256 === sha256).map((x) => x.id);
		const text = ctx.raw.toString('latin1').replace(/[^\x20-\x7e\n]/g, ' ');
		const now = new Date().toISOString();
		const doc: MockDoc = {
			id: randomUUID(),
			folder_id: ctx.query.get('folder_id'),
			title: ctx.query.get('title') ?? name.replace(/\.[^.]+$/, ''),
			doc_date: null,
			received_at: now,
			document_type_id: null,
			correspondent_id: null,
			asn: null,
			status: 'processing',
			trashed_at: null,
			trash_reason: null,
			created_at: now,
			updated_at: now,
			rev: 1,
			tag_ids: [],
			fields: {},
			file: { mime, bytes: ctx.raw, sha256, name },
			text,
			processingUntil: Date.now() + MOCK_PROCESSING_MS,
			quarantined: text.includes(MOCK_QUARANTINE_MARKER),
			ingestItemId: randomUUID(),
			storage_path_id: null,
			legal_hold: false,
			retention_override: null,
			source: 'upload',
			extraction: mockExtract(text)
		};
		d.docs.push(doc);
		onUploaded(d, doc, duplicates);
		const body = { ...publicDoc(d, doc, true), duplicates, ingest_item_id: doc.ingestItemId };
		d.uploads.set(key, { hash, body });
		later(() => ctx.send(201, body));
	}

	function handle(ctx: DmsContext): boolean {
		const [dms, resource, id, action, sub] = ctx.parts;
		if (dms !== 'dms') return false;
		const d = tenantData(ctx.tenantId);
		const m = ctx.method;
		if (handleAdmin(d, ctx, { publicDoc: (doc) => publicDoc(d, doc, true), page })) return true;
		if (handleSources(d, ctx)) return true;
		if (handleImports(d, ctx)) return true;

		// Card C7552498: built-in kinds get their row on first choice; conflicts of the update are counted and acknowledged.
		if (m === 'POST' && resource === 'kinds' && id === 'builtin' && action) {
			need(ctx, 'dms.document.update');
			const name = BUILTIN_NAMES[action];
			if (!name) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			let row = d.types.find((t) => t.name === name);
			if (!row) d.types.push((row = { id: randomUUID(), name }));
			return ctx.send(200, row), true;
		}
		if (resource === 'kind-conflicts') {
			need(ctx, m === 'DELETE' ? 'dms.document.update' : 'dms.document.read');
			const open = d.docs.filter((x) => x.kind_conflict && !x.trashed_at);
			if (m === 'GET') return ctx.send(200, { count: open.length }), true;
			if (m === 'DELETE') {
				for (const doc of d.docs) doc.kind_conflict = null;
				return ctx.send(204), true;
			}
		}

		if (m === 'POST' && resource === 'uploads') return upload(d, ctx), true;
		if (m === 'GET' && resource === 'stats' && !id) return need(ctx, 'dms.document.read'), ctx.send(200, stats(d, ctx)), true;
		if (m === 'GET' && resource === 'search' && id === 'selection')
			return need(ctx, 'dms.document.read'), ctx.send(200, { items: searchMatches(d, ctx).sorted.map(({ id, rev, title }) => ({ id, rev, title })) }), true;
		if (m === 'GET' && resource === 'search') return need(ctx, 'dms.document.read'), ctx.send(200, search(d, ctx)), true;

		if (folderRoutes(d, ctx)) return true;
		if (m === 'GET' && resource === 'table') return need(ctx, 'dms.document.read'), ctx.send(200, list(d, ctx, id === 'selection')), true;
		if (m === 'POST' && resource === 'documents' && (id === 'bulk-revert' || id === 'bulk-restore')) {
			need(ctx, id === 'bulk-revert' ? 'dms.document.update' : 'dms.document.trash');
			const targets = (ctx.json.documents ?? []) as { id: string; rev: number; previous?: Record<string, unknown> }[];
			const results = targets.map((t) => {
				const doc = d.docs.find((x) => x.id === t.id);
				if (!doc) return { id: t.id, status: 'not_found' };
				if (doc.rev !== t.rev) return { id: t.id, status: 'conflict' };
				if (id === 'bulk-restore') {
					doc.trashed_at = null;
					doc.trash_reason = null;
				} else {
					const p = t.previous ?? {};
					if ('kind_id' in p) doc.document_type_id = p.kind_id as string | null;
					if ('correspondent_id' in p) doc.correspondent_id = p.correspondent_id as string | null;
					if ('folder_id' in p) doc.folder_id = p.folder_id as string | null;
					if ('tag_ids' in p) doc.tag_ids = p.tag_ids as string[];
				}
				doc.rev += 1;
				return { id: t.id, status: 'updated', rev: doc.rev };
			});
			return ctx.send(200, { results, updated: results.filter((r) => r.status === 'updated').length }), true;
		}
		if (m === 'POST' && resource === 'documents' && id === 'zip') {
			need(ctx, 'dms.document.read');
			return ctx.sendRaw(200, Buffer.from('PK\u0005\u0006' + '\u0000'.repeat(18), 'latin1'), { 'content-type': 'application/zip' }), true;
		}

		// WP-PA5: saved views and bulk editing (same rules as the backend: rev per document, one result each)
		if (resource === 'views') {
			need(ctx, 'dms.document.read');
			if (m === 'GET' && !id) return ctx.send(200, { items: [...d.views].sort((a, b) => a.name.localeCompare(b.name)) }), true;
			if (m === 'POST' && !id) return saveView(d, ctx), true;
			if (m === 'DELETE' && id) {
				const index = d.views.findIndex((v) => v.id === id);
				if (index < 0) ctx.fail(404, 'not_found', 'Nicht gefunden');
				d.views.splice(index, 1);
				return ctx.send(204), true;
			}
		}
		if (resource === 'documents' && (id === 'bulk' || id === 'bulk-trash') && m === 'POST') {
			need(ctx, id === 'bulk' ? 'dms.document.update' : 'dms.document.trash');
			const targets = (ctx.json.documents ?? []) as { id: string; rev: number }[];
			if (targets.length === 0 || targets.length > 200) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			const add = (ctx.json.add_tag_ids ?? []) as string[];
			const remove = (ctx.json.remove_tag_ids ?? []) as string[];
			const reason = String(ctx.json.reason ?? '').trim();
			if (id === 'bulk-trash' && !reason) ctx.fail(422, 'validation_failed', 'Grund fehlt');
			const results = targets.map((t) => {
				const doc = d.docs.find((x) => x.id === t.id);
				if (!doc) return { id: t.id, status: 'not_found' };
				if (doc.trashed_at) return { id: t.id, status: 'trashed' };
				if (id === 'bulk-trash' && doc.invoiceId) return { id: t.id, status: 'linked' };
				if (doc.rev !== t.rev) return { id: t.id, status: 'conflict' };
				const previous: Record<string, unknown> = {};
				if ('document_type_id' in ctx.json) previous.kind_id = doc.document_type_id;
				if ('correspondent_id' in ctx.json) previous.correspondent_id = doc.correspondent_id;
				if ('folder_id' in ctx.json) previous.folder_id = doc.folder_id ?? null;
				if (add.length || remove.length) previous.tag_ids = [...doc.tag_ids];
				if (id === 'bulk-trash') {
					doc.trashed_at = new Date().toISOString();
					doc.trash_reason = reason;
				} else {
					if ('document_type_id' in ctx.json) {
						doc.document_type_id = (ctx.json.document_type_id as string | null) ?? null;
						doc.kind_conflict = null;
					}
					if ('correspondent_id' in ctx.json) doc.correspondent_id = (ctx.json.correspondent_id as string | null) ?? null;
					if ('folder_id' in ctx.json) doc.folder_id = (ctx.json.folder_id as string | null) ?? null;
					doc.tag_ids = [...new Set([...doc.tag_ids, ...add])].filter((tag) => !remove.includes(tag));
				}
				doc.rev += 1;
				doc.updated_at = new Date().toISOString();
				return { id: t.id, status: 'updated', rev: doc.rev, ...(id === 'bulk' ? { previous } : {}) };
			});
			return ctx.send(200, { results, updated: results.filter((r) => r.status === 'updated').length }), true;
		}

		if (resource === 'documents' && !id && m === 'GET') {
			need(ctx, 'dms.document.read');
			const trashed = ctx.query.get('trashed') === 'true';
			const typeId = ctx.query.get('document_type_id');
			const corr = ctx.query.get('correspondent_id');
			const tag = ctx.query.get('tag_id');
			const status = ctx.query.get('status');
			const q = (ctx.query.get('q') ?? '').toLowerCase();
			const list = d.docs
				.filter((x) => (x.trashed_at !== null) === trashed)
				.filter((x) => !typeId || x.document_type_id === typeId)
				.filter((x) => !corr || x.correspondent_id === corr)
				.filter((x) => !tag || x.tag_ids.includes(tag))
				.filter((x) => !q || x.title.toLowerCase().includes(q))
				.filter((x) => !status || (settle(x), x.status === status))
				.sort((a, b) => b.created_at.localeCompare(a.created_at) || b.id.localeCompare(a.id));
			const filtered = sortList(docFilter(d, extractionFilter(list, ctx), ctx), ctx);
			const result = page(filtered, ctx.query);
			return ctx.send(200, { ...result, items: result.items.map((x) => publicDoc(d, x, false)), ...(ctx.query.get('totals') === 'true' ? { totals: totalsOf(filtered) } : {}) }), true;
		}
		if (resource === 'documents' && id) {
			if (m === 'GET' && !action) return need(ctx, 'dms.document.read'), ctx.send(200, publicDoc(d, find(d, ctx, id), true)), true;
			if (m === 'GET' && action === 'notes' && !sub) return need(ctx, 'dms.document.read'), ctx.send(200, { items: find(d, ctx, id).notes ?? [] }), true;
			if (m === 'GET' && action === 'extraction' && !sub) {
				need(ctx, 'dms.document.read');
				const out = publicDoc(d, find(d, ctx, id), true).extraction;
				if (!out) ctx.fail(404, 'not_found', 'Nicht gefunden');
				return ctx.send(200, out), true;
			}
			if (m === 'POST' && action === 'extraction' && sub === 'run') {
				need(ctx, 'dms.document.update');
				const doc = find(d, ctx, id);
				if (doc.trashed_at) ctx.fail(409, 'conflict', 'Im Papierkorb');
				doc.extraction = doc.extraction ?? mockExtract(doc.text);
				if (!doc.extraction) ctx.fail(409, 'conflict', 'Kein Text');
				doc.extraction.updated_at = new Date().toISOString();
				doc.extraction.extractor_version++;
				return ctx.send(200, publicDoc(d, doc, true).extraction), true;
			}
			if (m === 'GET' && action === 'processing' && !sub) return need(ctx, 'dms.document.read'), ctx.send(200, processingOf(find(d, ctx, id))), true;
			if (m === 'POST' && action === 'processing' && sub === 'retry') {
				need(ctx, 'dms.document.update');
				const doc = find(d, ctx, id);
				if (doc.trashed_at) ctx.fail(409, 'document_trashed', 'Im Papierkorb');
				if (!(doc.ingestItemId && Date.now() >= doc.processingUntil && doc.quarantined)) ctx.fail(409, 'ingest_not_failed', 'Verarbeitung nicht fehlgeschlagen');
				doc.processingUntil = Date.now() + MOCK_PROCESSING_MS;
				if (doc.text.includes(MOCK_QUARANTINE_ONCE_MARKER)) doc.quarantined = false;
				return ctx.send(200, processingOf(doc)), true;
			}
			if (m === 'GET' && action === 'file') {
				need(ctx, 'dms.document.read');
				const doc = find(d, ctx, id);
				const role = ctx.query.get('role') ?? 'original';
				if (role === 'derivative' && doc.html !== undefined) {
					return ctx.sendRaw(200, Buffer.from(doc.html), {
						'content-type': 'text/html; charset=utf-8',
						'x-content-type-options': 'nosniff',
						'content-security-policy': "default-src 'none'; sandbox",
						'cache-control': 'private, no-store',
						'content-disposition': 'inline; filename="mail.html"'
					}), true;
				}
				if (role === 'thumbnail' && hasThumbnail(doc)) {
					return ctx.sendRaw(200, Buffer.from(thumbnailSvg(doc.title)), {
						'content-type': 'image/svg+xml',
						'x-content-type-options': 'nosniff',
						'content-security-policy': "default-src 'none'; sandbox",
						'cache-control': 'private, no-store',
						'content-disposition': 'inline; filename="thumbnail.svg"'
					}), true;
				}
				if (role !== 'original') ctx.fail(404, 'not_found', 'Nicht gefunden');
				need(ctx, 'dms.document.download_original');
				return ctx.sendRaw(200, doc.file.bytes, {
					'content-type': doc.file.mime,
					'x-content-type-options': 'nosniff',
					'content-security-policy': "default-src 'none'; sandbox",
					'cache-control': 'private, no-store',
					'content-disposition': `${ctx.query.get('disposition') === 'inline' ? 'inline' : 'attachment'}; filename="${encodeURIComponent(doc.title)}"`
				}), true;
			}
			if (m === 'PATCH' && !action) {
				need(ctx, 'dms.document.update');
				const doc = find(d, ctx, id);
				if (doc.trashed_at) ctx.fail(409, 'document_trashed', 'Im Papierkorb');
				const ifMatch = ctx.headers['if-match'];
				if (typeof ifMatch === 'string' && Number(ifMatch) !== doc.rev) ctx.fail(412, 'precondition_failed', 'Geaendert');
				const b = ctx.json;
				if ('title' in b) {
					if (typeof b.title !== 'string' || !b.title.trim() || b.title.length > 300) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
					doc.title = b.title;
				}
				if ('doc_date' in b) doc.doc_date = (b.doc_date as string | null) ?? null;
				if ('document_type_id' in b) {
					doc.document_type_id = (b.document_type_id as string | null) ?? null;
					doc.kind_conflict = null;
				}
				if ('correspondent_id' in b) doc.correspondent_id = (b.correspondent_id as string | null) ?? null;
				if (Array.isArray(b.tag_ids)) doc.tag_ids = b.tag_ids.map(String);
				if (b.fields && typeof b.fields === 'object') {
					for (const [code, value] of Object.entries(b.fields)) {
						if (value === null) delete doc.fields[code];
						else doc.fields[code] = value;
					}
				}
				doc.rev++;
				doc.updated_at = new Date().toISOString();
				return ctx.send(200, publicDoc(d, doc, true)), true;
			}
			if (m === 'POST' && action === 'archive') {
				need(ctx, 'dms.document.update');
				const doc = find(d, ctx, id);
				if (doc.trashed_at) ctx.fail(409, 'document_trashed', 'Im Papierkorb');
				doc.asn ??= d.nextAsn++;
				doc.status = 'archived';
				doc.rev++;
				return ctx.send(200, publicDoc(d, doc, true)), true;
			}
			if (m === 'POST' && action === 'trash') {
				need(ctx, 'dms.document.trash');
				const doc = find(d, ctx, id);
				const reason = ctx.json.reason;
				if (typeof reason !== 'string' || !reason.trim()) ctx.fail(422, 'validation_failed', 'Grund fehlt');
				if (doc.trashed_at) ctx.fail(409, 'document_trashed', 'Bereits im Papierkorb');
				if (doc.invoiceId) ctx.fail(409, 'document_linked', 'Das Dokument ist mit anderen Datensätzen verknüpft.');
				doc.trashed_at = new Date().toISOString();
				doc.trash_reason = reason;
				doc.rev++;
				return ctx.send(200, publicDoc(d, doc, true)), true;
			}
			if (m === 'POST' && action === 'restore') {
				need(ctx, 'dms.document.trash');
				const doc = find(d, ctx, id);
				if (!doc.trashed_at) ctx.fail(409, 'conflict', 'Nicht im Papierkorb');
				doc.trashed_at = null;
				doc.trash_reason = null;
				doc.rev++;
				return ctx.send(200, publicDoc(d, doc, true)), true;
			}
		}
		return false;
	}

	/** Contacts of the core (K5), see `contacts.ts`. */
	const contacts = (ctx: DmsContext) => handleContacts(ctx, tenantData(ctx.tenantId).contacts);
	const takeover = (ctx: DmsContext) => handleTakeover(ctx, tenantData(ctx.tenantId).contacts);

	/** Test helper: adds contacts (`clear` removes the others first). */
	function seedContacts(tenantId: string, list: ({ name: string } & Partial<MockContact>)[], clear: boolean) {
		const d = tenantData(tenantId);
		if (clear) d.contacts = [];
		d.contacts.push(...list.map(({ name, ...extra }) => mockContact(name, extra)));
	}

	/**
	 * Test helper: `count` processed documents titled "Seed 001" … (newest first). `extraction` gives each a recognition result;
	 * `type_name` sets the document type; `suggest` adds an open extraction suggestion (type "Rechnung");
	 * `mail` additionally creates a mail with a protected HTML part that the document is an attachment of.
	 */
	function seed(
		tenantId: string,
		count: number,
		options: { expire_exports?: boolean; tag_name?: string; status?: MockDoc['status']; origin?: Record<string, unknown>; trashed?: boolean; doc_date?: string; title?: string; tamper?: boolean; extraction?: SeedExtraction; suggest?: boolean; mail?: boolean; type_name?: string; kind_conflict?: string; source?: string; folder?: string; contact?: string; suggestions?: number; created_days_ago?: number; notes?: Omit<MockNote, 'id' | 'created_at'>[] } = {}
	) {
		const d = tenantData(tenantId);
		// WP-PA7: the retention period of the finished exports has passed (the hub removed the ZIP).
		if (options.expire_exports) for (const job of d.admin.exports) job.expiredAt = new Date().toISOString();
		// an unknown name is an own kind of the user
		if (options.type_name && !d.types.some((t) => t.name === options.type_name)) d.types.push({ id: randomUUID(), name: options.type_name });
		const base = (i: number, title: string, extra: Partial<MockDoc> = {}): MockDoc => {
			const at = new Date(Date.now() - i * 1000 - (options.created_days_ago ?? 0) * 86400000).toISOString();
			const ex = options.extraction;
			return {
				id: randomUUID(),
				title,
				doc_date: options.doc_date ?? null,
				received_at: at,
				document_type_id: options.type_name ? (d.types.find((t) => t.name === options.type_name)?.id ?? null) : null,
				kind_conflict: options.kind_conflict ?? null,
				correspondent_id: options.contact ? (d.contacts.find((c) => c.name === options.contact) ?? d.contacts[d.contacts.push(mockContact(options.contact, { is_correspondent: true })) - 1]).id : null,
				folder_id: options.folder ? folderPath(d, options.folder) : null,
				asn: null,
				status: options.status ?? 'needs_review',
				trashed_at: options.trashed ? at : null,
				trash_reason: options.trashed ? 'Seed' : null,
				created_at: at,
				updated_at: at,
				rev: 1,
				tag_ids: d.tags.filter((t) => t.name === options.tag_name).map((t) => t.id),
				fields: {},
				file: { mime: 'application/pdf', bytes: Buffer.from('%PDF-1.4 seed'), sha256: randomUUID(), name: 'seed.pdf' },
				text: options.tamper ? 'MOCK-TAMPER seed' : 'seed',
				processingUntil: 0,
				quarantined: false,
				ingestItemId: null,
				storage_path_id: null,
				legal_hold: false,
				retention_override: null,
				source: options.source ?? 'upload',
				origin: options.origin,
				notes: options.notes?.map((n) => ({ ...n, id: randomUUID(), created_at: at })),
				extraction: ex
					? {
							kind: ex.kind ?? 'invoice',
							kind_score: 0.9,
							kind_certain: ex.kind_certain ?? true,
							extractor_version: 1,
							amount: ex.amount ?? null,
							currency: ex.currency ?? (ex.amount ? 'EUR' : null),
							extracted_date: ex.extracted_date ?? null,
							due_date: ex.due_date ?? null,
							reference: ex.reference ?? null,
							updated_at: at,
							reasons: ['Stichwort gefunden'],
							facts: [
								...(ex.amount ? [{ type: 'amount_gross', value: ex.amount, currency: ex.currency ?? 'EUR', confidence: 0.9, reason: 'Beschriftung "Betrag"', source: { offset: 0, length: 12, excerpt: `Betrag: ${ex.amount}` } }] : []),
								...(ex.due_date ? [{ type: 'due_date', value: ex.due_date, currency: null, confidence: 0.85, reason: 'Beschriftung "Fällig"', source: { offset: 20, length: 18, excerpt: `Fällig: ${ex.due_date}` } }] : []),
								...(ex.facts ?? []).map((f) => ({ type: f.type, value: f.value, currency: f.currency ?? null, confidence: 0.8, reason: `Beschriftung "${f.type}"`, source: { offset: 60, length: f.value.length, excerpt: f.value } })),
								...(ex.reference ? [{ type: 'invoice_number', value: ex.reference, currency: null, confidence: 0.9, reason: 'Beschriftung "Rechnungsnummer"', source: { offset: 40, length: 20, excerpt: `Rechnungsnummer: ${ex.reference}` } }] : [])
							]
						}
					: null,
				...extra
			};
		};
		for (let i = 0; i < count; i++) {
			const doc = base(i, options.title ?? `Seed ${String(i + 1).padStart(3, '0')}`);
			if (options.mail) {
				const mail = base(i, `${doc.title} (Mail)`, {
					file: { mime: 'message/rfc822', bytes: Buffer.from('From: a@example.org\r\nSubject: Synthetic\r\n\r\nSynthetic mail'), sha256: randomUUID(), name: 'mail.eml' },
					source: 'mail',
					html: '<p>Synthetische Mail <script>window.__mailxss=1</script></p>',
					extraction: null
				});
				d.docs.push(mail);
				doc.mailId = mail.id;
			}
			d.docs.push(doc);
			const type = d.types.find((t) => t.name === 'Rechnung');
			for (let n = 0; n < (options.suggestions ?? (options.suggest ? 1 : 0)); n++) {
				if (!doc.extraction || !type) break;
				d.admin.suggestions.push({
					id: randomUUID(),
					document_id: doc.id,
					kind: 'type',
					value: { document_type_id: type.id },
					source: 'extraction',
					rule_id: null,
					rule_version: null,
					confidence: 0.8,
					reason: 'Erkannte Art: Rechnung',
					evidence: {},
					state: 'open',
					applied_automatically: false,
					decided_at: null,
					created_at: new Date(Date.now() + i + n).toISOString()
				});
			}
		}
	}

	/** Id of the folder at `a/b/c`, created as far as missing. */
	function folderPath(d: TenantData, path: string): string {
		let parent: string | null = null;
		for (const name of path.split('/')) {
			let folder: MockFolder | undefined = d.folders.find((f) => f.parent_id === parent && f.name === name);
			if (!folder) d.folders.push((folder = newFolder(name, parent)));
			parent = folder.id;
		}
		return parent!;
	}

	/** Name of a contact of the tenant (the invoice mock shows suppliers of foreign orders by name). */
	const contactName = (tenantId: string, id: string): string | undefined => tenantData(tenantId).contacts.find((c) => c.id === id)?.name;

	/** Stored bytes of the tenant (settings page: used storage). */
	const usedBytes = (tenantId: string): number => tenantData(tenantId).docs.reduce((sum, doc) => sum + doc.file.bytes.length, 0);

	const contactsOf = (tenantId: string): MockContact[] => tenantData(tenantId).contacts;
	return { handle, contacts, takeover, seedContacts, links, reset, seed, contactName, contactsOf, usedBytes };
}
