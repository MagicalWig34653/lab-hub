import type { MockContact } from './contacts.ts';
import { tableAnswer } from './table.ts';
import { randomUUID } from 'node:crypto';
import { formatProblem, formatScope, previewNumber } from '../src/lib/modules-impl/invoice/masters.ts';
import { defaultSender, once, patchSender, senderView } from './contacts.ts';
import { createLayoutsMock } from './layouts.ts';
import type { DmsContext } from './dms.ts';

/**
 * Mock of the invoice document routes the WP-F6a slice uses (contracts/openapi.yaml: invoice/document-types, invoice/documents,
 * finalize, convert). Test double with synthetic data only. Mirrors the backend rules that the UI depends on: server-side totals,
 * numbers only at finalize (one series per kind: AN, AB, LS, RE, GS), conversions only along `CONVERSIONS`, `order_state` and
 * `order_origin` derived from the links (WP-R2b), final documents are immutable. Master data (card 3E3CDA78): number series and
 * document types with the backend rules (code unique, format checked, a series with numbers keeps its format and stays, a type
 * used by documents stays); the number at finalize comes from the type's series. A tenant starts with one type and series per kind
 * (`<PREFIX>-{N:4}`) unless `fresh()` was called: then it starts empty like a real tenant. Card 87A186A3: due date, payments on the
 * invoice, credit notes (negative quantities, never more than the invoice) and the reasons why an e-invoice is missing. Card
 * 694E14F5: headings, units, intro and closing text (a new invoice starts with those of the company), service date as a day or a
 * month (an invoice is not finalized without one) and the preview of a draft.
 */

type Kind = 'quote' | 'order_confirmation' | 'delivery_note' | 'invoice' | 'credit_note';
/** Names as a company sets them up. */
const NAMES: Record<Kind, [type: string, series: string]> = {
	quote: ['Angebot', 'Angebote'],
	order_confirmation: ['Auftrag', 'Aufträge'],
	delivery_note: ['Lieferschein', 'Lieferscheine'],
	invoice: ['Rechnung', 'Rechnungen'],
	credit_note: ['Gutschrift', 'Gutschriften']
};
const PREFIX: Record<Kind, string> = { quote: 'AN', order_confirmation: 'AB', delivery_note: 'LS', invoice: 'RE', credit_note: 'GS' };
const CONVERSIONS: Partial<Record<Kind, Kind[]>> = {
	quote: ['order_confirmation', 'delivery_note', 'invoice'],
	order_confirmation: ['delivery_note', 'invoice'],
	delivery_note: ['invoice']
};

interface Line {
	id: string;
	position: number;
	kind: 'item' | 'text' | 'heading';
	item_id: string | null;
	description: string;
	unit: string | null;
	quantity: string | null;
	second_quantity: null;
	unit_price: string | null;
	tax_rate: string | null;
	discount_kind: null;
	discount_value: null;
}

interface Doc {
	/** Counts the changes of a draft; missing: 1. */
	rev?: number;
	id: string;
	document_type_id: string;
	kind: Kind;
	contact_id: string | null;
	status: 'draft' | 'final';
	number: string | null;
	issue_date: string;
	delivery_date: string | null;
	delivery_period: 'day' | 'month';
	header_text: string | null;
	footer_text: string | null;
	note: string | null;
	currency: string;
	lines: Line[];
	created_at: string;
	from: string | null; // conversion source
	counter: number | null;
	series_id?: string | null; // set at finalize
	due_date?: string | null;
	buyer_reference?: string | null;
	credit_of?: string | null; // the invoice a credit note belongs to
	payments?: Payment[];
	missing?: { facturx: string[]; xrechnung: string[] }; // what the e-invoice lacked at finalize
}

interface Payment {
	id: string;
	payment_id: string;
	paid_on: string;
	method: string;
	amount: string;
	key: string | null;
}

interface Series {
	id: string;
	code: string;
	name: string;
	number_format: string;
	start_number: number;
	active: boolean;
	created_at: string;
	updated_at: string;
}

interface TenantState {
	types: { id: string; code: string; name: string; kind: Kind; default_series_id: string | null; active: boolean; created_at: string; updated_at: string }[];
	series: Series[];
	docs: Doc[];
	counters: Record<string, number>;
}

const cents = (value: string) => Math.round(Number(value) * 100);
const money = (c: number) => (c / 100).toFixed(2);

function totals(doc: Doc) {
	let net = 0;
	let tax = 0;
	for (const l of doc.lines) {
		if (l.unit_price == null) continue; // text or heading
		const lineNet = Math.round(Number(l.quantity) * cents(l.unit_price));
		net += lineNet;
		tax += Math.round((lineNet * Number(l.tax_rate)) / 100);
	}
	return { net_total: money(net), tax_total: money(tax), gross_total: money(net + tax) };
}

type ForeignStatus = 'requested' | 'ordered' | 'in_progress' | 'delivered' | 'checked' | 'cancelled';
const FLOW: ForeignStatus[] = ['requested', 'ordered', 'in_progress', 'delivered', 'checked'];
const ACTIVE: ForeignStatus[] = ['requested', 'ordered', 'in_progress'];

interface ForeignEvent {
	id: string;
	at: string;
	actor: string;
	kind: 'created' | 'status' | 'updated';
	from_status: ForeignStatus | null;
	to_status: ForeignStatus | null;
	note: string | null;
	fields: string[] | null;
	source: 'manual';
}

interface Foreign {
	id: string;
	document_id: string;
	supplier_id: string;
	what: string;
	ordered_on: string | null;
	promised_on: string | null;
	cost: string | null;
	currency: string;
	status: ForeignStatus;
	rev: number;
	created_at: string;
	updated_at: string;
	events: ForeignEvent[];
}

const WARN_DAYS = 3;
const MOCK_ACTOR = '00000000-0000-4000-8000-000000000001';
const dayNumber = (iso: string) => Math.floor(Date.parse(`${iso}T00:00:00Z`) / 86_400_000);
const today = () => new Date().toISOString().slice(0, 10);
/** `If-Match` with an older revision than the stored one answers 412; without the header nothing is checked (like the backend). */
function checkRevision(ctx: DmsContext, rev: number) {
	const read = ctx.headers['if-match'];
	if (typeof read === 'string' && Number(read.replaceAll('"', '')) !== rev) ctx.fail(412, 'precondition_failed', 'Veraltet');
}

