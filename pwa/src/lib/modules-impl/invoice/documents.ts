import type { InvoiceDocument, InvoiceDocumentInput, InvoiceDocumentType, InvoiceLineInput } from '#lib/api/client';

/** Document kinds the entry points create (WP-F6a). Credit notes and invoices follow later with WP-F6. */
export type EntryKind = 'quote' | 'order_confirmation';
export type DocumentKind = InvoiceDocument['kind'];

export const ENTRY_KINDS: readonly EntryKind[] = ['quote', 'order_confirmation'];

/** Allowed conversions, identical to the backend (`InvoiceLinks.conversions`); the server decides, this only decides which buttons to show. */
export const CONVERSIONS: Record<string, readonly DocumentKind[]> = {
	quote: ['order_confirmation', 'delivery_note', 'invoice'],
	order_confirmation: ['delivery_note', 'invoice'],
	delivery_note: ['invoice']
};

export const isEntryKind = (value: string | null): value is EntryKind => value === 'quote' || value === 'order_confirmation';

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

export const emptyLine = (): LineDraft => ({ description: '', quantity: '1', unitPrice: '', taxRate: '19' });

export type DraftProblem = 'contact' | 'issueDate' | 'noLines' | { line: number; field: 'description' | 'quantity' | 'unitPrice' | 'taxRate' };

/** Client-side checks before the request; the server validates again and stays the single source of truth for amounts. */
export function draftProblems(form: DraftForm): DraftProblem[] {
	const problems: DraftProblem[] = [];
	if (!form.contactId) problems.push('contact');
	if (!/^\d{4}-\d{2}-\d{2}$/.test(form.issueDate)) problems.push('issueDate');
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

export function toInput(form: DraftForm, documentTypeId: string): InvoiceDocumentInput {
	const lines = lineInputs(form.lines);
	return {
		document_type_id: documentTypeId,
		contact_id: form.contactId,
		issue_date: form.issueDate,
		delivery_date: form.deliveryDate || null,
		note: form.note.trim() || null,
		lines
	};
}

const filled = (lines: readonly LineDraft[]) => lines.filter((l) => l.description.trim() || l.unitPrice.trim());

/** The lines as the API takes them; still empty rows are left out. Call only after the line checks passed. */
export function lineInputs(lines: readonly LineDraft[]): InvoiceLineInput[] {
	return filled(lines).map((l) =>
		l.kind === 'text'
			? { ...l.rest, kind: 'text', description: l.description.trim() }
			: {
					...l.rest,
					kind: 'item',
					description: l.description.trim(),
					quantity: normalizeDecimal(l.quantity)!,
					unit_price: normalizeDecimal(l.unitPrice)!,
					tax_rate: normalizeDecimal(l.taxRate)!
				}
	);
}

/** Lines for the totals preview, or null while a line is unfinished (the server would reject it). */
export function previewLines(lines: readonly LineDraft[]): InvoiceLineInput[] | null {
	const form: DraftForm = { contactId: 'x', issueDate: '2000-01-01', deliveryDate: '', note: '', lines: [...lines] };
	return draftProblems(form).some((p) => p !== 'noLines') ? null : lineInputs(lines);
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
		note: doc.note ?? '',
		lines: (doc.lines ?? []).map((l) => {
			const row = l as unknown as Record<string, string | null>;
			return {
				kind: row.kind === 'text' ? 'text' : 'item',
				rest: Object.fromEntries(KEPT.filter((k) => row[k] != null).map((k) => [k, row[k]])),
				description: row.description ?? '',
				quantity: plainDecimal(row.quantity),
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
