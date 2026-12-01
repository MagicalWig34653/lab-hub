import { randomUUID } from 'node:crypto';
import type { DmsContext } from './dms.ts';

/**
 * Mock of the invoice document routes the WP-F6a slice uses (contracts/openapi.yaml: invoice/document-types, invoice/documents,
 * finalize, convert). Test double with synthetic data only. Mirrors the backend rules that the UI depends on: server-side totals,
 * numbers only at finalize (one series per kind: AN, AB, LS, RE, GS), conversions only along `CONVERSIONS`, `order_state` and
 * `order_origin` derived from the links (WP-R2b), final documents are immutable.
 */

type Kind = 'quote' | 'order_confirmation' | 'delivery_note' | 'invoice' | 'credit_note';
const PREFIX: Record<Kind, string> = { quote: 'AN', order_confirmation: 'AB', delivery_note: 'LS', invoice: 'RE', credit_note: 'GS' };
const CONVERSIONS: Partial<Record<Kind, Kind[]>> = {
	quote: ['order_confirmation', 'delivery_note', 'invoice'],
	order_confirmation: ['delivery_note', 'invoice'],
	delivery_note: ['invoice']
};

interface Line {
	id: string;
	position: number;
	kind: 'item';
	item_id: null;
	description: string;
	unit: null;
	quantity: string;
	second_quantity: null;
	unit_price: string;
	tax_rate: string;
	discount_kind: null;
	discount_value: null;
}

interface Doc {
	id: string;
	document_type_id: string;
	kind: Kind;
	contact_id: string | null;
	status: 'draft' | 'final';
	number: string | null;
	issue_date: string;
	delivery_date: string | null;
	note: string | null;
	currency: string;
	lines: Line[];
	created_at: string;
	from: string | null; // conversion source
}

interface TenantState {
	types: { id: string; code: string; name: string; kind: Kind; default_series_id: string | null; active: boolean; created_at: string; updated_at: string }[];
	docs: Doc[];
	counters: Record<string, number>;
}

const cents = (value: string) => Math.round(Number(value) * 100);
const money = (c: number) => (c / 100).toFixed(2);

function totals(doc: Doc) {
	let net = 0;
	let tax = 0;
	for (const l of doc.lines) {
		const lineNet = Math.round(Number(l.quantity) * cents(l.unit_price));
		net += lineNet;
		tax += Math.round((lineNet * Number(l.tax_rate)) / 100);
	}
	return { net_total: money(net), tax_total: money(tax), gross_total: money(net + tax) };
}

