import type { InvoiceBalance, InvoiceDocument, InvoiceDocumentInput, InvoiceDocumentType, InvoiceLineInput } from '#lib/api/client';

/** Document kinds the entry points create (WP-F6a, invoice: card 87A186A3). A credit note starts at its invoice. */
export type EntryKind = 'quote' | 'order_confirmation' | 'invoice';
export type DocumentKind = InvoiceDocument['kind'];

export const ENTRY_KINDS: readonly EntryKind[] = ['quote', 'order_confirmation', 'invoice'];

/** Allowed conversions, identical to the backend (`InvoiceLinks.conversions`); the server decides, this only decides which buttons to show. */
export const CONVERSIONS: Record<string, readonly DocumentKind[]> = {
	quote: ['order_confirmation', 'delivery_note', 'invoice'],
	order_confirmation: ['delivery_note', 'invoice'],
	delivery_note: ['invoice']
};

export const isEntryKind = (value: string | null): value is EntryKind => ENTRY_KINDS.includes(value as EntryKind);

/** First active type of a kind (the tenant may name several; the standard series hangs on the type). */
export const typeForKind = (types: readonly InvoiceDocumentType[], kind: DocumentKind): InvoiceDocumentType | undefined =>
	types.find((t) => t.kind === kind && t.active);

const DECIMAL = /^-?\d{1,14}(\.\d{1,4})?$/;

/** Accepts "12", "12.5" and the German "12,5"; returns the decimal string for the API or null. */
export function normalizeDecimal(text: string): string | null {
	const value = text.trim().replace(',', '.');
	return DECIMAL.test(value) ? value : null;
}

export interface LineDraft {
	/** Text lines carry a description only. */
	kind?: 'item' | 'text';
	/** Stored fields the editor does not show (unit, item, discount): sent back unchanged, a PATCH replaces the lines. */
	rest?: Partial<InvoiceLineInput>;
	description: string;
	quantity: string;
	unitPrice: string;
	taxRate: string;
}

export interface DraftForm {
	contactId: string;
	issueDate: string;
	deliveryDate: string;
	/** Invoice: due on. */
	dueDate: string;
	/** Invoice: what an XRechnung names as the reference of the customer. */
	buyerReference: string;
	note: string;
	lines: LineDraft[];
}

/** Input carried over a save conflict: `base` is what the editor opened, `mine` what the person had typed. */
export interface Carry {
	base: DraftForm;
	mine: DraftForm;
}

/** Puts the fields the person changed onto the newly stored version; `both` lists those the stored version changed differently. */
export function mergeForm(carry: Carry, stored: DraftForm): { form: DraftForm; mine: (keyof DraftForm)[]; both: (keyof DraftForm)[] } {
	const same = (a: DraftForm, b: DraftForm, k: keyof DraftForm) => JSON.stringify(a[k]) === JSON.stringify(b[k]);
	const mine = (Object.keys(stored) as (keyof DraftForm)[]).filter((k) => !same(carry.mine, carry.base, k) && !same(carry.mine, stored, k));
	return {
		form: { ...stored, ...Object.fromEntries(mine.map((k) => [k, carry.mine[k]])) },
		mine,
		both: mine.filter((k) => !same(stored, carry.base, k))
	};
}

export const emptyForm = (issueDate: string): DraftForm => ({ contactId: '', issueDate, deliveryDate: '', dueDate: '', buyerReference: '', note: '', lines: [emptyLine()] });

export const emptyLine = (): LineDraft => ({ description: '', quantity: '1', unitPrice: '', taxRate: '19' });

export type DraftProblem = 'contact' | 'issueDate' | 'dueDate' | 'noLines' | { line: number; field: 'description' | 'quantity' | 'unitPrice' | 'taxRate' };

