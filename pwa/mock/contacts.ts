import { randomUUID } from 'node:crypto';
import { validIban } from '../src/lib/modules-impl/invoice/customers.ts';
import type { DmsContext } from './dms.ts';

/** Mock of the contacts of the core (contracts/openapi.yaml: contacts) as far as the PWA uses them. Synthetic data only. */
export interface MockContact {
	id: string;
	/** Display name (`display_name` on the wire). */
	name: string;
	kind: 'organization' | 'person';
	first_name: string | null;
	last_name: string | null;
	company_name: string | null;
	vat_id: string | null;
	note: string | null;
	is_customer: boolean;
	is_supplier: boolean;
	is_correspondent: boolean;
	addresses: Record<string, string | null>[];
	emails: { email: string; label?: string | null }[];
	merged_into: string | null;
	created_at: string;
}

export function mockContact(name: string, extra: Partial<MockContact> = {}): MockContact {
	return {
		id: randomUUID(), name, kind: 'organization', first_name: null, last_name: null, company_name: null, vat_id: null, note: null,
		is_customer: true, is_supplier: false, is_correspondent: false, addresses: [], emails: [], merged_into: null, created_at: new Date().toISOString(), ...extra
	};
}

/** Answers stored per `Idempotency-Key`, by the list they belong to (as the backend: the same request once, another one under the same key 422). */
const answers = new WeakMap<object, Map<string, { body: string; status: number; answer: unknown }>>();
/** `null`: this key was answered before, the stored answer went out. Otherwise the context to go on with; it remembers a success. */
export function once(ctx: DmsContext, owner: object): DmsContext | null {
	const key = ctx.headers['idempotency-key'];
	if (typeof key !== 'string') return ctx;
	const stored = answers.get(owner) ?? new Map();
	answers.set(owner, stored);
	const body = JSON.stringify(ctx.json);
	const before = stored.get(key);
	if (before && before.body !== body) ctx.fail(422, 'idempotency_key_reused', 'Schluessel wiederverwendet');
	if (before) return (ctx.send(before.status, before.answer), null);
	return {
		...ctx,
		send: (status, answer, headers) => {
			if (status < 400) stored.set(key, { body, status, answer: structuredClone(answer) });
			ctx.send(status, answer, headers);
		}
	};
}

const text = (v: unknown): string | null => (typeof v === 'string' && v.trim() ? v.trim() : null);
const wire = ({ name, ...c }: MockContact) => ({ ...c, display_name: name, updated_at: c.created_at });

