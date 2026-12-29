import { mockContact, type MockContact } from './contacts.ts';
import type { DmsContext } from './dms.ts';

/** Mock of `POST /tenants/{tenant}/invoice/takeover`. What was taken over is remembered per contact list, so a reset forgets it. */
const taken = new WeakMap<MockContact[], Set<string>>();

export function handleTakeover(ctx: DmsContext, contacts: MockContact[]) {
	for (const p of ['invoice.master.manage', 'contact.contact.create', 'contact.contact.update']) if (!ctx.permissions.includes(p)) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
	const body = ctx.json as {
		dry_run?: boolean;
		default_tax_rate?: string;
		customers?: { origin_ref: string; name: string; addresses?: { postal_code?: string }[] }[];
		items?: { origin_ref: string; name: string; tax_rate?: string }[];
	};
	const refs = taken.get(contacts) ?? new Set<string>();
	taken.set(contacts, refs);
	const counts = () => ({ created: 0, linked: 0, present: 0, rejected: 0 });
	const report = { dry_run: body.dry_run ?? true, customers: counts(), items: counts(), notes: [] as { kind: string; name: string; code: string; field: string | null }[] };
	const write = !report.dry_run;
	for (const c of body.customers ?? []) {
		const { origin_ref, name, ...rest } = c;
		const same = contacts.find((x) => x.name.toLowerCase() === name.toLowerCase());
		if (refs.has(origin_ref)) report.customers.present++;
		else if (!name || rest.addresses?.some((a) => (a.postal_code ?? '').length > 20)) {
			report.customers.rejected++;
			report.notes.push({ kind: 'customer', name, code: 'rejected', field: name ? 'addresses.postal_code' : 'display_name' });
		} else {
			if (same) report.notes.push({ kind: 'customer', name, code: 'linked', field: null });
			report.customers[same ? 'linked' : 'created']++;
			if (!write) continue;
			refs.add(origin_ref);
			if (same) same.is_customer = true;
			else contacts.push(mockContact(name, rest));
		}
	}
	for (const i of body.items ?? []) {
		if (refs.has(i.origin_ref)) report.items.present++;
		else if (!i.tax_rate && !body.default_tax_rate) {
			report.items.rejected++;
			report.notes.push({ kind: 'item', name: i.name, code: 'tax_rate_missing', field: null });
		} else {
			report.items.created++;
			if (write) refs.add(i.origin_ref);
		}
	}
	return ctx.send(200, report);
}
