import { invoiceManifest } from './manifest';
import type { InvoiceDocument } from '#lib/api/client';
import { describe, expect, it } from 'vitest';
import { addDays, CONVERSIONS, emptyHeading, itemNumber, serviceText, gapKeys, paymentEffect, paymentState, termOf, termOptions, toPatch, draftProblems, emptyLine, isEntryKind, normalizeDecimal, orderStateKey, toInput, typeForKind, todayIso, type DraftForm, formFromDocument, lineInputs, previewLines } from './documents';

const form = (over: Partial<DraftForm> = {}): DraftForm => ({
	contactId: 'c1',
	issueDate: '2026-12-01',
	deliveryDate: '',
	dueDate: '',
	buyerReference: '',
	headerText: '',
	footerText: '',
	note: '',
	lines: [{ description: 'Etiketten', unit: '', quantity: '2', unitPrice: '12,50', taxRate: '19' }],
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
			delivery_period: 'day',
			header_text: null,
			footer_text: null,
			note: 'Eilig',
			lines: [{ kind: 'item', description: 'Etiketten', quantity: '2', unit_price: '12.50', tax_rate: '19' }]
		});
	});

	it('reports a missing customer, bad date, empty lines and bad line fields', () => {
		expect(draftProblems(form({ contactId: '', issueDate: '' }))).toEqual(['contact', 'issueDate']);
		expect(draftProblems(form({ lines: [emptyLine()] }))).toEqual(['noLines']);
		expect(draftProblems(form({ lines: [{ description: '', unit: '', quantity: 'x', unitPrice: '1', taxRate: '120' }] }))).toEqual([
			{ line: 0, field: 'description' },
			{ line: 0, field: 'quantity' },
			{ line: 0, field: 'taxRate' }
		]);
	});
});

