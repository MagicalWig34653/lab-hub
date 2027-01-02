import { describe, expect, it } from 'vitest';
import { addDays, factValue, formatMoney } from './overview';

describe('WP-F4d fact values per kind', () => {
	const t = (key: string) => key;
	it('amounts including negative refunds and balances, in the currency', () => {
		expect(factValue('settlement_amount', '-120.50', 'EUR', 'de', t)).toContain('120,50');
		expect(factValue('settlement_amount', '-120.50', 'EUR', 'de', t)).toMatch(/^-|−/);
		expect(factValue('balance_closing', '1234.00', 'EUR', 'en', t)).toContain('1,234.00');
		for (const type of ['recurring_amount', 'premium', 'balance_opening', 'amount_tax_7', 'amount_tax_19']) expect(factValue(type, '7.00', 'EUR', 'de', t), type).toContain('7,00');
	});

	it('dates and ISO durations', () => {
		expect(factValue('period_end', '2026-12-31', null, 'de', t)).toBe('31.12.2026');
		expect(factValue('objection_deadline', '2026-12-31', null, 'de', t)).toBe('31.12.2026');
		expect(factValue('notice_period', 'P3M', null, 'de', t)).toBe('3 Monate');
		expect(factValue('term', 'P1Y', null, 'en', t)).toBe('1 year');
		expect(factValue('notice_period', 'P4W', null, 'en', t)).toBe('4 weeks');
		expect(factValue('notice_period', 'P30D', null, 'de', t)).toBe('30 Tage');
		expect(factValue('term', 'indefinite', null, 'de', t)).toBe('dms.term.indefinite');
		expect(factValue('term', 'garbage', null, 'de', t)).toBe('garbage');
	});

	it('enumerations map to texts, unknown values stay as they are', () => {
		expect(factValue('payment_interval', 'quarterly', null, 'de', t)).toBe('dms.interval.quarterly');
		expect(factValue('auto_renewal', 'true', null, 'de', t)).toBe('dms.bool.yes');
		expect(factValue('auto_renewal', 'false', null, 'de', t)).toBe('dms.bool.no');
		expect(factValue('notice_type', 'tax_assessment', null, 'de', t)).toBe('dms.noticeType.tax_assessment');
		expect(factValue('payment_method', 'debit_card', null, 'de', t)).toBe('dms.paymentMethod.debit_card');
		expect(factValue('payment_method', 'bitcoin', null, 'de', t)).toBe('bitcoin');
	});

	it('IBAN is grouped by four, other text is unchanged', () => {
		expect(factValue('iban', 'DE89370400440532013000', null, 'de', t)).toBe('DE89 3704 0044 0532 0130 00');
		expect(factValue('counterparty', 'Muster GmbH', null, 'de', t)).toBe('Muster GmbH');
	});
});

describe('amounts', () => {
	it('formats the decimal string with the currency without a float round trip', () => {
		expect(formatMoney('119.00', 'EUR', 'de')).toContain('119,00');
		expect(formatMoney('9007199254740993.01', 'EUR', 'en')).toContain('9,007,199,254,740,993.01');
		expect(formatMoney(null, 'EUR', 'de')).toBe('');
		expect(formatMoney('5.00', null, 'de')).toBe('5.00');
	});
});

describe('calendar days', () => {
	it('adds days across the year', () => {
		expect(addDays('2026-12-30', 3)).toBe('2027-01-02');
	});
});