/** `contactName` resolves a supplier contact of the tenant (contacts live in the DMS mock). */
interface Item {
	id: string;
	sku: string | null;
	name: string;
	description: string | null;
	unit: string | null;
	unit_price: string;
	price_includes_tax: boolean;
	tax_rate: string;
	track_stock: boolean;
	stock_quantity: string | null;
	active: boolean;
	created_at: string;
	updated_at: string;
}

export function createInvoiceMock(
	contactName: (tenantId: string, id: string) => string | undefined = () => undefined,
	contactsOf: (tenantId: string) => MockContact[] = () => []
) {
	const tenants = new Map<string, TenantState>();
	const foreign = new Map<string, Foreign[]>();
	let seedMasters = true;
	/** Sender data; `null`: nothing stored (`GET settings` says configured=false, finalize answers 422 like the backend). */
	let sender = defaultSender();
	const layouts = createLayoutsMock();

	function state(tenantId: string): TenantState {
		let s = tenants.get(tenantId);
		if (!s) {
			const now = new Date().toISOString();
			const kinds = seedMasters ? (Object.keys(PREFIX) as Kind[]) : [];
			const series: Series[] = kinds.map((kind) => ({ id: randomUUID(), code: kind, name: NAMES[kind][1], number_format: `${PREFIX[kind]}-{N:4}`, start_number: 1, active: true, created_at: now, updated_at: now }));
			s = {
				types: kinds.map((kind, i) => ({
					id: randomUUID(),
					code: kind,
					name: NAMES[kind][0],
					kind,
					default_series_id: series[i].id,
					active: true,
					created_at: now,
					updated_at: now
				})),
				series,
				docs: [],
				counters: {}
			};
			tenants.set(tenantId, s);
		}
		return s;
	}

	/** Counter key like `InvoiceNumbering.counterKey`: per series and, by the format, per year or month (UTC). */
	function counterKey(series: Series, date: Date): string {
		const scope = formatScope(series.number_format);
		const y = date.getUTCFullYear();
		const m = String(date.getUTCMonth() + 1).padStart(2, '0');
		return scope === 'per_month' ? `${series.id}-${y}-${m}` : scope === 'per_year' ? `${series.id}-${y}` : series.id;
	}
	const inUse = (s: TenantState, series: Series) => Object.keys(s.counters).some((k) => k === series.id || k.startsWith(`${series.id}-`));
	const byName = <T extends { name: string; id: string }>(list: T[]) => [...list].sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()) || a.id.localeCompare(b.id));

	function seriesView(s: TenantState, series: Series) {
		const next = (s.counters[counterKey(series, new Date())] ?? series.start_number - 1) + 1;
		return {
			...series,
			counter_scope: formatScope(series.number_format),
			in_use: inUse(s, series),
			numbers_issued: s.docs.some((d) => d.series_id === series.id && d.number !== null),
			next_number: next,
			next_number_preview: previewNumber(series.number_format, { counter: next, date: new Date() })
		};
	}

	/** Series and document types (WP-R1 routes); returns false for other resources. */
	function handleMasters(ctx: DmsContext, s: TenantState, resource: string, id: string | undefined): boolean {
		if (resource !== 'series' && resource !== 'document-types') return false;
		const can = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const b = ctx.json;
		const now = new Date().toISOString();
		const text = (key: string, max: number) => {
			const v = b[key];
			if (typeof v !== 'string' || !v.trim() || v.length > max) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			return v.trim();
		};
		const code = () => {
			const v = b.code;
			if (typeof v !== 'string' || !/^[a-z][a-z0-9_]{0,39}$/.test(v)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			return v;
		};
		if (ctx.method === 'GET' && !id) {
			can('invoice.master.read');
			ctx.send(200, { items: resource === 'series' ? byName(s.series).map((x) => seriesView(s, x)) : byName(s.types) });
			return true;
		}
		can('invoice.master.manage');
		if (resource === 'series') {
			const format = () => {
				const v = typeof b.number_format === 'string' ? b.number_format.trim() : '';
				if (formatProblem(v)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
				return v;
			};
			const number = (key: string, standard: number) => {
				const v = b[key] ?? standard;
				if (typeof v !== 'number' || !Number.isInteger(v) || v < 1) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
				return v;
			};
			if (ctx.method === 'POST' && !id) {
				const series: Series = { id: randomUUID(), code: code(), name: text('name', 100), number_format: format(), start_number: number('start_number', 1), active: b.active !== false, created_at: now, updated_at: now };
				if (s.series.some((x) => x.code === series.code)) ctx.fail(409, 'conflict', 'Konflikt');
				const next = number('next_number', series.start_number);
				s.series.push(series);
				if (next > 1 || next !== series.start_number) s.counters[counterKey(series, new Date())] = next - 1;
				ctx.send(201, seriesView(s, series));
				return true;
			}
			const series = s.series.find((x) => x.id === id);
			if (!series) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (ctx.method === 'PATCH') {
				if ('number_format' in b) {
					const next = format();
					if (next !== series.number_format && inUse(s, series)) ctx.fail(409, 'series_in_use', 'Serie benutzt');
					series.number_format = next;
				}
				if ('start_number' in b) series.start_number = number('start_number', 1);
				if ('name' in b) series.name = text('name', 100);
				if ('active' in b) series.active = b.active === true;
				series.updated_at = now;
				ctx.send(200, seriesView(s, series));
				return true;
			}
			if (ctx.method === 'DELETE') {
				if (inUse(s, series)) ctx.fail(409, 'series_in_use', 'Serie benutzt');
				if (s.types.some((t) => t.default_series_id === series.id)) ctx.fail(409, 'conflict', 'Konflikt');
				s.series = s.series.filter((x) => x !== series);
				ctx.send(204);
				return true;
			}
			return false;
		}
		const seriesRef = () => {
			const v = b.default_series_id;
			if (v === null || v === undefined) return null;
			if (typeof v !== 'string' || !s.series.some((x) => x.id === v)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			return v;
		};
		if (ctx.method === 'POST' && !id) {
			const kind = b.kind as Kind;
			if (!(kind in PREFIX)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			const type = { id: randomUUID(), code: code(), name: text('name', 100), kind, default_series_id: seriesRef(), active: b.active !== false, created_at: now, updated_at: now };
			if (s.types.some((x) => x.code === type.code)) ctx.fail(409, 'conflict', 'Konflikt');
			s.types.push(type);
			ctx.send(201, type);
			return true;
		}
		const type = s.types.find((x) => x.id === id);
		if (!type) ctx.fail(404, 'not_found', 'Nicht gefunden');
		if (ctx.method === 'PATCH') {
			if ('name' in b) type.name = text('name', 100);
			if ('default_series_id' in b) type.default_series_id = seriesRef();
			if ('active' in b) type.active = b.active === true;
			type.updated_at = now;
			ctx.send(200, type);
			return true;
		}
		if (ctx.method === 'DELETE') {
			if (s.docs.some((d) => d.document_type_id === type.id)) ctx.fail(409, 'conflict', 'Konflikt');
			s.types = s.types.filter((x) => x !== type);
			ctx.send(204);
			return true;
		}
		return false;
	}

	/** Articles (card 3FC0EF22): the number is unique, the net and gross price are derived like in the database. */
	const articles = new Map<string, Item[]>();
	const places = (value: number) => (Math.round(value * 10_000) / 10_000).toFixed(4);
	function itemView(x: Item) {
		const factor = 1 + Number(x.tax_rate) / 100;
		const price = Number(x.unit_price);
		return { ...x, net_unit_price: places(x.price_includes_tax ? price / factor : price), gross_unit_price: places(x.price_includes_tax ? price : price * factor) };
	}
	function newItem(input: Record<string, unknown>): Item {
		const now = new Date().toISOString();
		return {
			id: randomUUID().toUpperCase(), sku: null, name: '', description: null, unit: null, unit_price: '0', price_includes_tax: false,
			tax_rate: '19', track_stock: false, stock_quantity: null, active: true, ...input, created_at: now, updated_at: now
		} as Item;
	}
	function seedItems(tenantId: string, list: Record<string, unknown>[]) {
		articles.set(tenantId, list.map(newItem));
	}
	function handleItems(ctx: DmsContext, id: string | undefined): boolean {
		const can = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const list = articles.get(ctx.tenantId) ?? [];
		articles.set(ctx.tenantId, list);
		const taken = (sku: unknown, except?: Item) => typeof sku === 'string' && list.some((x) => x !== except && x.sku?.toLowerCase() === sku.toLowerCase());
		if (ctx.method === 'GET' && !id) {
			can('invoice.master.read');
			ctx.send(
				200,
				tableAnswer(
					{
						entries: list,
						text: (x) => `${x.name} ${x.sku ?? ''}`,
						facets: [
							{ name: 'unit', value: (x) => x.unit ?? '' },
							{ name: 'tax_rate', value: (x) => String(Number(x.tax_rate)) },
							{ name: 'active', value: (x) => String(x.active) }
						],
						sorts: { name: (x) => x.name, sku: (x) => x.sku ?? '', unit: (x) => x.unit ?? '', price: (x) => Number(x.unit_price), tax: (x) => Number(x.tax_rate) },
						defaultSort: ['name', false]
					},
					ctx.query,
					itemView
				)
			);
			return true;
		}
		if (ctx.method === 'POST' && !id) {
			can('invoice.master.manage');
			const unique = once(ctx, list);
			if (!unique) return true;
			if (taken(ctx.json.sku)) ctx.fail(409, 'conflict', 'Konflikt');
			const item = newItem(ctx.json);
			item.unit_price = places(Number(item.unit_price));
			item.tax_rate = places(Number(item.tax_rate));
			list.push(item);
			unique.send(201, itemView(item));
			return true;
		}
		can(ctx.method === 'GET' ? 'invoice.master.read' : 'invoice.master.manage');
		const item = list.find((x) => x.id === id);
		if (!item) ctx.fail(404, 'not_found', 'Nicht gefunden');
		if (ctx.method === 'GET') ctx.send(200, itemView(item));
		else if (ctx.method === 'PATCH') {
			if (taken(ctx.json.sku, item)) ctx.fail(409, 'conflict', 'Konflikt');
			Object.assign(item, ctx.json, { updated_at: new Date().toISOString() });
			item.unit_price = places(Number(item.unit_price));
			item.tax_rate = places(Number(item.tax_rate));
			ctx.send(200, itemView(item));
		} else if (ctx.method === 'DELETE') {
			// like the foreign key of the database: a stored line keeps the article
			if (state(ctx.tenantId).docs.some((d) => d.lines.some((l) => l.item_id === item.id))) ctx.fail(409, 'conflict', 'Konflikt');
			list.splice(list.indexOf(item), 1);
			ctx.send(204);
		} else return false;
		return true;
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
			series_id: doc.series_id ?? null,
			status: doc.status,
			number: doc.number,
			counter_value: doc.counter,
			issue_date: doc.issue_date,
			due_date: doc.due_date ?? null,
			delivery_date: doc.delivery_date,
			delivery_period: doc.delivery_period,
			currency: doc.currency,
			price_mode: 'net',
			discount_percent: '0',
			discount_amount: null,
			rounding_mode: 'halfAwayFromZero',
			header_text: doc.header_text,
			footer_text: doc.footer_text,
			note: doc.note,
			buyer_reference: doc.buyer_reference ?? null,
			discount_total: '0.00',
			skonto_percent: null,
			skonto_days: null,
			tax_regime: doc.status === 'final' ? 'standard' : null,
			sender: null,
			recipient: null,
			content_hash: null,
			finalized_at: doc.status === 'final' ? doc.created_at : null,
			finalized_by: null,
			rev: doc.rev ?? 1,
			created_at: doc.created_at,
			updated_at: doc.created_at,
			...totals(doc),
			...derived(s, doc)
		};
		return full ? { ...base, lines: doc.lines, charges: [], tax_totals: [] } : base;
	}

	/** Both lists name the customer and include the payment state when permitted. */
	/** The state filter of the list: what the row's badge says, as the backend maps it. */
	function listState(s: TenantState, d: Doc): string {
		if (d.status !== 'final') return d.status;
		if (d.kind !== 'invoice') return 'final';
		const payment = balance(s, d).payment_state;
		if (payment === 'overdue') return 'overdue';
		if (payment === 'open' || payment === 'partial') return 'open';
		return payment === 'credited' ? 'cancelled' : 'paid';
	}

	function documentTable(ctx: DmsContext, s: TenantState) {
		const param = (name: string) => ctx.query.get(name);
		const unpaid = param('unpaid');
		const entries = s.docs.map((d) => ({ d, row: listed(ctx, s, d) as Record<string, unknown> & { contact_name: string | null }, state: listState(s, d) }));
		return tableAnswer(
			{
				entries,
				text: ({ d, row }) => `${d.number ?? ''} ${row.contact_name ?? ''} ${JSON.stringify(row)}`,
				where: ({ d, row, state }) => {
					const total = Number(row.gross_total);
					return (
						(!param('status') || d.status === param('status')) &&
						(!param('from') || d.issue_date >= param('from')!) &&
						(!param('to') || d.issue_date <= param('to')!) &&
						(!param('min') || total >= Number(param('min'))) &&
						(!param('max') || total <= Number(param('max'))) &&
						(!unpaid ||
							((state === 'open' || state === 'overdue') &&
								(unpaid === 'open' || (unpaid === 'overdue' ? state === 'overdue' : Boolean(d.due_date) && d.due_date! >= isoDay(0) && d.due_date! <= isoDay(7)))))
					);
				},
				facets: [
					{ name: 'kind', value: ({ d }) => d.kind },
					{ name: 'state', value: ({ state }) => state },
					{ name: 'contact', param: 'contact_id', value: ({ d }) => d.contact_id ?? '', label: ({ row }) => row.contact_name ?? '–' },
					{ name: 'year', param: 'year', value: ({ d }) => d.issue_date.slice(0, 4) },
					{ name: 'currency', value: ({ row }) => String(row.currency) }
				],
				sorts: {
					created: ({ d }) => d.created_at,
					date: ({ d }) => d.issue_date,
					number: ({ d }) => d.number ?? '',
					kind: ({ d }) => ['quote', 'order_confirmation', 'delivery_note', 'invoice', 'credit_note'].indexOf(d.kind),
					customer: ({ row }) => row.contact_name ?? '',
					total: ({ row }) => Number(row.gross_total),
					state: ({ state }) => ['overdue', 'open', 'draft', 'final', 'paid', 'cancelled'].indexOf(state),
					due: ({ d }) => d.due_date ?? '9999'
				},
				defaultSort: ['created', true]
			},
			ctx.query,
			({ row }) => row
		);
	}

	function customerTable(ctx: DmsContext, s: TenantState) {
		const payments = ctx.permissions.includes('invoice.payment.read');
		const entries = contactsOf(ctx.tenantId)
			.filter((c) => c.is_customer && !c.merged_into)
			.map((c) => ({
				id: c.id,
				name: c.name,
				city: c.addresses[0]?.city ?? null,
				email: c.emails[0]?.email ?? null,
				vat_id: c.vat_id,
				open_invoices: payments ? s.docs.filter((d) => d.contact_id === c.id && ['open', 'overdue'].includes(listState(s, d))).length : null
			}));
		return tableAnswer(
			{
				entries,
				text: (c) => `${c.name} ${c.vat_id ?? ''} ${c.email ?? ''} ${c.city ?? ''}`,
				facets: [
					{ name: 'city', value: (c) => c.city ?? '' },
					{ name: 'open', value: (c) => (c.open_invoices ? 'true' : '') }
				],
				sorts: { name: (c) => c.name.toLowerCase(), city: (c) => (c.city ?? '').toLowerCase(), email: (c) => (c.email ?? '').toLowerCase(), open: (c) => c.open_invoices ?? 0 },
				defaultSort: ['name', false]
			},
			ctx.query,
			(c) => c
		);
	}

	function listed(ctx: DmsContext, s: TenantState, d: Doc) {
		const bill = ctx.permissions.includes('invoice.payment.read') && d.kind === 'invoice' && d.status === 'final' ? balance(s, d) : null;
		return { ...view(s, d, false), contact_name: (d.contact_id && contactName(ctx.tenantId, d.contact_id)) || null, payment_state: bill?.payment_state ?? null };
	}

	/** Payments and credit notes of a final invoice (`GET documents/{id}/balance`). */
	function balance(s: TenantState, doc: Doc): Record<string, unknown> & { total_balance: string; credited: string; payment_state: string } {
		const entry = ({ key: _key, ...p }: Payment) => ({ ...p, confirmed_at: doc.created_at, confirmed_by: MOCK_ACTOR });
		const refundsOf = (n: Doc) => (n.payments ?? []).map((p) => ({ ...entry(p), credit_note_id: n.id, credit_note_number: n.number }));
		const sum = (list: Payment[] = []) => list.reduce((total, p) => total + cents(p.amount), 0);
		if (doc.kind === 'credit_note') {
			// what can still go back: the rest of the note, at most the credit the customer has on the invoice
			const left = -cents(totals(doc).gross_total) - sum(doc.payments);
			const invoice = s.docs.find((d) => d.id === doc.credit_of);
			const refundable = Math.max(0, Math.min(left, invoice ? -cents(balance(s, invoice).total_balance) : left));
			const state = refundable > 0 ? 'overpaid' : 'settled';
			return {
				document_id: doc.id, currency: doc.currency, gross_total: totals(doc).gross_total, paid: '0.00', skonto: '0.00', credited: '0.00', refunded: money(sum(doc.payments)),
				open_balance: money(-left), total_balance: money(-refundable), payment_status: state, payment_state: state, skonto_terms: null,
				allocations: [], refunds: refundsOf(doc), credit_notes: []
			};
		}
		const notes = s.docs.filter((d) => d.credit_of === doc.id && d.status === 'final');
		const refunded = notes.reduce((total, n) => total + sum(n.payments), 0);
		const gross = cents(totals(doc).gross_total);
		const paid = (doc.payments ?? []).reduce((sum, p) => sum + cents(p.amount), 0);
		const credited = notes.reduce((sum, n) => sum - cents(totals(n).gross_total), 0);
		const rest = gross - paid - credited + refunded;
		const status = rest < 0 ? 'overpaid' : rest === 0 ? 'settled' : paid + credited > 0 ? 'partial' : 'open';
		return {
			document_id: doc.id,
			currency: doc.currency,
			gross_total: money(gross),
			paid: money(paid),
			skonto: '0.00',
			credited: money(credited),
			refunded: money(refunded),
			open_balance: money(gross - paid),
			total_balance: money(rest),
			payment_status: status,
			payment_state: rest > 0 && pastDue(doc) ? 'overdue' : status === 'settled' && paid === refunded ? 'credited' : status,
			skonto_terms: null,
			allocations: (doc.payments ?? []).map((p) => ({ ...entry(p), skonto_amount: '0.00', overpayment: false })),
			refunds: notes.flatMap(refundsOf),
			credit_notes: notes.map((n) => ({ id: n.id, number: n.number, gross_total: totals(n).gross_total }))
		};
	}
	const plusDays = (iso: string, days: number) => new Date(Date.parse(`${iso}T00:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
	const dueOf = (issue: string) => plusDays(issue, Number(senderView(sender).payment_term_days ?? 14));

	const asLines = (value: unknown): Line[] =>
		(value as Partial<Line>[]).map((l, i) => ({
			id: randomUUID(),
			position: i + 1,
			kind: l.kind ?? 'item',
			item_id: l.item_id ?? null,
			description: l.description ?? '',
			unit: l.unit ?? null,
			quantity: l.quantity ?? null,
			second_quantity: null,
			unit_price: l.unit_price ?? null,
			tax_rate: l.tax_rate ?? null,
			discount_kind: null,
			discount_value: null
		}));
	const company = (field: 'header_text' | 'footer_text') => (senderView(sender)[field] as string | null | undefined) ?? null;
	/** Intro and closing text: what was sent, else a new invoice starts with the texts of the company. */
	const texts = (body: Record<string, unknown>, kind: Kind) => {
		const text = (field: 'header_text' | 'footer_text') => (field in body ? (body[field] as string | null) : kind === 'invoice' ? company(field) : null);
		return { header_text: text('header_text'), footer_text: text('footer_text') };
	};
	/** Of a service month the last day is stored. */
	const supplied = (body: Record<string, unknown>, before: Pick<Doc, 'delivery_date' | 'delivery_period'>) => {
		const date = 'delivery_date' in body ? (body.delivery_date as string | null) : before.delivery_date;
		const period = (body.delivery_period as Doc['delivery_period'] | undefined) ?? before.delivery_period;
		const [year, month] = (date ?? '').split('-').map(Number);
		return { delivery_period: period, delivery_date: date && period === 'month' ? new Date(Date.UTC(year, month, 0)).toISOString().slice(0, 10) : date };
	};

	const isoDay = (offset: number) => new Date(Date.now() + offset * 86_400_000).toISOString().slice(0, 10);
	const pastDue = (doc: Doc) => Boolean(doc.due_date && doc.due_date < isoDay(0));

	/** Card 3388EE4C: final invoices that are not settled yet. */
	function handleOpenItems(ctx: DmsContext, s: TenantState, id: string | undefined): boolean {
		if (ctx.method !== 'GET') return false;
		if (!ctx.permissions.includes('invoice.payment.read')) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		const open = s.docs.filter((d) => d.kind === 'invoice' && d.status === 'final' && Number(balance(s, d).total_balance) > 0);
		const filters: Record<string, (d: Doc) => boolean> = {
			open: () => true,
			overdue: pastDue,
			due_soon: (d) => Boolean(d.due_date) && d.due_date! >= isoDay(0) && d.due_date! <= isoDay(7)
		};
		if (id === 'summary') {
			ctx.send(200, { open: open.length, overdue: open.filter(filters.overdue).length, due_soon: open.filter(filters.due_soon).length, warn_days: 7 });
			return true;
		}
		const filter = filters[ctx.query.get('filter') ?? 'open'];
		if (!filter) ctx.fail(422, 'validation_failed', 'Ungültige Eingabe');
		const items = open
			.filter(filter)
			.sort((a, b) => (a.due_date ?? '9999').localeCompare(b.due_date ?? '9999'))
			.map((d) => listed(ctx, s, d));
		ctx.send(200, { items });
		return true;
	}

	function calculated(doc: Doc, lines: Doc['lines']) {
		const priced = { ...doc, lines: lines.filter((l) => l.unit_price != null) };
		const rates = [...new Set(priced.lines.map((l) => String(l.tax_rate)))].sort((a, b) => Number(a) - Number(b));
		const taxTotals = rates.map((rate) => {
			const t = totals({ ...priced, lines: priced.lines.filter((l) => String(l.tax_rate) === rate) });
			return { rate, net: t.net_total, tax: t.tax_total, gross: t.gross_total };
		});
		return { currency: doc.currency, discount_total: '0.00', ...totals(priced), tax_totals: taxTotals };
	}

	function handle(ctx: DmsContext): boolean {
		if (ctx.parts[0] !== 'invoice') return false;
		const s = state(ctx.tenantId);
		const can = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const [, resource, id, action] = ctx.parts;

		if (resource === 'settings' && !id && ctx.method === 'GET') {
			can('invoice.master.read');
			ctx.send(200, senderView(sender));
			return true;
		}
		if (resource === 'settings' && !id && ctx.method === 'PATCH') {
			can('invoice.master.manage');
			const result = patchSender(sender, ctx.json);
			if ('field' in result) ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [result] });
			else ctx.send(200, (sender = result.sender));
			return true;
		}
		if (handleMasters(ctx, s, resource, id)) return true;
		if (resource === 'items') return handleItems(ctx, id);
		if (resource === 'customers' && !id && ctx.method === 'GET') {
			can('contact.contact.read');
			ctx.send(200, customerTable(ctx, s));
			return true;
		}
		if (layouts.handle(ctx)) return true;
		if (resource === 'foreign-orders') return handleForeign(ctx, s);
		if (resource === 'open-items') return handleOpenItems(ctx, s, id);
		if (resource !== 'documents') return false;

		if (ctx.method === 'GET' && !id) {
			can('invoice.document.read');
			ctx.send(200, documentTable(ctx, s));
			return true;
		}
		if (ctx.method === 'GET' && id && !action) {
			can('invoice.document.read');
			const doc = s.docs.find((d) => d.id === id);
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			ctx.send(200, view(s, doc, true));
			return true;
		}
		if (ctx.method === 'DELETE' && id && !action) {
			can('invoice.document.update');
			const draft = s.docs.find((d) => d.id === id);
			if (!draft) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (draft.status !== 'draft') ctx.fail(409, 'document_final_immutable', 'Beleg ist abgeschlossen');
			const read = ctx.headers['if-match'];
			if (read !== undefined && Number(read) !== (draft.rev ?? 1)) ctx.fail(412, 'precondition_failed', 'Inzwischen geaendert');
			s.docs = s.docs.filter((d) => d !== draft);
			ctx.send(204);
			return true;
		}
		if (ctx.method === 'POST' && id === 'calculate' && !action) {
			can('invoice.document.create');
			ctx.send(200, calculated({ currency: String(senderView(sender).currency ?? 'EUR') } as Doc, ctx.json.lines as Doc['lines']));
			return true;
		}
		if (ctx.method === 'POST' && !id) {
			can('invoice.document.create');
			const first = once(ctx, s);
			if (!first) return true;
			ctx = first;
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
				note: typeof ctx.json.note === 'string' ? ctx.json.note : null,
				currency: 'EUR',
				...(type.kind === 'invoice'
					? {
							due_date: 'due_date' in ctx.json ? (ctx.json.due_date as string | null) : dueOf(String(ctx.json.issue_date ?? today())),
							buyer_reference: typeof ctx.json.buyer_reference === 'string' ? ctx.json.buyer_reference : null
						}
					: {}),
				...supplied(ctx.json, { delivery_date: null, delivery_period: 'day' }),
				...texts(ctx.json, type.kind),
				lines: asLines(lines),
				created_at: new Date(Date.now() + s.docs.length).toISOString(),
				from: null,
				counter: null
			};
			s.docs.push(doc);
			ctx.send(201, view(s, doc, true));
			return true;
		}
		const doc = id ? s.docs.find((d) => d.id === id) : undefined;
		// WP-F6b: draft editor (preview, save) and PDF of final documents; the mock has no discounts, charges or renderer
		if (doc && ((ctx.method === 'POST' && action === 'calculate') || (ctx.method === 'PATCH' && !action))) {
			can('invoice.document.update');
			if (doc.status !== 'draft') ctx.fail(409, 'document_final_immutable', 'Beleg ist abgeschlossen');
			const lines = Array.isArray(ctx.json.lines) ? asLines(ctx.json.lines) : doc.lines;
			if (action === 'calculate') {
				ctx.send(200, calculated(doc, lines));
				return true;
			}
			checkRevision(ctx, doc.rev ?? 1);
			Object.assign(doc, ctx.json, { lines }, supplied(ctx.json, doc), { rev: (doc.rev ?? 1) + 1 });
			ctx.send(200, view(s, doc, true));
			return true;
		}
		if (doc && ctx.method === 'POST' && action === 'preview') {
			can('invoice.document.update');
			if (doc.status !== 'draft') ctx.fail(409, 'document_not_draft', 'Beleg ist kein Entwurf');
			ctx.send(202, { ...layouts.startPreview(), document_id: doc.id });
			return true;
		}
		if (doc && ctx.method === 'GET' && action === 'pdf') {
			can('invoice.document.read');
			if (doc.status !== 'final') ctx.fail(409, 'document_not_final', 'Beleg ist nicht abgeschlossen');
			ctx.sendRaw(200, Buffer.from('%PDF-1.4\n%%EOF\n'), {
				'content-type': 'application/pdf',
				'content-disposition': `${ctx.query.get('disposition') === 'inline' ? 'inline' : 'attachment'}; filename="${doc.number}.pdf"`
			});
			return true;
		}
		const wrong = (field: string, code: string) => {
			ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field, code }] });
			return true;
		};
		if (doc && ctx.method === 'GET' && action === 'e-invoice') {
			can('invoice.document.read');
			if (doc.status !== 'final') ctx.fail(409, 'document_not_final', 'Beleg ist nicht abgeschlossen');
			const missing = doc.missing?.[ctx.query.get('format') === 'xrechnung' ? 'xrechnung' : 'facturx'] ?? ['kind'];
			if (missing.length > 0) ctx.send(409, { code: 'xml_unavailable', title: 'Keine E-Rechnung', status: 409, errors: missing.map((field) => ({ field, code: 'required' })) });
			else ctx.sendRaw(200, Buffer.from('<?xml version="1.0"?><Invoice/>'), { 'content-type': 'application/xml', 'content-disposition': `attachment; filename="${doc.number}-xrechnung.xml"` });
			return true;
		}
		if (doc && ctx.method === 'GET' && action === 'links') {
			can('invoice.document.read');
			const items = s.docs.flatMap((other) => {
				const link = (kind: string, direction: string) => ({ id: randomUUID(), kind, direction, created_at: other.created_at, document: { ...view(s, other, false) } });
				if (other.credit_of === doc.id) return [link('credit_note', 'outgoing')];
				if (doc.credit_of === other.id) return [link('credit_note', 'incoming')];
				if (other.from === doc.id) return [link('conversion', 'outgoing')];
				return doc.from === other.id ? [link('conversion', 'incoming')] : [];
			});
			ctx.send(200, { items });
			return true;
		}
		if (doc && ((ctx.method === 'GET' && action === 'balance') || action === 'payments')) {
			can(ctx.method === 'GET' ? 'invoice.payment.read' : 'invoice.payment.write');
			if (doc.status !== 'final') ctx.fail(409, 'document_not_final', 'Beleg ist nicht abgeschlossen');
			if (doc.kind !== 'invoice' && doc.kind !== 'credit_note') return wrong('id', 'not_an_invoice');
			doc.payments ??= [];
			if (ctx.method === 'POST') {
				const key = typeof ctx.headers['idempotency-key'] === 'string' ? ctx.headers['idempotency-key'] : null;
				if (!key || !doc.payments.some((p) => p.key === key)) {
					const amount = String(ctx.json.amount);
					if (!/^\d{1,12}(\.\d{1,2})?$/.test(amount) || Number(amount) === 0) return wrong('amount', 'invalid');
					const left = cents(balance(s, doc).total_balance);
					if (doc.kind === 'credit_note' ? cents(amount) > -left : cents(amount) > left) return wrong('amount', doc.kind === 'credit_note' ? 'exceeds_refundable' : 'exceeds_open_amount');
					doc.payments.push({ id: randomUUID(), payment_id: randomUUID(), paid_on: String(ctx.json.paid_on), method: String(ctx.json.method ?? 'bank_transfer'), amount: money(cents(amount)), key });
				}
				ctx.send(201, balance(s, doc));
			} else {
				if (ctx.method === 'DELETE') {
					if (!doc.payments.some((p) => p.payment_id === ctx.parts[4])) ctx.fail(404, 'not_found', 'Nicht gefunden');
					doc.payments = doc.payments.filter((p) => p.payment_id !== ctx.parts[4]);
				}
				ctx.send(200, balance(s, doc));
			}
			return true;
		}
		if (doc && ctx.method === 'POST' && action === 'credit-note') {
			can('invoice.document.create');
			const first = once(ctx, doc);
			if (!first) return true;
			ctx = first;
			if (doc.kind !== 'invoice') return wrong('id', 'not_an_invoice');
			if (doc.status !== 'final') ctx.fail(409, 'document_not_final', 'Beleg ist nicht abgeschlossen');
			const type = s.types.find((t) => t.id === ctx.json.document_type_id);
			if (type?.kind !== 'credit_note') return wrong('document_type_id', 'not_a_credit_note_type');
			const issue = today();
			const note: Doc = {
				...doc,
				id: randomUUID(),
				document_type_id: type.id,
				kind: 'credit_note',
				status: 'draft',
				number: null,
				issue_date: issue,
				due_date: issue,
				header_text: null,
				footer_text: null,
				lines: doc.lines.map((l) => ({ ...l, id: randomUUID(), quantity: l.quantity === null ? null : String(-Number(l.quantity)) })),
				created_at: new Date(Date.now() + s.docs.length).toISOString(),
				from: null,
				credit_of: doc.id,
				counter: null,
				series_id: null,
				payments: [],
				missing: undefined
			};
			s.docs.push(note);
			ctx.send(201, view(s, note, true));
			return true;
		}
		if (ctx.method === 'POST' && id && action === 'finalize') {
			can('invoice.document.finalize');
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			if (doc.status !== 'draft') ctx.fail(409, 'document_final_immutable', 'Beleg ist abgeschlossen');
			checkRevision(ctx, doc.rev ?? 1);
			if (!doc.contact_id) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			if (!contactName(ctx.tenantId, doc.contact_id!)) {
				ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field: 'contact_id', code: 'not_found' }] });
				return true;
			}
			if (!sender) {
				ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field: 'settings', code: 'required' }] });
				return true;
			}
			if (doc.kind === 'invoice' && !doc.delivery_date) return wrong('delivery_date', 'required');
			const credited = doc.credit_of ? s.docs.find((d) => d.id === doc.credit_of) : undefined;
			if (credited) {
				const back = -cents(totals(doc).gross_total);
				if (back <= 0) return wrong('lines', 'credit_must_be_negative');
				const before = cents(balance(s, credited).credited);
				if (before + back > cents(totals(credited).gross_total)) return wrong('lines', 'credit_exceeds_invoice');
			}
			// number from the series of the type, counted per period of the document date (like the backend)
			const type = s.types.find((t) => t.id === doc.document_type_id);
			const series = s.series.find((x) => x.id === type?.default_series_id && x.active);
			if (!series) ctx.fail(422, 'validation_failed', 'Keine aktive Nummernserie');
			const facturx = sender?.vat_id ? [] : ['sender.vat_id'];
			if (doc.kind === 'invoice' && facturx.length && (sender?.require_einvoice || ctx.query.get('allow_without_einvoice') === 'false')) {
				ctx.send(409, { code: sender?.require_einvoice ? 'xml_unavailable' : 'finalization_confirmation_required', status: 409,
					errors: facturx.map((field) => ({ field, code: 'required' })) });
				return true;
			}
			const date = new Date(`${doc.issue_date}T00:00:00Z`);
			const key = counterKey(series, date);
			s.counters[key] = (s.counters[key] ?? series.start_number - 1) + 1;
			doc.counter = s.counters[key];
			doc.series_id = series.id;
			doc.number = previewNumber(series.number_format, { counter: doc.counter, date: new Date(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate()) });
			doc.status = 'final';
			if (doc.kind === 'invoice' || doc.kind === 'credit_note') {
				const from = sender as Record<string, unknown>;
				doc.missing = { facturx, xrechnung: [...facturx, ...(doc.buyer_reference ? [] : ['buyer_reference']), ...['phone', 'email', 'iban'].filter((k) => !from[k]).map((k) => `sender.${k}`)] };
			}
			ctx.send(200, view(s, doc, true));
			return true;
		}
		if (ctx.method === 'POST' && id && action === 'convert') {
			can('invoice.document.create');
			if (!doc) ctx.fail(404, 'not_found', 'Nicht gefunden');
			const first = once(ctx, doc);
			if (!first) return true;
			ctx = first;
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
				from: doc.id,
				counter: null,
				series_id: null,
				due_date: type.kind === 'invoice' ? dueOf(doc.issue_date) : null,
				...(type.kind === 'invoice' ? { header_text: company('header_text') ?? doc.header_text, footer_text: company('footer_text') ?? doc.footer_text } : {})
			};
			s.docs.push(copy);
			ctx.send(201, view(s, copy, true));
			return true;
		}
		return false;
	}

	function foreignView(tenantId: string, s: TenantState, f: Foreign, full: boolean) {
		const order = s.docs.find((d) => d.id === f.document_id);
		const active = ACTIVE.includes(f.status);
		const daysLeft = active && f.promised_on ? dayNumber(f.promised_on) - dayNumber(today()) : null;
		const light = !active ? 'none' : !f.promised_on ? 'missing' : daysLeft! < 0 ? 'red' : daysLeft! <= WARN_DAYS ? 'yellow' : 'green';
		const { events, ...rest } = f;
		return {
			...rest,
			document_number: order?.number ?? '',
			supplier_name: contactName(tenantId, f.supplier_id) ?? '',
			days_left: daysLeft,
			due_light: light,
			created_by: MOCK_ACTOR,
			...(full ? { events } : {})
		};
	}

	/** Foreign orders (WP-FA1): same rules as the backend (InvoiceForeignOrders.swift). */
	function handleForeign(ctx: DmsContext, s: TenantState): boolean {
		const can = (permission: string) => {
			if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
		};
		const list = foreign.get(ctx.tenantId) ?? [];
		foreign.set(ctx.tenantId, list);
		const [, , id, action] = ctx.parts;
		const note = typeof ctx.json.note === 'string' && ctx.json.note.trim() ? ctx.json.note.trim() : null;
		const event = (f: Foreign, e: Partial<ForeignEvent> & Pick<ForeignEvent, 'kind'>) =>
			f.events.push({ id: randomUUID(), at: new Date().toISOString(), actor: MOCK_ACTOR, from_status: null, to_status: null, note: null, fields: null, source: 'manual', ...e });
		const date = (value: unknown) => {
			if (value === null) return null;
			if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			return value;
		};
		const cost = (value: unknown) => {
			if (value === null) return null;
			if (typeof value !== 'string' || !/^\d{1,14}(\.\d{1,2})?$/.test(value)) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			return Number(value).toFixed(2);
		};

		if (ctx.method === 'GET' && !id) {
			can('invoice.document.read');
			const q = ctx.query;
			const items = list
				.filter((f) => (!q.get('document_id') || f.document_id === q.get('document_id')) && (!q.get('supplier_id') || f.supplier_id === q.get('supplier_id')))
				.filter((f) => !q.get('status') || f.status === q.get('status'))
				.map((f) => foreignView(ctx.tenantId, s, f, false))
				.filter((v) => q.get('overdue') !== 'true' || v.due_light === 'red')
				.sort((a, b) => (a.promised_on ?? '9999').localeCompare(b.promised_on ?? '9999') || a.created_at.localeCompare(b.created_at));
			ctx.send(200, { items });
			return true;
		}
		if (ctx.method === 'GET' && id === 'summary') {
			can('invoice.document.read');
			const views = list.map((f) => foreignView(ctx.tenantId, s, f, false));
			const by = Object.fromEntries([...FLOW, 'cancelled'].map((k) => [k, list.filter((f) => f.status === k).length]));
			ctx.send(200, {
				open: views.filter((v) => ACTIVE.includes(v.status)).length,
				overdue: views.filter((v) => v.due_light === 'red').length,
				due_soon: views.filter((v) => v.due_light === 'yellow').length,
				warn_days: WARN_DAYS,
				by_status: by
			});
			return true;
		}
		if (ctx.method === 'POST' && !id) {
			can('invoice.document.update');
			const order = s.docs.find((d) => d.id === ctx.json.document_id);
			if (!order) ctx.fail(422, 'validation_failed', 'Auftrag unbekannt');
			if (order.kind !== 'order_confirmation') ctx.fail(422, 'validation_failed', 'Kein Auftrag');
			if (order.status !== 'final') ctx.fail(409, 'order_not_final', 'Auftrag ist noch ein Entwurf');
			const supplier = typeof ctx.json.supplier_id === 'string' ? ctx.json.supplier_id : '';
			if (!contactName(ctx.tenantId, supplier)) ctx.fail(422, 'validation_failed', 'Lieferant unbekannt');
			const what = typeof ctx.json.what === 'string' ? ctx.json.what.trim() : '';
			if (!what || what.length > 1000) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			const now = new Date().toISOString();
			const f: Foreign = {
				id: randomUUID(),
				document_id: order.id,
				supplier_id: supplier,
				what,
				ordered_on: ctx.json.ordered_on === undefined ? null : date(ctx.json.ordered_on),
				promised_on: ctx.json.promised_on === undefined ? null : date(ctx.json.promised_on),
				cost: ctx.json.cost === undefined ? null : cost(ctx.json.cost),
				currency: order.currency,
				status: 'requested',
				rev: 1,
				created_at: now,
				updated_at: now,
				events: []
			};
			event(f, { kind: 'created', to_status: 'requested', note });
			list.push(f);
			ctx.send(201, foreignView(ctx.tenantId, s, f, true));
			return true;
		}
		const f = id ? list.find((x) => x.id === id) : undefined;
		if (ctx.method === 'GET' && id && !action) {
			can('invoice.document.read');
			if (!f) ctx.fail(404, 'not_found', 'Nicht gefunden');
			ctx.send(200, foreignView(ctx.tenantId, s, f, true));
			return true;
		}
		if (ctx.method === 'PATCH' && id && !action) {
			can('invoice.document.update');
			if (!f) ctx.fail(404, 'not_found', 'Nicht gefunden');
			checkRevision(ctx, f.rev);
			const changed: string[] = [];
			for (const key of Object.keys(ctx.json)) {
				if (key === 'note') continue;
				if (key === 'what') f.what = String(ctx.json.what).trim();
				else if (key === 'ordered_on' || key === 'promised_on') f[key] = date(ctx.json[key]);
				else if (key === 'cost') f.cost = cost(ctx.json.cost);
				else if (key === 'supplier_id' && contactName(ctx.tenantId, String(ctx.json.supplier_id))) f.supplier_id = String(ctx.json.supplier_id);
				else ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
				changed.push(key);
			}
			if (changed.length === 0) ctx.fail(422, 'validation_failed', 'Eingabe ungueltig');
			f.rev += 1;
			f.updated_at = new Date().toISOString();
			event(f, { kind: 'updated', fields: changed.sort(), note });
			ctx.send(200, foreignView(ctx.tenantId, s, f, true));
			return true;
		}
		if (ctx.method === 'POST' && id && action === 'move') {
			can('invoice.document.update');
			if (!f) ctx.fail(404, 'not_found', 'Nicht gefunden');
			checkRevision(ctx, f.rev);
			const target = ctx.json.status as ForeignStatus;
			if (![...FLOW, 'cancelled'].includes(target) || target === f.status) ctx.fail(422, 'validation_failed', 'Statuswechsel ungueltig');
			let needsNote = target === 'cancelled' || FLOW.indexOf(target) < FLOW.indexOf(f.status);
			if (f.status === 'cancelled') {
				if (target !== 'requested') ctx.fail(422, 'validation_failed', 'Statuswechsel ungueltig');
				needsNote = true;
			}
			if (needsNote && !note) ctx.fail(422, 'validation_failed', 'Notiz erforderlich');
			event(f, { kind: 'status', from_status: f.status, to_status: target, note });
			f.status = target;
			f.rev += 1;
			f.updated_at = new Date().toISOString();
			ctx.send(200, foreignView(ctx.tenantId, s, f, true));
			return true;
		}
		return false;
	}

	return {
		handle,
		reset: () => {
			articles.clear();
			tenants.clear();
			foreign.clear();
			seedMasters = true;
			sender = defaultSender();
			layouts.reset();
		},
		/** Test helper: one final invoice per entry, due that many days from today (null: no due date). */
		seedOpenItems: (tenantId: string, dueInDays: (number | null)[]) => {
			const s = state(tenantId);
			dueInDays.forEach((days, i) => {
				const stamp = new Date(Date.now() - i * 60_000).toISOString();
				s.docs.push({
					id: randomUUID(),
					document_type_id: s.types.find((t) => t.kind === 'invoice')!.id,
					kind: 'invoice',
					contact_id: null,
					status: 'final',
					number: `RE-${String(i + 1).padStart(4, '0')}`,
					counter: i + 1,
					issue_date: isoDay(-20),
					due_date: days === null ? null : isoDay(days),
					delivery_date: isoDay(-20),
					delivery_period: 'day',
					header_text: null,
					footer_text: null,
					note: null,
					currency: 'EUR',
					lines: [{ id: randomUUID(), position: 1, kind: 'item', item_id: null, description: 'Flyer A5, 500 Stück', unit: null, quantity: '1', second_quantity: null, unit_price: String(100 + i * 25), tax_rate: '19', discount_kind: null, discount_value: null }],
					created_at: stamp,
					from: null
				});
			});
		},
		/** Test helper: these articles and no others. */
		seedItems,
		/** Test helper: the tenant has no sender data stored. */
		noSender: () => {
			sender = null;
		},
		setSender: (values: Record<string, unknown>) => {
			sender = { ...senderView(sender), configured: true, ...values };
		},
		/** Test helper: tenants created from now on start without document types and series (a real fresh tenant). */
		fresh: () => {
			tenants.clear();
			seedMasters = false;
		}
	};
}
