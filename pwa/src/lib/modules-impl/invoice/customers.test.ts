import { describe, expect, it } from 'vitest';
import type { Contact, InvoiceSettings } from '#lib/api/client';
import { customerForm, customerInput, customerProblems, emptyCustomer, groupIban, lacksAddress, senderForm, senderGaps, senderPatch, senderProblems, validIban } from './customers';

// Card 0CED3CEF. Synthetic data; the IBAN is the public ISO example.
const contact = (extra: Partial<Contact> = {}): Contact => ({
	id: 'c1', kind: 'organization', display_name: 'Muster GmbH', is_customer: true, is_supplier: false, is_correspondent: false, created_at: '', updated_at: '', ...extra
});
const settings = (extra: Partial<InvoiceSettings> = {}): InvoiceSettings => ({
	configured: true, rev: 1, currency: 'EUR', payment_term_days: 30, require_einvoice: false, foreign_order_warn_days: 7, sender_name: 'Beispiel Druck GmbH', iban: 'DE89370400440532013000', ...extra
});

describe('customer form', () => {
	it('keeps further addresses, labels and e-mails of the contact', () => {
		const stored = contact({
			addresses: [{ label: 'Sitz', street: 'Alt 1', postal_code: '1', city: 'A', country: 'AT' }, { label: 'Lager', city: 'B' }],
			emails: [{ email: 'alt@example.org', label: 'Zentrale' }, { email: 'zwei@example.org' }]
		});
		const input = customerInput({ ...customerForm(stored), street: 'Neu 2', email: 'neu@example.org' }, stored);
		expect(input.addresses).toEqual([{ label: 'Sitz', street: 'Neu 2', postal_code: '1', city: 'A', country: 'AT' }, { label: 'Lager', city: 'B' }]);
		expect(input.emails).toEqual([{ email: 'neu@example.org', label: 'Zentrale' }, { email: 'zwei@example.org' }]);
		expect(input.is_customer).toBe(true);
		expect('bank_accounts' in input || 'aliases' in input || 'is_supplier' in input).toBe(false);
	});

	it('names a person from first and last name and does not store the preselected country as an address', () => {
		const input = customerInput({ ...emptyCustomer(), kind: 'person', name: 'wird ignoriert', firstName: ' Kim ', lastName: 'Beispiel' });
		expect(input).toMatchObject({ kind: 'person', display_name: 'Kim Beispiel', first_name: 'Kim', last_name: 'Beispiel', company_name: '', addresses: [], emails: [] });
		expect(customerForm(contact({ kind: 'person', display_name: 'Anna Maria Beispiel' }))).toMatchObject({ firstName: 'Anna Maria', lastName: 'Beispiel' });
	});

	it('names every wrong field at once', () => {
		expect(Object.keys(customerProblems({ ...emptyCustomer(), email: 'buchhaltung@muster', vatId: '1' }))).toEqual(['name', 'email', 'vatId']);
		expect(Object.keys(customerProblems({ ...emptyCustomer(), kind: 'person' }))).toEqual(['firstName', 'lastName']);
		expect(customerProblems({ ...emptyCustomer(), name: 'Muster GmbH', email: 'name@firma.example', vatId: 'de 123.456.789' })).toEqual({});
	});
});

describe('sender data', () => {
	it('sends only what changed, so that hidden settings stay', () => {
		const stored = settings({ phone: '0221 1' });
		expect(senderPatch(senderForm(stored), stored)).toEqual({});
		expect(senderPatch({ ...senderForm(stored), city: ' Köln ', phone: '' }, stored)).toEqual({ city: 'Köln', phone: null });
	});

	it('checks IBAN digits, BIC, e-mail and the mandatory name', () => {
		expect(validIban('DE89 3704 0044 0532 0130 00')).toBe(true);
		expect(validIban('DE89 3704 0044 0532 0130 01')).toBe(false);
		expect(groupIban('DE89370400440532013000')).toBe('DE89 3704 0044 0532 0130 00');
		const form = { ...senderForm(settings()), sender_name: ' ', iban: 'DE89 3704 0044 0532 0130 01', bic: 'X', email: 'a@b' };
		expect(Object.keys(senderProblems(form))).toEqual(['sender_name', 'email', 'iban', 'bic']);
		expect(senderProblems(senderForm(settings()))).toEqual({});
	});
});

describe('gaps of a complete invoice', () => {
	it('needs the own address, one of the two tax numbers and the address of the customer', () => {
		expect(senderGaps({})).toEqual(['address', 'tax']);
		expect(senderGaps({ street: 'Weg 1', postal_code: '1', city: 'X', vat_id: 'DE123456789' })).toEqual([]);
		expect(senderGaps({ street: 'Weg 1', postal_code: '1', city: ' ', tax_number: '1' })).toEqual(['address']);
		expect(lacksAddress(contact())).toBe(true);
		expect(lacksAddress(contact({ addresses: [{ street: 'Weg 1', postal_code: '1', city: 'X' }] }))).toBe(false);
	});
});
