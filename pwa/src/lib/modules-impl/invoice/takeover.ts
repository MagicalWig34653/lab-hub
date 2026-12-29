import type { InvoiceTakeover, InvoiceTakeoverReport } from '#lib/api/client';

/** Taking over customers and articles writes both; the server asks for the same rights. */
export const canTakeOver = (can: (permission: string) => boolean) => ['contact.contact.create', 'contact.contact.update', 'invoice.master.manage'].every(can);

/** Largest file the server takes. */
export const MAX_BYTES = 8 * 1024 * 1024;

export type TakeoverFile = Pick<InvoiceTakeover, 'format' | 'version' | 'customers' | 'items'>;

/** The content of the chosen file, or why it cannot be used. */
export function readTakeoverFile(text: string): TakeoverFile | 'foreign' | 'empty' {
	let data: unknown;
	try {
		data = JSON.parse(text);
	} catch {
		return 'foreign';
	}
	const file = data as Partial<TakeoverFile> | null;
	if (typeof file !== 'object' || file?.format !== 'lab-hub-master-data' || file.version !== 1) return 'foreign';
	const { format, version, customers = [], items = [] } = file;
	if (!Array.isArray(customers) || !Array.isArray(items)) return 'foreign';
	return customers.length + items.length === 0 ? 'empty' : { format, version, customers, items };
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