export function createInvoiceMock() {
	const tenants = new Map<string, TenantState>();

	function state(tenantId: string): TenantState {
		let s = tenants.get(tenantId);
		if (!s) {
			const now = new Date().toISOString();
			s = {
				types: (Object.keys(PREFIX) as Kind[]).map((kind) => ({
					id: randomUUID(),
					code: kind,
					name: kind,
					kind,
					default_series_id: randomUUID(),
					active: true,
					created_at: now,
					updated_at: now
				})),
				docs: [],
				counters: {}
			};
			tenants.set(tenantId, s);
		}
		return s;
	}

	/** Derived like the backend: only final orders have a state, drafts and other kinds none. */
	function derived(s: TenantState, doc: Doc) {
		if (doc.kind !== 'order_confirmation') return { order_origin: null, order_state: null };
		const origin = doc.from ? 'quote' : 'direct';
		if (doc.status !== 'final') return { order_origin: origin, order_state: null };
		const children = s.docs.filter((d) => d.from === doc.id && d.status === 'final');
		const viaNote = children.some((n) => n.kind === 'delivery_note' && s.docs.some((i) => i.from === n.id && i.kind === 'invoice' && i.status === 'final'));
		const invoiced = children.some((d) => d.kind === 'invoice') || viaNote;
		const delivered = children.some((d) => d.kind === 'delivery_note');
		return { order_origin: origin, order_state: invoiced ? 'invoiced' : delivered ? 'delivered' : 'open' };
	}

	function view(s: TenantState, doc: Doc, full: boolean) {
		const base = {
			id: doc.id,
			document_type_id: doc.document_type_id,
			kind: doc.kind,
			contact_id: doc.contact_id,
			series_id: null,
			status: doc.status,
			number: doc.number,
			counter_value: doc.number ? Number(doc.number.split('-')[1]) : null,
			issue_date: doc.issue_date,
			due_date: null,
			delivery_date: doc.delivery_date,
			currency: doc.currency,
			price_mode: 'net',
			discount_percent: '0',
			discount_amount: null,
			rounding_mode: 'halfAwayFromZero',
			header_text: null,
			footer_text: null,
			note: doc.note,
			buyer_reference: null,
			discount_total: '0.00',
			skonto_percent: null,
			skonto_days: null,
			tax_regime: doc.status === 'final' ? 'standard' : null,
			sender: null,
			recipient: null,
			content_hash: null,
			finalized_at: doc.status === 'final' ? doc.created_at : null,
			finalized_by: null,
			rev: 1,
			created_at: doc.created_at,
			updated_at: doc.created_at,
			...totals(doc),
			...derived(s, doc)
		};
		return full ? { ...base, lines: doc.lines, charges: [], tax_totals: [] } : base;
	}

	function handle(ctx: DmsContext): boolean {
		if (ctx.parts[0] !== 'invoice') return false;
		const s = state(ctx.tenantId);
		const can = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const [, resource, id, action] = ctx.parts;

		if (ctx.method === 'GET' && resource === 'document-types' && !id) {
			can('invoice.master.read');
			ctx.send(200, { items: s.types });
			return true;
		}
		if (resource !== 'documents') return false;

		if (ctx.method === 'GET' && !id) {
			can('invoice.document.read');
			const kind = ctx.query.get('kind');
			const status = ctx.query.get('status');
			const items = s.docs
				.filter((d) => (!kind || d.kind === kind) && (!status || d.status === status))
				.sort((a, b) => b.created_at.localeCompare(a.created_at))
				.map((d) => view(s, d, false));
			ctx.send(200, { items });
			return true;
		}
		if (ctx.method === 'GET' && id && !action) {
			can('invoice.document.read');
			const doc = s.docs.find((d) => d.id === id);
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			ctx.send(200, view(s, doc, true));
			return true;
		}
		if (ctx.method === 'POST' && !id) {
			can('invoice.document.create');
			const type = s.types.find((t) => t.id === ctx.json.document_type_id);
			if (!type) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			const lines = Array.isArray(ctx.json.lines) ? (ctx.json.lines as Record<string, string>[]) : [];
			const doc: Doc = {
				id: randomUUID(),
				document_type_id: type.id,
				kind: type.kind,
				contact_id: typeof ctx.json.contact_id === 'string' ? ctx.json.contact_id : null,
				status: 'draft',
				number: null,
				issue_date: String(ctx.json.issue_date ?? new Date().toISOString().slice(0, 10)),
				delivery_date: typeof ctx.json.delivery_date === 'string' ? ctx.json.delivery_date : null,
				note: typeof ctx.json.note === 'string' ? ctx.json.note : null,
				currency: 'EUR',
				lines: lines.map((l, i) => ({
					id: randomUUID(),
					position: i + 1,
					kind: 'item',
					item_id: null,
					description: l.description,
					unit: null,
					quantity: l.quantity,
					second_quantity: null,
					unit_price: l.unit_price,
					tax_rate: l.tax_rate,
					discount_kind: null,
					discount_value: null
				})),
				created_at: new Date(Date.now() + s.docs.length).toISOString(),
				from: null
			};
			s.docs.push(doc);
			ctx.send(201, view(s, doc, true));
			return true;
		}
		const doc = id ? s.docs.find((d) => d.id === id) : undefined;
		if (ctx.method === 'POST' && id && action === 'finalize') {
			can('invoice.document.finalize');
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (doc.status !== 'draft') ctx.fail(409, 'document_final_immutable', 'Beleg ist abgeschlossen');
			if (!doc.contact_id) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			s.counters[doc.kind] = (s.counters[doc.kind] ?? 0) + 1;
			doc.number = `${PREFIX[doc.kind]}-${String(s.counters[doc.kind]).padStart(4, '0')}`;
			doc.status = 'final';
			ctx.send(200, view(s, doc, true));
			return true;
		}
		if (ctx.method === 'POST' && id && action === 'convert') {
			can('invoice.document.create');
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (doc.status !== 'final') ctx.fail(409, 'document_not_final', 'Beleg ist nicht abgeschlossen');
			const type = s.types.find((t) => t.id === ctx.json.document_type_id);
			if (!type) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			if (!CONVERSIONS[doc.kind]?.includes(type.kind)) ctx.fail(422, 'validation_failed', 'Umwandlung nicht erlaubt');
			const copy: Doc = {
				...doc,
				id: randomUUID(),
				document_type_id: type.id,
				kind: type.kind,
				status: 'draft',
				number: null,
				lines: doc.lines.map((l) => ({ ...l, id: randomUUID() })),
				created_at: new Date(Date.now() + s.docs.length).toISOString(),
				from: doc.id
			};
			s.docs.push(copy);
			ctx.send(201, view(s, copy, true));
			return true;
		}
		return false;
	}

	return { handle, reset: () => tenants.clear() };
}
