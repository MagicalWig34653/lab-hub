import type { InvoiceDocumentType, InvoiceDocumentTypeInput, InvoiceSeries, InvoiceSeriesInput } from '#lib/api/client';

// no import from ./documents: the mock backend (mock/invoice.ts) loads this file under Node with type stripping
type DocumentKind = InvoiceDocumentType['kind'];

/** All kinds the backend knows (`invoice_document_types.kind`), in the order of the business flow. */
export const ALL_KINDS: readonly DocumentKind[] = ['quote', 'order_confirmation', 'delivery_note', 'invoice', 'credit_note'];

export type CounterScope = InvoiceSeries['counter_scope'];
export type FormatProblem = 'required' | 'too_long' | 'unknown_token' | 'unbalanced_brace' | 'counter_count' | 'invalid_digits';

type Part = { literal: string } | { token: 'YYYY' | 'YY' | 'MM' | 'ABBR' | 'CLIENT' | 'PROJECT' } | { counter: number };

const MAX_DIGITS = 12;

/** Same grammar as `InvoiceNumberFormat.parse` (backend): `{{`/`}}` escape braces, exactly one counter `{N}` or `{N:n}` (1–12 digits). */
function parse(template: string): { parts: Part[] } | { problem: FormatProblem; token?: string } {
	const parts: Part[] = [];
	let literal = '';
	let counters = 0;
	const flush = () => {
		if (literal) parts.push({ literal });
		literal = '';
	};
	for (let i = 0; i < template.length; ) {
		const c = template[i];
		if (c === '{') {
			if (template[i + 1] === '{') {
				literal += '{';
				i += 2;
				continue;
			}
			const close = template.indexOf('}', i + 1);
			if (close < 0) return { problem: 'unbalanced_brace' };
			const token = template.slice(i + 1, close);
			if (token.includes('{')) return { problem: 'unbalanced_brace' };
			flush();
			if (token === 'YYYY' || token === 'YY' || token === 'MM' || token === 'ABBR' || token === 'CLIENT' || token === 'PROJECT') parts.push({ token });
			else if (token === 'N') {
				parts.push({ counter: 1 });
				counters++;
			} else if (token.startsWith('N:')) {
				const digits = token.slice(2);
				const n = /^\d+$/.test(digits) ? Number(digits) : NaN;
				if (!(n >= 1 && n <= MAX_DIGITS)) return { problem: 'invalid_digits', token };
				parts.push({ counter: n });
				counters++;
			} else return { problem: 'unknown_token', token };
			i = close + 1;
		} else if (c === '}') {
			if (template[i + 1] !== '}') return { problem: 'unbalanced_brace' };
			literal += '}';
			i += 2;
		} else {
			literal += c;
			i++;
		}
	}
	flush();
	if (counters !== 1) return { problem: 'counter_count' };
	return { parts };
}

/** Problem code of a number format (the backend's field codes) or null. */
export function formatProblem(template: string): FormatProblem | null {
	const value = template.trim();
	if (!value) return 'required';
	if (value.length > 100) return 'too_long';
	const result = parse(value);
	return 'problem' in result ? result.problem : null;
}

/** The unknown or invalid placeholder for the message ("{JAHR}"), if the problem has one. */
export function formatProblemToken(template: string): string | null {
	const result = parse(template.trim());
	return 'problem' in result && result.token !== undefined ? `{${result.token}}` : null;
}

/** When the counter starts again: the backend derives this from the format (month beats year). */
export function formatScope(template: string): CounterScope {
	const result = parse(template.trim());
	if ('problem' in result) return 'continuous';
	const tokens = result.parts.map((p) => ('token' in p ? p.token : null));
	if (tokens.includes('MM')) return 'per_month';
	if (tokens.includes('YYYY') || tokens.includes('YY')) return 'per_year';
	return 'continuous';
}

/** Example number like the backend's `next_number_preview`; null when a value is unknown here (customer, project, missing abbreviation) or the format is invalid. */
export function previewNumber(template: string, opts: { counter: number; date?: Date; abbreviation?: string | null }): string | null {
	const result = parse(template.trim());
	if ('problem' in result) return null;
	const date = opts.date ?? new Date();
	let out = '';
	for (const p of result.parts) {
		if ('literal' in p) out += p.literal;
		else if ('counter' in p) out += String(opts.counter).padStart(p.counter, '0');
		else if (p.token === 'YYYY') out += String(date.getFullYear()).padStart(4, '0');
		else if (p.token === 'YY') out += String(date.getFullYear() % 100).padStart(2, '0');
		else if (p.token === 'MM') out += String(date.getMonth() + 1).padStart(2, '0');
		else if (p.token === 'ABBR' && opts.abbreviation) out += opts.abbreviation;
		else return null;
	}
	return out;
}

