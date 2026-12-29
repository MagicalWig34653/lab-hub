import type { Contact, ContactInput, InvoiceSettings, InvoiceSettingsPatch } from '#lib/api/client';

// Pages "Kunden" and "Absenderdaten" (card 0CED3CEF): the rules behind the two forms, used by the pages and by the sheets over a document.

/** Error texts by field; the server checks again and has the last word. */
/** After a change: a corrected field loses its message, the others keep theirs. */
export const stillWrong = (shown: FieldErrors, now: FieldErrors): FieldErrors => Object.fromEntries(Object.entries(shown).filter(([field]) => now[field]));

export type FieldErrors = Record<string, string>;

// Same rules as the backend (`ContactValidation`, `InvoiceValidation`), so that every wrong field is named at once.
const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const VAT_ID = /^[A-Z]{2}[A-Z0-9]{2,12}$/;
const BIC = /^[A-Z0-9]{8}([A-Z0-9]{3})?$/;
const ABBREVIATION = /^[A-Za-z0-9]{1,10}$/;

export function validIban(text: string): boolean {
	const iban = text.replace(/\s/g, '').toUpperCase();
	if (!/^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/.test(iban)) return false;
	const digits = (iban.slice(4) + iban.slice(0, 4)).replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
	return BigInt(digits) % 97n === 1n;
}

/** Groups of four, as printed on paper. */
export const groupIban = (iban: string | null | undefined): string => (iban ?? '').replace(/\s/g, '').replace(/(.{4})(?=.)/g, '$1 ');

export interface CustomerForm {
	kind: 'organization' | 'person';
	name: string;
	firstName: string;
	lastName: string;
	street: string;
	postalCode: string;
	city: string;
	country: string;
	email: string;
	vatId: string;
	note: string;
}

export const emptyCustomer = (): CustomerForm => ({
	kind: 'organization', name: '', firstName: '', lastName: '', street: '', postalCode: '', city: '', country: 'DE', email: '', vatId: '', note: ''
});

/** The form shows the first address and the first e-mail; `customerInput` puts them back without touching the others. */
export function customerForm(c: Contact): CustomerForm {
	const a = c.addresses?.[0];
	// a person stored with a display name only (e.g. from a document): split it, so that nothing has to be typed again
	const words = c.display_name.trim().split(/\s+/);
	const split = c.kind === 'person' && !c.first_name && !c.last_name;
	return {
		kind: c.kind,
		name: c.kind === 'organization' ? c.display_name : (c.company_name ?? ''),
		firstName: split ? words.slice(0, -1).join(' ') : (c.first_name ?? ''),
		lastName: split ? (words.at(-1) ?? '') : (c.last_name ?? ''),
		street: a?.street ?? '',
		postalCode: a?.postal_code ?? '',
		city: a?.city ?? '',
		country: a ? (a.country ?? '') : 'DE',
		email: c.emails?.[0]?.email ?? '',
		vatId: c.vat_id ?? '',
		note: c.note ?? ''
	};
}

export const customerName = (f: CustomerForm): string => (f.kind === 'person' ? `${f.firstName.trim()} ${f.lastName.trim()}`.trim() : f.name.trim());

export function customerInput(f: CustomerForm, stored?: Contact | null): ContactInput {
	const person = f.kind === 'person';
	const [first, ...otherAddresses] = stored?.addresses ?? [];
	const address = { ...first, street: f.street.trim(), postal_code: f.postalCode.trim(), city: f.city.trim(), country: f.country };
	// the preselected country alone is no address
	const hasAddress = !!(address.street || address.postal_code || address.city || address.label);
	const [firstEmail, ...otherEmails] = stored?.emails ?? [];
	return {
		kind: f.kind,
		display_name: customerName(f),
		first_name: person ? f.firstName.trim() : '',
		last_name: person ? f.lastName.trim() : '',
		company_name: person ? '' : f.name.trim(),
		vat_id: f.vatId.trim(),
		note: f.note.trim(),
		is_customer: true,
		addresses: [...(hasAddress ? [address] : []), ...otherAddresses],
		emails: [...(f.email.trim() ? [{ ...firstEmail, email: f.email.trim() }] : []), ...otherEmails]
	};
}