export function handleContacts(ctx: DmsContext, contacts: MockContact[]) {
	const need = (permission: string) => {
		if (!ctx.permissions.includes(permission)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
	};
	const invalid = (field: string, code = 'invalid') => ctx.send(422, { code: 'validation_failed', title: 'Eingabe ungueltig', status: 422, errors: [{ field, code }] });
	const [, id] = ctx.parts;
	const found = () => {
		const c = contacts.find((x) => x.id === id);
		if (!c) ctx.fail(404, 'not_found', 'Nicht gefunden');
		return c!;
	};

	if (ctx.method === 'GET' && !id) {
		need('contact.contact.read');
		const q = (ctx.query.get('q') ?? '').toLowerCase();
		const role = ctx.query.get('role');
		const matches = contacts
			.filter((c) => !c.merged_into)
			.filter((c) => !q || [c.name, c.vat_id, ...c.emails.map((e) => e.email)].some((v) => v?.toLowerCase().includes(q)))
			.filter((c) => !role || (role === 'customer' ? c.is_customer : role === 'non_customer' ? !c.is_customer : role === 'supplier' ? c.is_supplier : c.is_correspondent));
		if (ctx.query.get('sort') === 'name') matches.sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()) || a.id.localeCompare(b.id));
		const limit = Number(ctx.query.get('limit') ?? 50);
		if (limit < 1 || limit > 200) ctx.fail(400, 'invalid_limit', 'Ungueltig');
		const start = Number(ctx.query.get('cursor') ?? 0);
		const items = matches.slice(start, start + limit).map((c) => {
			const { addresses, emails, ...rest } = wire(c);
			return { ...rest, city: addresses[0]?.city ?? undefined, email: emails[0]?.email };
		});
		return ctx.send(200, { items, next_cursor: start + limit < matches.length ? String(start + limit) : null });
	}
	if (ctx.method === 'GET') {
		need('contact.contact.read');
		return ctx.send(200, wire(found()));
	}
	if (ctx.method === 'DELETE') {
		need('contact.contact.delete');
		contacts.splice(contacts.indexOf(found()), 1);
		return ctx.send(204);
	}
	need(ctx.method === 'POST' ? 'contact.contact.create' : 'contact.contact.update');
	if (ctx.method === 'POST') {
		const first = once(ctx, contacts);
		if (!first) return;
		ctx = first;
	}
	const target = ctx.method === 'POST' ? mockContact('', { is_customer: false }) : found();
	if (target.merged_into) ctx.fail(409, 'contact_merged', 'Zusammengefuehrt');
	const b = ctx.json;
	if (b.display_name !== undefined || ctx.method === 'POST') {
		if (!text(b.display_name)) return invalid('display_name', 'required');
		if (String(b.display_name).length > 200) return invalid('display_name', 'too_long');
	}
	if (text(b.note) && String(b.note).length > 4000) return invalid('note', 'too_long');
	if (b.display_name !== undefined) target.name = text(b.display_name)!;
	for (const key of ['first_name', 'last_name', 'company_name', 'note'] as const) if (b[key] !== undefined) target[key] = text(b[key]);
	if (b.vat_id !== undefined) target.vat_id = text(b.vat_id)?.toUpperCase().replace(/[\s.-]/g, '') ?? null;
	for (const key of ['is_customer', 'is_supplier', 'is_correspondent'] as const) if (typeof b[key] === 'boolean') target[key] = b[key];
	if (b.kind !== undefined) target.kind = b.kind === 'person' ? 'person' : 'organization';
	if (Array.isArray(b.addresses)) target.addresses = b.addresses.map((a: Record<string, unknown>) => Object.fromEntries(Object.entries(a).map(([k, v]) => [k, text(v)])));
	if (Array.isArray(b.emails)) target.emails = b.emails;
	if (ctx.method === 'POST') contacts.push(target);
	const duplicates = contacts.filter((c) => c !== target && c.vat_id && c.vat_id === target.vat_id).map((c) => ({ id: c.id, display_name: c.name, reasons: ['vat_id'] }));
	return ctx.send(ctx.method === 'POST' ? 201 : 200, { ...wire(target), duplicates });
}

/** Sender data (`invoice/settings`) with the rules of the backend that the page depends on. */
export type MockSender = Record<string, unknown> | null;
export const defaultSender = (): MockSender => ({
	configured: true, rev: 1, sender_name: 'Beispiel Druck GmbH', sender_addition: null, street: 'Musterweg 1', postal_code: '12345', city: 'Musterstadt', country: 'DE', tax_number: '12/345/67890', vat_id: 'DE123456789',
	email: null, phone: null, mobile: null, fax: null, website: null, bank_name: null, iban: null, bic: null, currency: 'EUR', payment_term_days: 14, abbreviation: null, header_text: null, footer_text: null, require_einvoice: false, foreign_order_warn_days: 3
});
const EMPTY_SENDER = { ...defaultSender(), configured: false, rev: 0, sender_name: null, street: null, postal_code: null, city: null, country: null, tax_number: null, vat_id: null };
export const senderView = (s: MockSender): Record<string, unknown> => s ?? EMPTY_SENDER;

/** The changed sender data, or the field that is wrong. */
export function patchSender(stored: MockSender, body: Record<string, unknown>): { sender: MockSender } | { field: string; code: string } {
	const next: Record<string, unknown> = { ...senderView(stored) };
	for (const [key, value] of Object.entries(body)) {
		if (!(key in next)) return { field: key, code: 'unknown_field' };
		next[key] = typeof value === 'string' ? text(value) : value;
	}
	if (!next.sender_name) return { field: 'sender_name', code: 'required' };
	if (typeof next.iban === 'string') {
		if (!validIban(next.iban)) return { field: 'iban', code: 'invalid' };
		next.iban = next.iban.replace(/\s/g, '').toUpperCase();
	}
	return { sender: { ...next, configured: true, rev: Number(next.rev) + 1 } };
}