const UMLAUTS: Record<string, string> = { ä: 'ae', ö: 'oe', ü: 'ue', ß: 'ss' };

/** Technical code (`^[a-z][a-z0-9_]{0,39}$`) from the visible name; the user never types it. Free of `taken`. */
export function codeFromName(name: string, taken: readonly string[]): string {
	let base = name
		.toLowerCase()
		.replace(/[äöüß]/g, (c) => UMLAUTS[c])
		.normalize('NFKD')
		.replace(/[^a-z0-9]+/g, '_')
		.replace(/^_+|_+$/g, '');
	if (!base) base = 'serie';
	if (!/^[a-z]/.test(base)) base = `s_${base}`;
	base = base.slice(0, 34).replace(/_+$/, '');
	if (!taken.includes(base)) return base;
	for (let n = 2; ; n++) if (!taken.includes(`${base}_${n}`)) return `${base}_${n}`;
}

interface StandardEntry {
	kind: DocumentKind;
	code: string;
	typeName: string;
	seriesName: string;
	prefix: string;
}

/** Standard set for a fresh tenant: one type per kind, each with its own yearly series (AN-2026-0001). */
export const STANDARD_SET: readonly StandardEntry[] = [
	{ kind: 'quote', code: 'angebot', typeName: 'Angebot', seriesName: 'Angebote', prefix: 'AN' },
	{ kind: 'order_confirmation', code: 'auftrag', typeName: 'Auftrag', seriesName: 'Aufträge', prefix: 'AB' },
	{ kind: 'delivery_note', code: 'lieferschein', typeName: 'Lieferschein', seriesName: 'Lieferscheine', prefix: 'LS' },
	{ kind: 'invoice', code: 'rechnung', typeName: 'Rechnung', seriesName: 'Rechnungen', prefix: 'RE' },
	{ kind: 'credit_note', code: 'gutschrift', typeName: 'Gutschrift', seriesName: 'Gutschriften', prefix: 'GS' }
];

/** Kinds without an active type (documents of that kind cannot be written yet). */
export function missingKinds(types: readonly InvoiceDocumentType[]): DocumentKind[] {
	return ALL_KINDS.filter((kind) => !types.some((t) => t.kind === kind && t.active));
}

export interface SetupStep {
	kind: DocumentKind;
	series: InvoiceSeriesInput & { code: string };
	/** A series with the standard code exists already (e.g. after an interrupted setup): it is used instead of a new one. */
	existingSeriesId: string | null;
	type: InvoiceDocumentTypeInput;
}

/** What the "standard set" button creates: only kinds without an active type; existing codes are kept free. */
export function setupPlan(types: readonly InvoiceDocumentType[], series: readonly InvoiceSeries[]): SetupStep[] {
	const missing = missingKinds(types);
	const typeCodes = types.map((t) => t.code);
	return STANDARD_SET.filter((entry) => missing.includes(entry.kind)).map((entry) => {
		const existing = series.find((s) => s.code === entry.code);
		const typeCode = codeFromName(entry.code, typeCodes);
		typeCodes.push(typeCode);
		return {
			kind: entry.kind,
			series: { code: entry.code, name: entry.seriesName, number_format: `${entry.prefix}-{YYYY}-{N:4}`, active: true },
			existingSeriesId: existing?.id ?? null,
			type: { code: typeCode, name: entry.typeName, kind: entry.kind, active: true }
		};
	});
}

export interface SetupApi {
	createSeries(tenant: string, input: InvoiceSeriesInput): Promise<InvoiceSeries>;
	createType(tenant: string, input: InvoiceDocumentTypeInput): Promise<InvoiceDocumentType>;
}

/**
 * Applies the plan step by step (series, then the type pointing at it). An error stops the run; the plan is recomputed from the
 * server state on the next try, so nothing is created twice.
 */
export async function applySetup(tenant: string, plan: readonly SetupStep[], api: SetupApi): Promise<number> {
	let created = 0;
	for (const step of plan) {
		const seriesId = step.existingSeriesId ?? (await api.createSeries(tenant, step.series)).id;
		await api.createType(tenant, { ...step.type, default_series_id: seriesId });
		created++;
	}
	return created;
}
