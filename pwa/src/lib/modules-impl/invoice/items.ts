import type { InvoiceItem, InvoiceItemInput } from '#lib/api/client';
import type { Locale } from '#lib/i18n/index.svelte';
import type { FieldErrors } from './customers';
import { isFilled, isItem, normalizeDecimal, plainDecimal, type LineDraft } from './documents';

/** Articles (card 3FC0EF22): the form of the page and how an article becomes a line of a document. */
export interface ItemForm {
	name: string;
	sku: string;
	description: string;
	unit: string;
	price: string;
	priceIncludesTax: boolean;
	taxRate: string;
	/** Offered while writing documents. */
	active: boolean;
}

export const emptyItem = (): ItemForm => ({ name: '', sku: '', description: '', unit: '', price: '', priceIncludesTax: false, taxRate: '19', active: true });

/** A price in the form shows the cents, as money is written; finer prices keep their places. */
const withCents = (amount: string): string => {
	const [whole, fraction = ''] = plainDecimal(amount).split(',');
	return `${whole},${fraction.padEnd(2, '0')}`;
};

export const itemForm = (item: InvoiceItem): ItemForm => ({
	name: item.name,
	sku: item.sku ?? '',
	description: item.description ?? '',
	unit: item.unit ?? '',
	price: withCents(item.unit_price),
	priceIncludesTax: item.price_includes_tax,
	taxRate: plainDecimal(item.tax_rate),
	active: item.active
});

/** Call only after `itemProblems` found nothing. */
export const itemInput = (form: ItemForm): InvoiceItemInput => ({
	name: form.name.trim(),
	sku: form.sku.trim() || null,
	description: form.description.trim() || null,
	unit: form.unit || null,
	unit_price: normalizeDecimal(form.price)!,
	price_includes_tax: form.priceIncludesTax,
	tax_rate: normalizeDecimal(form.taxRate)!,
	active: form.active
});

export function itemProblems(form: ItemForm): FieldErrors {
	const errors: FieldErrors = {};
	if (!form.name.trim()) errors.name = 'invoice.items.problem.name';
	if (normalizeDecimal(form.price) === null) errors.price = 'invoice.items.problem.price';
	const rate = normalizeDecimal(form.taxRate);
	if (rate === null || Number(rate) < 0 || Number(rate) > 100) errors.taxRate = 'invoice.items.problem.taxRate';
	return errors;
}

/** Fields of the server and where they stand in the form. */
export const ITEM_FIELDS = { name: 'name', sku: 'sku', description: 'description', unit: 'unit', unit_price: 'price', tax_rate: 'taxRate' };

/** A price with at least the cents; finer prices keep up to four places. */
export const itemPrice = (amount: string, currency: string, locale: Locale): string =>
	new Intl.NumberFormat(locale, { style: 'currency', currency, maximumFractionDigits: 4 }).format(amount as `${number}`);

export const currencySymbol = (currency: string, locale: Locale): string =>
	new Intl.NumberFormat(locale, { style: 'currency', currency }).formatToParts(0).find((part) => part.type === 'currency')?.value ?? currency;

/** How often an article stands in a document. Counted by its words, so a line typed or rewritten by hand is judged by what it says. */
export function countInLines(lines: readonly LineDraft[], item: InvoiceItem, gross: boolean): number {
	const words = lineFromItem(item, gross).description;
	return lines.filter((line) => isItem(line) && line.description === words).length;
}

/**
 * The line a document gets from an article: a copy, so the document keeps its words when the article changes. It points at the
 * article, which therefore cannot be deleted as long as the line is stored. `gross`: the document counts with tax.
 */
export const lineFromItem = (item: InvoiceItem, gross: boolean): LineDraft => ({
	kind: 'item',
	description: [item.name, item.description].filter(Boolean).join('\n'),
	unit: item.unit ?? '',
	quantity: '1',
	unitPrice: plainDecimal(gross ? item.gross_unit_price : item.net_unit_price),
	taxRate: plainDecimal(item.tax_rate),
	rest: { item_id: item.id }
});

/** An empty last line takes the article; otherwise it goes to the end. */
export function insertLine(lines: readonly LineDraft[], line: LineDraft): { lines: LineDraft[]; index: number } {
	const last = lines.at(-1);
	const index = last && isItem(last) && !isFilled(last) ? lines.length - 1 : lines.length;
	return { lines: [...lines.slice(0, index), line], index };
}