/** Client-side checks before the request; the server validates again and stays the single source of truth for amounts. */
export function draftProblems(form: DraftForm): DraftProblem[] {
	const problems: DraftProblem[] = [];
	if (!form.contactId) problems.push('contact');
	if (!/^\d{4}-\d{2}-\d{2}$/.test(form.issueDate)) problems.push('issueDate');
	else if (form.dueDate && form.dueDate < form.issueDate) problems.push('dueDate');
	const lines = form.lines.filter((l) => l.description.trim() || l.unitPrice.trim());
	if (lines.length === 0) problems.push('noLines');
	lines.forEach((line, i) => {
		if (!line.description.trim()) problems.push({ line: i, field: 'description' });
		if (line.kind === 'text') return;
		if (normalizeDecimal(line.quantity) === null) problems.push({ line: i, field: 'quantity' });
		if (normalizeDecimal(line.unitPrice) === null) problems.push({ line: i, field: 'unitPrice' });
		const rate = normalizeDecimal(line.taxRate);
		if (rate === null || Number(rate) < 0 || Number(rate) > 100) problems.push({ line: i, field: 'taxRate' });
	});
	return problems;
}

export const toInput = (form: DraftForm, documentTypeId: string, kind: DocumentKind = 'quote'): InvoiceDocumentInput => ({ document_type_id: documentTypeId, ...toPatch(form, kind) });

/** The fields the editor shows, for creating and for saving a draft. Only an invoice carries a due date and a reference of the customer. */
export function toPatch(form: DraftForm, kind: DocumentKind) {
	return {
		contact_id: form.contactId,
		issue_date: form.issueDate,
		delivery_date: form.deliveryDate || null,
		note: form.note.trim() || null,
		...(kind === 'invoice' ? { due_date: form.dueDate || null, buyer_reference: form.buyerReference.trim() || null } : {}),
		// money that goes back is due at once
		...(kind === 'credit_note' ? { due_date: form.issueDate } : {}),
		lines: lineInputs(form.lines, kind === 'credit_note')
	};
}

const negate = (value: string) => (/^-?[0.,]*$/.test(value) ? value : value.startsWith('-') ? value.slice(1) : `-${value}`);

const filled = (lines: readonly LineDraft[]) => lines.filter((l) => l.description.trim() || l.unitPrice.trim());

/** The lines as the API takes them; still empty rows are left out. A credit note is typed with positive quantities and stored
 * with negative ones (`credit`). Call only after the line checks passed. */
export function lineInputs(lines: readonly LineDraft[], credit = false): InvoiceLineInput[] {
	return filled(lines).map((l) =>
		l.kind === 'text'
			? { ...l.rest, kind: 'text', description: l.description.trim() }
			: {
					...l.rest,
					kind: 'item',
					description: l.description.trim(),
					quantity: credit ? negate(normalizeDecimal(l.quantity)!) : normalizeDecimal(l.quantity)!,
					unit_price: normalizeDecimal(l.unitPrice)!,
					tax_rate: normalizeDecimal(l.taxRate)!
				}
	);
}

/** Lines for the totals preview, or null while a line is unfinished (the server would reject it). */
export function previewLines(lines: readonly LineDraft[], credit = false): InvoiceLineInput[] | null {
	const form: DraftForm = { ...emptyForm('2000-01-01'), contactId: 'x', lines: [...lines] };
	return draftProblems(form).some((p) => p !== 'noLines') ? null : lineInputs(lines, credit);
}

/** "12.5000" -> "12,5" for the input fields (German notation; both are accepted). */
export const plainDecimal = (value: string | null | undefined): string =>
	value ? value.replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '').replace('.', ',') : '';

const KEPT = ['item_id', 'unit', 'second_quantity', 'discount_kind', 'discount_value'] as const;

/** The editor form of a stored draft. */
export function formFromDocument(doc: InvoiceDocument): DraftForm {
	return {
		contactId: doc.contact_id ?? '',
		issueDate: doc.issue_date,
		deliveryDate: doc.delivery_date ?? '',
		dueDate: doc.kind === 'invoice' ? (doc.due_date ?? '') : '',
		buyerReference: doc.kind === 'invoice' ? (doc.buyer_reference ?? '') : '',
		note: doc.note ?? '',
		lines: (doc.lines ?? []).map((l) => {
			const row = l as unknown as Record<string, string | null>;
			return {
				kind: row.kind === 'text' ? 'text' : 'item',
				rest: Object.fromEntries(KEPT.filter((k) => row[k] != null).map((k) => [k, row[k]])),
				description: row.description ?? '',
				quantity: doc.kind === 'credit_note' && row.quantity ? negate(plainDecimal(row.quantity)) : plainDecimal(row.quantity),
				unitPrice: plainDecimal(row.unit_price),
				taxRate: plainDecimal(row.tax_rate)
			};
		})
	};
}

