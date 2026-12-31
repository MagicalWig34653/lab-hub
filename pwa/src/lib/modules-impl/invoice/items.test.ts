import { describe, expect, it } from 'vitest';
import type { InvoiceItem } from '#lib/api/client';
import { emptyLine, type LineDraft } from './documents';
import { emptyItem, insertLine, itemForm, itemInput, itemPrice, itemProblems, lineFromItem } from './items';

const item = (extra: Partial<InvoiceItem> = {}): InvoiceItem => ({
	id: 'A', sku: 'B-1', name: 'Brett', description: 'Eiche', unit: 'm', unit_price: '119.0000', price_includes_tax: true, tax_rate: '19.0000',
	net_unit_price: '100.0000', gross_unit_price: '119.0000', track_stock: false, stock_quantity: null, active: true, created_at: '', updated_at: '', ...extra
});

describe('article form', () => {
	it('reads an article into the form and writes empty fields as null', () => {
		expect(itemForm(item())).toEqual({ name: 'Brett', sku: 'B-1', description: 'Eiche', unit: 'm', price: '119,00', priceIncludesTax: true, taxRate: '19', active: true });
		expect(itemForm(item({ unit_price: '6.5000' })).price).toBe('6,50');
		expect(itemForm(item({ unit_price: '0.0350' })).price).toBe('0,035');
		expect(itemInput({ ...emptyItem(), name: ' Brett ', price: '12,50' })).toEqual({
			name: 'Brett', sku: null, description: null, unit: null, unit_price: '12.50', price_includes_tax: false, tax_rate: '19', active: true
		});
	});
	it('names every field that is wrong', () => {
		expect(Object.keys(itemProblems(emptyItem()))).toEqual(['name', 'price']);
		expect(Object.keys(itemProblems({ ...emptyItem(), name: 'x', price: '1', taxRate: '101' }))).toEqual(['taxRate']);
	});
	it('shows at least cents and keeps finer prices', () => {
		expect(itemPrice('12.5000', 'EUR', 'de')).toBe('12,50\u00a0€');
		expect(itemPrice('0.0350', 'EUR', 'de')).toBe('0,035\u00a0€');
	});
});

describe('article into a document', () => {
	it('takes the price the document counts in', () => {
		expect(lineFromItem(item(), false)).toEqual({ kind: 'item', description: 'Brett\nEiche', unit: 'm', quantity: '1', unitPrice: '100', taxRate: '19', rest: { item_id: 'A' } });
		expect(lineFromItem(item({ description: null, unit: null }), true)).toEqual({ kind: 'item', description: 'Brett', unit: '', quantity: '1', unitPrice: '119', taxRate: '19', rest: { item_id: 'A' } });
	});
	it('fills the empty last line, else adds one', () => {
		const line = lineFromItem(item(), false);
		expect(insertLine([emptyLine()], line)).toEqual({ lines: [line], index: 0 });
		const typed: LineDraft = { ...emptyLine(), description: 'Montage' };
		expect(insertLine([typed], line)).toEqual({ lines: [typed, line], index: 1 });
		expect(insertLine([typed, emptyLine()], line)).toEqual({ lines: [typed, line], index: 1 });
	});
});
