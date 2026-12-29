import { describe, expect, it, vi } from 'vitest';
import type { InvoiceDocumentType, InvoiceSeries } from '#lib/api/client';
import { applySetup, codeFromName, formatProblem, formatScope, missingKinds, previewNumber, setupPlan } from './masters';

const series = (over: Partial<InvoiceSeries>): InvoiceSeries => ({
	id: 'S1',
	code: 'angebot',
	name: 'Angebote',
	number_format: 'AN-{YYYY}-{N:4}',
	start_number: 1,
	counter_scope: 'per_year',
	active: true,
	in_use: false,
	numbers_issued: false,
	next_number: 1,
	next_number_preview: 'AN-2026-0001',
	created_at: '2026-12-01T00:00:00Z',
	updated_at: '2026-12-01T00:00:00Z',
	...over
});
const type = (over: Partial<InvoiceDocumentType>): InvoiceDocumentType => ({
	id: 'T1',
	code: 'angebot',
	name: 'Angebot',
	kind: 'quote',
	default_series_id: 'S1',
	active: true,
	created_at: '2026-12-01T00:00:00Z',
	updated_at: '2026-12-01T00:00:00Z',
	...over
});

describe('number format (same rules as InvoiceNumberFormat.parse in the backend)', () => {
	it('accepts the standard formats and finds the counter scope', () => {
		expect(formatProblem('AN-{YYYY}-{N:4}')).toBeNull();
		expect(formatScope('AN-{YYYY}-{N:4}')).toBe('per_year');
		expect(formatScope('RE{YY}{MM}-{N:3}')).toBe('per_month');
		expect(formatScope('K-{N}')).toBe('continuous');
		expect(formatProblem('{{x}}-{N}')).toBeNull();
	});

	it('names the problem with the backend field code', () => {
		expect(formatProblem('  ')).toBe('required');
		expect(formatProblem('AN-{YYYY}')).toBe('counter_count');
		expect(formatProblem('{N}-{N:2}')).toBe('counter_count');
		expect(formatProblem('AN-{JAHR}-{N}')).toBe('unknown_token');
		expect(formatProblem('AN-{N:0}')).toBe('invalid_digits');
		expect(formatProblem('AN-{N:13}')).toBe('invalid_digits');
		expect(formatProblem('AN-{N')).toBe('unbalanced_brace');
		expect(formatProblem('AN}-{N}')).toBe('unbalanced_brace');
		expect(formatProblem('A'.repeat(98) + '{N}')).toBe('too_long');
	});

	it('previews a number like the backend; values it cannot know give null', () => {
		const date = new Date(2026, 11, 3);
		expect(previewNumber('AN-{YYYY}-{N:4}', { counter: 7, date })).toBe('AN-2026-0007');
		expect(previewNumber('RE{YY}{MM}-{N:3}', { counter: 12, date })).toBe('RE2612-012');
		expect(previewNumber('{ABBR}-{N}', { counter: 1, date, abbreviation: 'LH' })).toBe('LH-1');
		expect(previewNumber('{ABBR}-{N}', { counter: 1, date })).toBeNull();
		expect(previewNumber('{CLIENT}-{N}', { counter: 1, date })).toBeNull();
		expect(previewNumber('{{x}}-{N}', { counter: 1, date })).toBe('{x}-1');
		expect(previewNumber('AN-{N', { counter: 1, date })).toBeNull();
	});
});

describe('code from the name (the user never types a technical code)', () => {
	it('builds a lowercase code the backend accepts and avoids taken ones', () => {
		expect(codeFromName('Rechnungen Ausland', [])).toBe('rechnungen_ausland');
		expect(codeFromName('Aufträge & Größe', [])).toBe('auftraege_groesse');
		expect(codeFromName('2026 Sonder', [])).toBe('s_2026_sonder');
		expect(codeFromName('!!!', [])).toBe('serie');
		expect(codeFromName('Angebot', ['angebot', 'angebot_2'])).toBe('angebot_3');
		expect(codeFromName('x'.repeat(60), [])).toMatch(/^[a-z][a-z0-9_]{0,39}$/);
	});
});

describe('standard set for a fresh tenant', () => {
	it('plans one series and one type per kind when nothing exists', () => {
		const plan = setupPlan([], []);
		expect(plan.map((p) => p.kind)).toEqual(['quote', 'order_confirmation', 'delivery_note', 'invoice', 'credit_note']);
		expect(plan[0]).toMatchObject({ series: { code: 'angebot', name: 'Angebote', number_format: 'AN-{YYYY}-{N:4}' }, type: { code: 'angebot', name: 'Angebot' } });
		expect(plan[4]).toMatchObject({ series: { number_format: 'GS-{YYYY}-{N:4}' }, type: { name: 'Gutschrift' } });
		for (const p of plan) expect(formatProblem(p.series.number_format)).toBeNull();
		expect(missingKinds([])).toHaveLength(5);
	});

	it('only adds what is missing and reuses an existing series with the standard code', () => {
		const plan = setupPlan([type({}), type({ id: 'T2', code: 'rechnung_alt', kind: 'invoice', active: false })], [series({}), series({ id: 'S5', code: 'rechnung' })]);
		expect(plan.map((p) => p.kind)).toEqual(['order_confirmation', 'delivery_note', 'invoice', 'credit_note']);
		const invoice = plan.find((p) => p.kind === 'invoice')!;
		expect(invoice.existingSeriesId).toBe('S5');
		// the inactive type keeps its code; the new one gets a free code
		expect(invoice.type.code).toBe('rechnung');
		expect(missingKinds([type({})])).toEqual(['order_confirmation', 'delivery_note', 'invoice', 'credit_note']);
	});

	it('applies the plan in order: series first, then the type pointing at it', async () => {
		const calls: string[] = [];
		const api = {
			createSeries: vi.fn(async (_t: string, input: { code: string }) => {
				calls.push(`series:${input.code}`);
				return series({ id: `S-${input.code}`, code: input.code });
			}),
			createType: vi.fn(async (_t: string, input: { code: string; default_series_id?: string | null }) => {
				calls.push(`type:${input.code}:${input.default_series_id}`);
				return type({ code: input.code });
			})
		};
		const plan = setupPlan([], [series({ id: 'S-old', code: 'angebot' })]).slice(0, 2);
		const created = await applySetup('T', plan, api);
		expect(calls).toEqual(['type:angebot:S-old', 'series:auftrag', 'type:auftrag:S-auftrag']);
		expect(created).toBe(2);
	});
});