/** Message key of the order flow (`order_state`); drafts and other kinds have none. */
export function orderStateKey(doc: Pick<InvoiceDocument, 'kind' | 'status' | 'order_state'>): string | null {
	if (doc.kind !== 'order_confirmation') return null;
	if (doc.status === 'draft') return 'invoice.order.state.draft';
	return doc.order_state ? `invoice.order.state.${doc.order_state}` : null;
}

export const todayIso = (now: Date = new Date()): string =>
	`${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;

// ---- payment term and payments (card 87A186A3) ----

/** `date` plus some days, both `yyyy-MM-dd`; an unfinished date stays empty. */
export function addDays(date: string, days: number): string {
	const start = Date.parse(`${date}T00:00:00Z`);
	return Number.isNaN(start) ? '' : new Date(start + days * 86_400_000).toISOString().slice(0, 10);
}

/** The terms on offer: the usual ones and the one of the company. */
export const termOptions = (company: number): number[] => [...new Set([0, 7, 14, 30, company])].sort((a, b) => a - b);

/** The offered term that fits the two dates, else `date` (a date of its own). */
export function termOf(issueDate: string, dueDate: string, options: readonly number[]): number | 'date' {
	return options.find((days) => addDays(issueDate, days) === dueDate) ?? 'date';
}

export type PaymentState = 'open' | 'partial' | 'settled' | 'credited' | 'overpaid';

/** What the invoice says about its payments; one that only credit notes settled was credited, not paid. */
export function paymentState(b: Pick<InvoiceBalance, 'payment_status' | 'paid' | 'skonto'>): PaymentState {
	return b.payment_status === 'settled' && Number(b.paid) + Number(b.skonto) === 0 ? 'credited' : b.payment_status;
}

export const toCents = (amount: string): number => Math.round(Number(amount) * 100);
export const fromCents = (cents: number): string => (cents / 100).toFixed(2);

/** What the amount in the payment form means for the invoice, in cents; null while it is no amount. */
export function paymentEffect(text: string, open: string): { amount: string; rest: number } | null {
	const value = text.trim().replace(/\s/g, '');
	// "1.190,00" as printed on the statement, "1190,5" and "1190.50" as typed
	const plain = /^\d{1,3}(\.\d{3})+(,\d{1,2})?$/.test(value) ? value.replaceAll('.', '') : value;
	const amount = plain.replace(',', '.');
	if (!/^\d{1,12}(\.\d{1,2})?$/.test(amount) || toCents(amount) === 0) return null;
	return { amount: fromCents(toCents(amount)), rest: toCents(open) - toCents(amount) };
}

/** Message keys of what an e-invoice lacked, each once; the server names single fields, people think in addresses. */
export function gapKeys(fields: readonly string[]): string[] {
	const known = ['buyer_reference', 'sender.vat_id', 'sender.phone', 'sender.email', 'sender.iban', 'recipient.email', 'recipient.vat_id', 'due_date'];
	const name = (field: string) =>
		known.includes(field)
			? field
			: ['sender.street', 'sender.postal_code', 'sender.city', 'sender.country'].includes(field)
				? 'sender.address'
				: field.startsWith('recipient.address.')
					? 'recipient.address'
					: 'other';
	return [...new Set(fields.map((f) => `invoice.files.field.${name(f)}`))];
}

/** What an XRechnung still needs from the sender data; asked for only when the invoice carries a reference of the customer. */
export const xrechnungSenderGaps = (s: Partial<Record<'vat_id' | 'phone' | 'email' | 'iban', string | null>>) => (['vat_id', 'phone', 'email', 'iban'] as const).filter((k) => !s[k]?.trim());
