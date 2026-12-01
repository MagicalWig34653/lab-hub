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
		if (normalizeDecimal(line.quantity) === null) problems.push({ line: i, field: 'quantity' });
		if (normalizeDecimal(line.unitPrice) === null) problems.push({ line: i, field: 'unitPrice' });
		const rate = normalizeDecimal(line.taxRate);
		if (rate === null || Number(rate) < 0 || Number(rate) > 100) problems.push({ line: i, field: 'taxRate' });
	});
	return problems;
}

export function toInput(form: DraftForm, documentTypeId: string): InvoiceDocumentInput {
	const lines: InvoiceLineInput[] = form.lines
		.filter((l) => l.description.trim() || l.unitPrice.trim())
		.map((l) => ({
			kind: 'item',
			description: l.description.trim(),
			quantity: normalizeDecimal(l.quantity)!,
			unit_price: normalizeDecimal(l.unitPrice)!,
			tax_rate: normalizeDecimal(l.taxRate)!
		}));
	return {
		document_type_id: documentTypeId,
		contact_id: form.contactId,
		issue_date: form.issueDate,
		delivery_date: form.deliveryDate || null,
		note: form.note.trim() || null,
		lines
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