describe('WP-F6a kinds and flow', () => {
	it('entry kinds are quote, order and invoice, nothing else', () => {
		expect(isEntryKind('order_confirmation')).toBe(true);
		expect(isEntryKind('quote')).toBe(true);
		expect(isEntryKind('invoice')).toBe(true);
		expect(isEntryKind('credit_note')).toBe(false);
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

describe('draft editor (WP-F6b)', () => {
	const doc = {
		contact_id: 'c1',
		issue_date: '2026-12-05',
		delivery_date: null,
		note: null,
		lines: [
			{ id: 'l1', position: 1, kind: 'item', item_id: 'i1', description: 'Flyer', unit: 'Stk', quantity: '2.5000', second_quantity: null, unit_price: '100.0000', tax_rate: '19.0000', discount_kind: 'percent', discount_value: '5.0000' },
			{ id: 'l2', position: 2, kind: 'text', item_id: null, description: 'Hinweis', unit: null, quantity: null, second_quantity: null, unit_price: null, tax_rate: null, discount_kind: null, discount_value: null }
		]
	} as unknown as InvoiceDocument;

	it('shows stored values without trailing zeros and with a decimal comma', () => {
		const form = formFromDocument(doc);
		expect(form.lines[0]).toMatchObject({ quantity: '2,5', unitPrice: '100', taxRate: '19' });
	});

	it('keeps the line fields it does not edit (item, discount, text lines)', () => {
		const lines = lineInputs(formFromDocument(doc).lines);
		expect(lines).toEqual([
			{ kind: 'item', item_id: 'i1', unit: 'Stk', discount_kind: 'percent', discount_value: '5.0000', description: 'Flyer', quantity: '2.5', unit_price: '100', tax_rate: '19' },
			{ kind: 'text', description: 'Hinweis' }
		]);
	});

	it('has no preview while a line is unfinished and ignores a still empty one', () => {
		const form = formFromDocument(doc);
		form.lines.push(emptyLine());
		expect(previewLines(form.lines)).toHaveLength(2);
		form.lines[2].description = 'Neu';
		expect(previewLines(form.lines)).toBeNull();
	});
});

describe('write an invoice (card 87A186A3)', () => {
	it('counts the term over the end of a month and a year', () => {
		expect(addDays('2026-12-29', 14)).toBe('2027-01-12');
		expect(addDays('2028-02-28', 2)).toBe('2028-03-01');
		expect(addDays('', 14)).toBe('');
	});

	it('offers the term of the company once and finds the stored one again', () => {
		expect(termOptions(14)).toEqual([0, 7, 14, 30]);
		expect(termOptions(21)).toEqual([0, 7, 14, 21, 30]);
		expect(termOf('2026-12-29', '2027-01-05', termOptions(14))).toBe(7);
		expect(termOf('2026-12-29', '2027-01-06', termOptions(14))).toBe('date');
		expect(termOf('2026-12-29', '', termOptions(14))).toBe('date');
	});

	it('only an invoice carries a due date and the reference of the customer', () => {
		const typed = form({ dueDate: '2026-12-15', buyerReference: ' 04011000-1234512345-06 ' });
		expect(toPatch(typed, 'invoice')).toMatchObject({ due_date: '2026-12-15', buyer_reference: '04011000-1234512345-06' });
		expect(toPatch(typed, 'quote')).not.toHaveProperty('due_date');
		expect(toPatch(typed, 'credit_note')).toMatchObject({ due_date: '2026-12-01' });
		expect(draftProblems(form({ dueDate: '2026-11-30' }))).toEqual(['dueDate']);
	});

	it('a credit note is typed positive and stored negative', () => {
		expect(toPatch(form(), 'credit_note').lines[0]).toMatchObject({ quantity: '-2', unit_price: '12.50' });
		const stored = { kind: 'credit_note', issue_date: '2026-12-01', lines: [{ kind: 'item', description: 'Etiketten', quantity: '-2.5000', unit_price: '12.5000', tax_rate: '19.0000' }] } as unknown as InvoiceDocument;
		expect(formFromDocument(stored).lines[0].quantity).toBe('2,5');
		expect(lineInputs(formFromDocument(stored).lines, true)[0]).toMatchObject({ quantity: '-2.5' });
	});

	it('says what a payment does to the open amount', () => {
		expect(paymentEffect('1.190,00', '1190.00')).toEqual({ amount: '1190.00', rest: 0 });
		expect(paymentEffect('500', '1190.00')).toEqual({ amount: '500.00', rest: 69000 });
		expect(paymentEffect('1190,01', '1190.00')?.rest).toBe(-1);
		for (const wrong of ['', '0', '0,00', '-5', '1,234', 'abc', '1.19.0']) expect(paymentEffect(wrong, '1190.00'), wrong).toBeNull();
	});

	it('names the state of an invoice in plain terms', () => {
		expect(paymentState({ payment_status: 'settled', paid: '0.00', skonto: '0.00' })).toBe('credited');
		expect(paymentState({ payment_status: 'settled', paid: '10.00', skonto: '0.00' })).toBe('settled');
		expect(paymentState({ payment_status: 'partial', paid: '0.00', skonto: '0.00' })).toBe('partial');
	});

	it('names what the e-invoice lacked once each, in both languages', () => {
		const keys = gapKeys(['buyer_reference', 'sender.postal_code', 'sender.city', 'recipient.address.city', 'recipient.address.country', 'tax_rate', 'lines', 'unknown']);
		expect(keys).toEqual(['buyer_reference', 'sender.address', 'recipient.address', 'recipient.address.country', 'tax_rate', 'lines', 'other'].map((k) => `invoice.files.field.${k}`));
		for (const texts of [invoiceManifest.messages.de, invoiceManifest.messages.en]) for (const key of keys) expect(texts[key], key).toBeTruthy();
	});
});

describe('texts, headings, units and date of supply (card 694E14F5)', () => {
	it('a month is stored as its last day and comes back as a month', () => {
		expect(toPatch(form({ deliveryDate: '2028-02' }), 'invoice')).toMatchObject({ delivery_date: '2028-02-29', delivery_period: 'month' });
		expect(toPatch(form(), 'invoice')).toMatchObject({ delivery_date: null, delivery_period: 'day' });
		const stored = { kind: 'invoice', issue_date: '2026-12-01', delivery_date: '2026-11-30', delivery_period: 'month', lines: [] } as unknown as InvoiceDocument;
		expect(formFromDocument(stored).deliveryDate).toBe('2026-11');
		expect(serviceText('2026-11-30', 'month', 'de')).toBe('November 2026');
		expect(serviceText('2026-11-30', 'day', 'de')).toBe('30.11.2026');
		expect(serviceText(null, 'day', 'de')).toBe('');
	});

	it('only finalizing asks for the date of supply', () => {
		expect(draftProblems(form())).toEqual([]);
		expect(draftProblems(form(), true)).toEqual(['serviceDate']);
		expect(draftProblems(form({ deliveryDate: '2026-11' }), true)).toEqual([]);
	});

	it('headings carry a text only, are not counted and are no line on their own', () => {
		const heading = { ...emptyHeading(), description: ' Druck ' };
		expect(lineInputs([heading, emptyHeading(), ...form().lines])).toEqual([
			{ kind: 'heading', description: 'Druck' },
			{ kind: 'item', description: 'Etiketten', quantity: '2', unit_price: '12.50', tax_rate: '19' }
		]);
		expect(draftProblems(form({ lines: [heading] }))).toEqual(['noLines']);
		expect(itemNumber([heading, ...form().lines, heading, ...form().lines], 3)).toBe(2);
		// the wrong field is the one in the form, also behind empty rows
		expect(draftProblems(form({ lines: [emptyLine(), { ...emptyLine(), description: 'x' }] }))).toEqual([{ line: 1, field: 'unitPrice' }]);
	});

	it('unit and texts go to the server; texts nobody could see are left to it', () => {
		const typed = form({ headerText: ' Hallo ', lines: [{ ...form().lines[0], unit: 'Std.' }] });
		expect(toPatch(typed, 'invoice')).toMatchObject({ header_text: 'Hallo', footer_text: null, lines: [{ unit: 'Std.' }] });
		expect(toInput(typed, 't', 'invoice', true)).not.toHaveProperty('footer_text');
		expect(toInput(typed, 't', 'invoice', true)).toMatchObject({ header_text: 'Hallo' });
		expect(toInput(typed, 't', 'invoice')).toMatchObject({ footer_text: null });
	});
});

describe('navigation of the draft editor (WP-F6b)', () => {
	it('keeps „Belege“ active on the edit route', () => {
		const item = invoiceManifest.navigation?.flatMap((g) => g.items).find((i) => i.id === 'documents');
		expect(item?.matches?.test('/invoice/0F6B0000-0000-4000-8000-000000000001/edit')).toBe(true);
	});
});
