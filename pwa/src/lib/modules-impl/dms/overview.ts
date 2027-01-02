import type { DmsDocumentKind, DmsDocumentSource } from '#lib/api/client';
import { formatDate } from '#lib/format';
import type { Locale } from '#lib/i18n/index.svelte';
import { formatMoney } from '#lib/format';

/** Document kinds of the extractor (contract `DmsDocumentKind`), with their text keys (literal keys so the unused-text test sees them). */
export const KIND_LABEL = {
	invoice: 'dms.kind.invoice',
	credit_note: 'dms.kind.credit_note',
	receipt: 'dms.kind.receipt',
	contract: 'dms.kind.contract',
	letter: 'dms.kind.letter',
	bank_statement: 'dms.kind.bank_statement',
	insurance: 'dms.kind.insurance',
	tax_notice: 'dms.kind.tax_notice',
	reminder: 'dms.kind.reminder',
	other: 'dms.kind.other'
} as const satisfies Record<DmsDocumentKind, string>;
export const KINDS = Object.keys(KIND_LABEL) as DmsDocumentKind[];

/** Fact types of the contract with their text keys. */
export const FACT_LABEL = {
	invoice_number: 'dms.fact.invoice_number',
	reference: 'dms.fact.reference',
	date: 'dms.fact.date',
	due_date: 'dms.fact.due_date',
	deadline: 'dms.fact.deadline',
	amount: 'dms.fact.amount',
	amount_gross: 'dms.fact.amount_gross',
	amount_net: 'dms.fact.amount_net',
	amount_tax: 'dms.fact.amount_tax',
	iban: 'dms.fact.iban',
	vat_id: 'dms.fact.vat_id',
	seller: 'dms.fact.seller',
	title: 'dms.fact.title',
	// WP-D8
	counterparty: 'dms.fact.counterparty',
	contract_number: 'dms.fact.contract_number',
	period_start: 'dms.fact.period_start',
	period_end: 'dms.fact.period_end',
	term: 'dms.fact.term',
	notice_period: 'dms.fact.notice_period',
	auto_renewal: 'dms.fact.auto_renewal',
	recurring_amount: 'dms.fact.recurring_amount',
	payment_interval: 'dms.fact.payment_interval',
	policy_number: 'dms.fact.policy_number',
	premium: 'dms.fact.premium',
	notice_type: 'dms.fact.notice_type',
	tax_number: 'dms.fact.tax_number',
	tax_id: 'dms.fact.tax_id',
	objection_deadline: 'dms.fact.objection_deadline',
	settlement_amount: 'dms.fact.settlement_amount',
	balance_opening: 'dms.fact.balance_opening',
	balance_closing: 'dms.fact.balance_closing',
	amount_tax_7: 'dms.fact.amount_tax_7',
	amount_tax_19: 'dms.fact.amount_tax_19',
	payment_method: 'dms.fact.payment_method',
	insurer: 'dms.fact.insurer',
	authority: 'dms.fact.authority'
} as const;
export const AMOUNT_FACTS = new Set(['amount', 'amount_gross', 'amount_net', 'amount_tax', 'recurring_amount', 'premium', 'settlement_amount', 'balance_opening', 'balance_closing', 'amount_tax_7', 'amount_tax_19']);
export const DATE_FACTS = new Set(['date', 'due_date', 'deadline', 'period_start', 'period_end', 'objection_deadline']);
const DURATION_FACTS = new Set(['term', 'notice_period']);