export function customerProblems(f: CustomerForm): FieldErrors {
	const errors: FieldErrors = {};
	if (f.kind === 'person') {
		if (!f.firstName.trim()) errors.firstName = 'invoice.customers.problem.firstName';
		if (!f.lastName.trim()) errors.lastName = 'invoice.customers.problem.lastName';
	} else if (!f.name.trim()) errors.name = 'invoice.customers.problem.name';
	if (f.email.trim() && !EMAIL.test(f.email.trim())) errors.email = 'invoice.problem.email';
	if (f.vatId.trim() && !VAT_ID.test(f.vatId.toUpperCase().replace(/[\s.-]/g, ''))) errors.vatId = 'invoice.problem.vatId';
	return errors;
}

/** Server field (`errors[].field`) → field of the customer form. */
export const CUSTOMER_FIELDS: Record<string, keyof CustomerForm> = {
	display_name: 'name', company_name: 'name', first_name: 'firstName', last_name: 'lastName', vat_id: 'vatId', note: 'note', 'emails[0].email': 'email',
	'addresses[0].street': 'street', 'addresses[0].postal_code': 'postalCode', 'addresses[0].city': 'city', 'addresses[0].country': 'country'
};

/** A contact that also belongs to documents or foreign orders only stops being a customer; it is never deleted from here. */
export const staysAsContact = (c: Contact): boolean => c.is_supplier || c.is_correspondent;

// ---- sender data ----

export const SENDER_FIELDS = [
	'sender_name', 'sender_addition', 'street', 'postal_code', 'city', 'country', 'tax_number', 'vat_id', 'email', 'phone', 'mobile', 'fax', 'website', 'bank_name', 'iban', 'bic', 'currency', 'abbreviation', 'payment_term_days', 'header_text', 'footer_text'
] as const;
export type SenderField = (typeof SENDER_FIELDS)[number];
export type SenderForm = Record<SenderField, string>;

export function senderForm(s: InvoiceSettings): SenderForm {
	const form = Object.fromEntries(SENDER_FIELDS.map((k) => [k, String(s[k] ?? '')])) as SenderForm;
	form.iban = groupIban(form.iban);
	if (!s.configured) form.country = 'DE';
	return form;
}

/** Only what was changed goes to the server; everything the page does not show stays as it is. */
export function senderPatch(form: SenderForm, stored: InvoiceSettings): InvoiceSettingsPatch {
	const before = senderForm(stored);
	const changed = SENDER_FIELDS.filter((k) => !stored.configured || form[k].trim() !== before[k]);
	return Object.fromEntries(changed.map((k) => [k, k === 'payment_term_days' ? Number(form[k]) : form[k].trim() || null])) as InvoiceSettingsPatch;
}

export function senderProblems(f: SenderForm): FieldErrors {
	const errors: FieldErrors = {};
	if (!f.sender_name.trim()) errors.sender_name = 'invoice.sender.problem.name';
	if (f.email.trim() && !EMAIL.test(f.email.trim())) errors.email = 'invoice.problem.email';
	if (f.iban.trim() && !validIban(f.iban)) errors.iban = 'invoice.sender.problem.iban';
	if (f.bic.trim() && !BIC.test(f.bic.replace(/\s/g, '').toUpperCase())) errors.bic = 'invoice.sender.problem.bic';
	if (f.abbreviation.trim() && !ABBREVIATION.test(f.abbreviation.trim())) errors.abbreviation = 'invoice.sender.problem.abbreviation';
	if (!/^\d{1,3}$/.test(f.payment_term_days.trim()) || Number(f.payment_term_days) > 365) errors.payment_term_days = 'invoice.sender.problem.termDays';
	return errors;
}

// ---- what a complete invoice still lacks (§ 14 UStG: both addresses, one of the two tax numbers) ----

export type SenderGap = 'address' | 'tax';

export function senderGaps(s: Partial<Record<Exclude<SenderField, 'payment_term_days'>, string | null>>): SenderGap[] {
	const has = (k: Exclude<SenderField, 'payment_term_days'>) => !!s[k]?.trim();
	return [...(has('street') && has('postal_code') && has('city') ? [] : (['address'] as const)), ...(has('tax_number') || has('vat_id') ? [] : (['tax'] as const))];
}

export function lacksAddress(c: Contact): boolean {
	const a = c.addresses?.[0];
	return !(a?.street?.trim() && a.postal_code?.trim() && a.city?.trim());
}

/** Contacts with the same VAT number, from the answer to a save. */
export const sameVat = (c: Contact): { id: string; name: string }[] => (c.duplicates ?? []).filter((d) => d.reasons.includes('vat_id')).map((d) => ({ id: d.id, name: d.display_name }));

/** What the customer list says after coming back from the form. */
export interface CustomerNotice {
	kind: 'saved' | 'deleted' | 'removed';
	name: string;
	others?: { id: string; name: string }[];
}
