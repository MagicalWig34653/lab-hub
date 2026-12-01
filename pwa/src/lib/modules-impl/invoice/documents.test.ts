import { describe, expect, it } from 'vitest';
import { CONVERSIONS, draftProblems, emptyLine, isEntryKind, normalizeDecimal, orderStateKey, toInput, typeForKind, todayIso, type DraftForm } from './documents';

const form = (over: Partial<DraftForm> = {}): DraftForm => ({
	contactId: 'c1',
	issueDate: '2026-12-01',
	deliveryDate: '',
	note: '',
	lines: [{ description: 'Etiketten', quantity: '2', unitPrice: '12,50', taxRate: '19' }],
	...over
});

describe('WP-F6a decimals', () => {
	it('accepts German and English notation and rejects junk', () => {
		expect(normalizeDecimal('12,5')).toBe('12.5');
		expect(normalizeDecimal(' 7 ')).toBe('7');
		expect(normalizeDecimal('1e3')).toBeNull();
		expect(normalizeDecimal('')).toBeNull();
		expect(normalizeDecimal('1.23456')).toBeNull();
	});
});

describe('WP-F6a draft checks', () => {
	it('a complete order draft has no problems and is sent as decimal strings', () => {
		expect(draftProblems(form())).toEqual([]);
		const input = toInput(form({ deliveryDate: '2026-12-15', note: ' Eilig ' }), 'type-1');
		expect(input).toEqual({
			document_type_id: 'type-1',
			contact_id: 'c1',
			issue_date: '2026-12-01',
			delivery_date: '2026-12-15',
			note: 'Eilig',
			lines: [{ kind: 'item', description: 'Etiketten', quantity: '2', unit_price: '12.50', tax_rate: '19' }]
		});
	});

	it('reports a missing customer, bad date, empty lines and bad line fields', () => {
		expect(draftProblems(form({ contactId: '', issueDate: '' }))).toEqual(['contact', 'issueDate']);
		expect(draftProblems(form({ lines: [emptyLine()] }))).toEqual(['noLines']);
		expect(draftProblems(form({ lines: [{ description: '', quantity: 'x', unitPrice: '1', taxRate: '120' }] }))).toEqual([
			{ line: 0, field: 'description' },
			{ line: 0, field: 'quantity' },
			{ line: 0, field: 'taxRate' }
		]);
	});
});

describe('WP-F6a kinds and flow', () => {
	it('entry kinds are quote and order, nothing else', () => {
		expect(isEntryKind('order_confirmation')).toBe(true);
		expect(isEntryKind('quote')).toBe(true);
		expect(isEntryKind('invoice')).toBe(false);
		expect(isEntryKind(null)).toBe(false);
	});

	it('an order converts to delivery note and invoice, never back to a quote', () => {
		expect(CONVERSIONS.order_confirmation).toEqual(['delivery_note', 'invoice']);
		expect(CONVERSIONS.invoice).toBeUndefined();
	});

	it('picks the first active type of a kind', () => {
		const base = { code: '', name: '', default_series_id: null, created_at: '', updated_at: '' };
		const types = [
			{ ...base, id: 'a', kind: 'order_confirmation' as const, active: false },
			{ ...base, id: 'b', kind: 'order_confirmation' as const, active: true },
			{ ...base, id: 'c', kind: 'quote' as const, active: true }
		];
		expect(typeForKind(types, 'order_confirmation')?.id).toBe('b');
		expect(typeForKind(types, 'invoice')).toBeUndefined();
	});

	it('maps the order state to message keys', () => {
		expect(orderStateKey({ kind: 'order_confirmation', status: 'draft', order_state: null })).toBe('invoice.order.state.draft');
		expect(orderStateKey({ kind: 'order_confirmation', status: 'final', order_state: 'delivered' })).toBe('invoice.order.state.delivered');
		expect(orderStateKey({ kind: 'quote', status: 'final', order_state: null })).toBeNull();
	});

	it('formats today as an ISO date in local time', () => {
		expect(todayIso(new Date(2026, 11, 1))).toBe('2026-12-01');
	});
});