/** Value texts of the enumerated facts (literal keys). */
const INTERVAL_LABEL: Record<string, string> = {
	monthly: 'dms.interval.monthly',
	quarterly: 'dms.interval.quarterly',
	semiannual: 'dms.interval.semiannual',
	yearly: 'dms.interval.yearly'
};
const NOTICE_TYPE_LABEL: Record<string, string> = {
	tax_assessment: 'dms.noticeType.tax_assessment',
	tax_prepayment: 'dms.noticeType.tax_prepayment',
	fee_notice: 'dms.noticeType.fee_notice',
	fine: 'dms.noticeType.fine',
	hearing: 'dms.noticeType.hearing',
	summons: 'dms.noticeType.summons',
	reminder: 'dms.noticeType.reminder',
	request: 'dms.noticeType.request',
	notice: 'dms.noticeType.notice'
};
const PAYMENT_METHOD_LABEL: Record<string, string> = {
	cash: 'dms.paymentMethod.cash',
	debit_card: 'dms.paymentMethod.debit_card',
	credit_card: 'dms.paymentMethod.credit_card',
	paypal: 'dms.paymentMethod.paypal',
	card: 'dms.paymentMethod.card'
};
const DURATION_UNIT = { Y: 'year', M: 'month', W: 'week', D: 'day' } as const;

/** ISO 8601 duration of the extractor (`P3M`, `P4W`, `P30D`, `P1Y`) as a localised text; anything else is returned unchanged. */
function formatDuration(value: string, locale: Locale): string {
	const m = /^P(\d{1,4})([YMWD])$/.exec(value);
	if (!m) return value;
	try {
		return new Intl.NumberFormat(locale, { style: 'unit', unit: DURATION_UNIT[m[2] as keyof typeof DURATION_UNIT], unitDisplay: 'long' }).format(Number(m[1]));
	} catch {
		return value;
	}
}

/** Display text of a fact value: amounts with currency (negative = refund or debit balance), dates, durations, enumerations, grouped IBAN. */
export function factValue(type: string, value: string, currency: string | null | undefined, locale: Locale, t: (key: string) => string): string {
	if (AMOUNT_FACTS.has(type)) return formatMoney(value, currency, locale) || value;
	if (DATE_FACTS.has(type)) return formatDate(value, locale) || value;
	if (DURATION_FACTS.has(type)) return value === 'indefinite' ? t('dms.term.indefinite') : formatDuration(value, locale);
	if (type === 'payment_interval') return value in INTERVAL_LABEL ? t(INTERVAL_LABEL[value]) : value;
	if (type === 'notice_type') return value in NOTICE_TYPE_LABEL ? t(NOTICE_TYPE_LABEL[value]) : value;
	if (type === 'payment_method') return value in PAYMENT_METHOD_LABEL ? t(PAYMENT_METHOD_LABEL[value]) : value;
	if (type === 'auto_renewal') return value === 'true' ? t('dms.bool.yes') : value === 'false' ? t('dms.bool.no') : value;
	if (type === 'iban') return value.replace(/\s+/g, '').replace(/(.{4})/g, '$1 ').trim();
	return value;
}

/** Origin of a document (contract `DmsDocumentSource`) with text keys. */
export const SOURCE_LABEL = {
	upload: 'dms.source.upload',
	mail: 'dms.source.mail',
	folder: 'dms.source.folder',
	share: 'dms.source.share',
	import: 'dms.source.import',
	api: 'dms.source.api',
	record: 'dms.source.record',
	unknown: 'dms.source.unknown'
} as const satisfies Record<DmsDocumentSource, string>;

// --- calendar helpers on `yyyy-MM-dd` strings (no time zone arithmetic beyond UTC date math) ---

export function localToday(now: Date = new Date()): string {
	const month = String(now.getMonth() + 1).padStart(2, '0');
	return `${now.getFullYear()}-${month}-${String(now.getDate()).padStart(2, '0')}`;
}

export function addDays(day: string, days: number): string {
	const d = new Date(`${day}T00:00:00Z`);
	d.setUTCDate(d.getUTCDate() + days);
	return d.toISOString().slice(0, 10);
}

export { formatMoney };
/** True when a due date lies before today. */
export const isOverdue = (due: string | null | undefined, today: string): boolean => Boolean(due) && (due as string) < today;
