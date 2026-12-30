import { formatDate } from '#lib/format';
import type { Locale } from '#lib/i18n/index.svelte';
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

/** Units on offer; each has its code in the e-invoice (`InvoiceEInvoiceTests` checks the same list). */
export const UNITS = ['Stk.', 'Std.', 'Min.', 'Tag', 'Tage', 'Woche', 'Wochen', 'Monat', 'Monate', 'pauschal', 'Set', 'Paar', 'm', 'm²', 'm³', 'km', 'g', 'kg', 'l'] as const;

export interface LineDraft {
	/** Text lines and headings carry a description only; a heading groups the lines below it. */
	kind?: 'item' | 'text' | 'heading';
	/** Stored fields the editor does not show (item, discount): sent back unchanged, a PATCH replaces the lines. */
	rest?: Partial<InvoiceLineInput>;
	/** The first line is printed bold when more follow. */
	description: string;
	unit: string;
	quantity: string;
	unitPrice: string;
	taxRate: string;
}

export interface DraftForm {
	contactId: string;
	issueDate: string;
	/** Date of supply: a day (`yyyy-MM-dd`) or a whole month (`yyyy-MM`). */
	deliveryDate: string;
	/** Invoice: due on. */
	dueDate: string;
	/** Invoice: what an XRechnung names as the reference of the customer. */
	buyerReference: string;
	/** Printed above the lines and below the totals. */
	headerText: string;
	footerText: string;
	/** Never printed. */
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

export const emptyForm = (issueDate: string): DraftForm => ({ contactId: '', issueDate, deliveryDate: '', dueDate: '', buyerReference: '', headerText: '', footerText: '', note: '', lines: [emptyLine()] });

export const emptyLine = (): LineDraft => ({ description: '', unit: '', quantity: '1', unitPrice: '', taxRate: '19' });

export const emptyHeading = (): LineDraft => ({ kind: 'heading', description: '', unit: '', quantity: '', unitPrice: '', taxRate: '' });

/** Number of the item at `index` as the PDF counts it: headings and text lines have none. */
export const itemNumber = (lines: readonly LineDraft[], index: number): number => lines.slice(0, index + 1).filter(isItem).length;
export const isItem = (line: LineDraft) => line.kind === undefined || line.kind === 'item';

export type DraftProblem = 'contact' | 'issueDate' | 'dueDate' | 'serviceDate' | 'noLines' | { line: number; field: 'description' | 'quantity' | 'unitPrice' | 'taxRate' };

/** Client-side checks before the request; the server validates again and stays the single source of truth for amounts.
 * `finalize`: an invoice that is finalized right away needs its date of supply, a draft may wait for it. */
export function draftProblems(form: DraftForm, finalize = false): DraftProblem[] {
	const problems: DraftProblem[] = [];
	if (!form.contactId) problems.push('contact');
	if (!/^\d{4}-\d{2}-\d{2}$/.test(form.issueDate)) problems.push('issueDate');
	else if (form.dueDate && form.dueDate < form.issueDate) problems.push('dueDate');
	if (finalize && !form.deliveryDate) problems.push('serviceDate');
	if (!filled(form.lines).some((l) => l.kind !== 'heading')) problems.push('noLines');
	form.lines.forEach((line, i) => {
		if (!isFilled(line) || !isItem(line)) return;
		if (!line.description.trim()) problems.push({ line: i, field: 'description' });
		if (normalizeDecimal(line.quantity) === null) problems.push({ line: i, field: 'quantity' });
		if (normalizeDecimal(line.unitPrice) === null) problems.push({ line: i, field: 'unitPrice' });
		const rate = normalizeDecimal(line.taxRate);
		if (rate === null || Number(rate) < 0 || Number(rate) > 100) problems.push({ line: i, field: 'taxRate' });
	});
	return problems;
}

/** `suggests`: the texts of the company could not be shown, so an empty text is left to the server, which puts them in. */
export function toInput(form: DraftForm, documentTypeId: string, kind: DocumentKind = 'quote', suggests = false): InvoiceDocumentInput {
	const { header_text, footer_text, ...rest } = toPatch(form, kind);
	return {
		document_type_id: documentTypeId,
		...rest,
		...(suggests && !header_text ? {} : { header_text }),
		...(suggests && !footer_text ? {} : { footer_text })
	};
}

/** The fields the editor shows, for creating and for saving a draft. Only an invoice carries a due date and a reference of the customer. */
export function toPatch(form: DraftForm, kind: DocumentKind) {
	return {
		contact_id: form.contactId,
		issue_date: form.issueDate,
		...service(form.deliveryDate),
		header_text: form.headerText.trim() || null,
		footer_text: form.footerText.trim() || null,
		note: form.note.trim() || null,
		...(kind === 'invoice' ? { due_date: form.dueDate || null, buyer_reference: form.buyerReference.trim() || null } : {}),
		// money that goes back is due at once
		...(kind === 'credit_note' ? { due_date: form.issueDate } : {}),
		lines: lineInputs(form.lines, kind === 'credit_note')
	};
}

const negate = (value: string) => (/^-?[0.,]*$/.test(value) ? value : value.startsWith('-') ? value.slice(1) : `-${value}`);

/** Something was typed into this line. */
export const isFilled = (l: LineDraft) => !!(l.description.trim() || l.unitPrice.trim());
const filled = (lines: readonly LineDraft[]) => lines.filter(isFilled);

/** The lines as the API takes them; still empty rows are left out. A credit note is typed with positive quantities and stored
 * with negative ones (`credit`). Call only after the line checks passed. */
export function lineInputs(lines: readonly LineDraft[], credit = false): InvoiceLineInput[] {
	return filled(lines).map((l) =>
		l.kind === 'text' || l.kind === 'heading'
			? { ...l.rest, kind: l.kind, description: l.description.trim() }
			: {
					...l.rest,
					kind: 'item',
					description: l.description.trim(),
					...(l.unit ? { unit: l.unit } : {}),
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

const KEPT = ['item_id', 'second_quantity', 'discount_kind', 'discount_value'] as const;

/** The editor form of a stored draft. */
export function formFromDocument(doc: InvoiceDocument): DraftForm {
	return {
		contactId: doc.contact_id ?? '',
		issueDate: doc.issue_date,
		deliveryDate: (doc.delivery_period === 'month' ? doc.delivery_date?.slice(0, 7) : doc.delivery_date) ?? '',
		dueDate: doc.kind === 'invoice' ? (doc.due_date ?? '') : '',
		buyerReference: doc.kind === 'invoice' ? (doc.buyer_reference ?? '') : '',
		headerText: doc.header_text ?? '',
		footerText: doc.footer_text ?? '',
		note: doc.note ?? '',
		lines: (doc.lines ?? []).map((l) => {
			const row = l as unknown as Record<string, string | null>;
			return {
				kind: row.kind === 'text' || row.kind === 'heading' ? row.kind : 'item',
				rest: Object.fromEntries(KEPT.filter((k) => row[k] != null).map((k) => [k, row[k]])),
				description: row.description ?? '',
				unit: row.unit ?? '',
				quantity: doc.kind === 'credit_note' && row.quantity ? negate(plainDecimal(row.quantity)) : plainDecimal(row.quantity),
				unitPrice: plainDecimal(row.unit_price),
				taxRate: plainDecimal(row.tax_rate)
			};
		})
	};
}

// ---- date of supply: a day or a whole month (card 694E14F5) ----

/** What the API takes: of a month its last day and the hint that only the month counts. */
function service(date: string): { delivery_date: string | null; delivery_period: 'day' | 'month' } {
	const month = /^(\d{4})-(\d{2})$/.exec(date);
	return month ? { delivery_date: monthEnd(Number(month[1]), Number(month[2])), delivery_period: 'month' } : { delivery_date: date || null, delivery_period: 'day' };
}

export const monthEnd = (year: number, month: number): string => new Date(Date.UTC(year, month, 0)).toISOString().slice(0, 10);

/** "15.12.2026" or "Dezember 2026". */
export function serviceText(date: string | null | undefined, period: 'day' | 'month' | undefined, locale: Locale): string {
	if (!date || period !== 'month') return formatDate(date, locale);
	return new Intl.DateTimeFormat(locale, { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(`${date.slice(0, 7)}-01T00:00:00Z`));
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
	const known = ['buyer_reference', 'sender.sender_name', 'sender.vat_id', 'sender.country', 'sender.phone', 'sender.email', 'sender.iban',
		'recipient.display_name', 'recipient.email', 'recipient.vat_id', 'recipient.address.country', 'due_date', 'issue_date', 'lines', 'totals', 'skonto_percent', 'tax_rate'];
	const name = (field: string) =>
		known.includes(field)
			? field
			: ['sender.street', 'sender.postal_code', 'sender.city'].includes(field)
				? 'sender.address'
				: field.startsWith('recipient.address.')
					? 'recipient.address'
					: 'other';
	return [...new Set(fields.map((f) => `invoice.files.field.${name(f)}`))];
}

/** What an XRechnung still needs from the sender data; asked for only when the invoice carries a reference of the customer. */
export const xrechnungSenderGaps = (s: Partial<Record<'phone' | 'email' | 'iban', string | null>>) => (['phone', 'email', 'iban'] as const).filter((k) => !s[k]?.trim());
