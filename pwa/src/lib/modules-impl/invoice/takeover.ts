import type { InvoiceTakeoverReport } from '#lib/api/client';
import { readTotalsZip, type MasterData } from './totals';

/** Taking over customers and articles writes both; the server asks for the same rights. */
export const canTakeOver = (can: (permission: string) => boolean) => ['contact.contact.create', 'contact.contact.update', 'invoice.master.manage'].every(can);

/** The server takes this much at once, in bytes and entries. */
const MAX_BYTES = 8 * 1024 * 1024;
const MAX_ENTRIES = 10_000;

export type TakeoverFile = MasterData;

/** Customers and articles in the chosen file, or why it cannot be used. */
export async function readTakeoverFile(file: Blob): Promise<TakeoverFile | 'foreign' | 'empty' | 'tooLarge'> {
	const data = await readTotalsZip(file).catch(() => null);
	if (!data) return 'foreign';
	const entries = data.customers.length + data.items.length;
	if (entries === 0) return 'empty';
	return entries > MAX_ENTRIES || new Blob([JSON.stringify(data)]).size > MAX_BYTES - 1024 ? 'tooLarge' : data;
}

export type NoteCode = InvoiceTakeoverReport['notes'][number]['code'];
/** What needs attention comes first. */
const ORDER: NoteCode[] = ['rejected', 'tax_rate_missing', 'number_taken', 'linked'];
export function noteGroups(notes: InvoiceTakeoverReport['notes']) {
	return ORDER.map((code) => ({ code, notes: notes.filter((n) => n.code === code) })).filter((g) => g.notes.length > 0);
}

/** Server field (`addresses[0].country`) → text of the field in the forms. */
const FIELDS: Record<string, string> = {
	display_name: 'invoice.takeover.field.name', name: 'invoice.takeover.field.name', first_name: 'invoice.takeover.field.name', last_name: 'invoice.takeover.field.name',
	vat_id: 'invoice.field.vatId', emails: 'invoice.field.email', addresses: 'invoice.takeover.field.address', bank_accounts: 'invoice.takeover.field.bank', note: 'invoice.takeover.field.note',
	sku: 'invoice.takeover.field.sku', unit: 'invoice.takeover.field.unit', unit_price: 'invoice.takeover.field.price', tax_rate: 'invoice.takeover.field.tax', description: 'invoice.takeover.field.description'
};
export const fieldLabel = (field: string | null | undefined): string | undefined => FIELDS[(field ?? '').split(/[.[]/)[0]];
