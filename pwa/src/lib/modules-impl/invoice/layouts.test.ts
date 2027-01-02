import { describe, expect, it } from 'vitest';
import { ApiError, type InvoiceLayout } from '#lib/api/client';
import { de } from '#lib/i18n/de';
import { invoiceManifest } from './manifest';
import { fontKey, layoutChanges, layoutProblem, logoProblem, warningTexts } from './layouts';

// Card AD085754. Synthetic data.
const SHA = 'a'.repeat(64);
const layout = (params: Record<string, unknown> = {}, extra: Partial<InvoiceLayout> = {}): InvoiceLayout =>
	({
		id: 'l1', name: 'Hausbogen', is_default: false, version: 1, version_id: 'v1', created_at: '', updated_at: '', version_created_at: '',
		params: {
			schema: 2, document_kind: 'invoice', hidden: [], logo_place: true, logo_sha256: null, warnings: [],
			fonts: [{ area: 'letterhead', name: 'Beispiel-300', substitute: 'Nunito Sans', sha256: null, label: null }, { area: 'document', name: 'Beispiel-300', substitute: 'Roboto', sha256: SHA, label: 'Eigene' }],
			...params
		},
		...extra
	}) as InvoiceLayout;
const problem = (status: number, code: string, field?: string, fieldCode?: string) => new ApiError(status, code, code, undefined, field ? [{ field, code: fieldCode! }] : []);

describe('layout page', () => {
	it('sends only what was changed', () => {
		const l = layout();
		expect(layoutChanges(l, { name: ' Hausbogen ', logo: undefined, fonts: {} })).toEqual({});
		expect(layoutChanges(l, { name: 'Hausbogen', logo: null, fonts: {} }), 'nothing to take out').toEqual({});
		expect(layoutChanges(layout({ logo_sha256: SHA }), { name: 'Neu', logo: null, fonts: { [fontKey('letterhead', 'Beispiel-300')]: SHA, [fontKey('document', 'Beispiel-300')]: SHA } })).toEqual({
			name: 'Neu', logo_sha256: null, fonts: [{ area: 'letterhead', name: 'Beispiel-300', sha256: SHA }]
		});
		expect(layoutChanges(l, { name: 'Hausbogen', logo: SHA, fonts: { [fontKey('document', 'Beispiel-300')]: '' } })).toEqual({ logo_sha256: SHA, fonts: [{ area: 'document', name: 'Beispiel-300', sha256: null }] });
	});

	it('checks a picture before it is sent', () => {
		expect(logoProblem({ type: 'image/png', size: 10 })).toBeNull();
		for (const type of ['image/svg+xml', 'application/pdf', 'image/jpeg']) expect(logoProblem({ type, size: 10 })).toBeNull();
		expect(logoProblem({ type: '', name: 'Logo.SVG', size: 10 })).toBeNull();
		for (const file of [{ type: 'image/webp', name: 'logo.png' }, { type: '', name: 'logo' }]) expect(logoProblem({ ...file, size: 10 })).toBe('invoice.layouts.problem.logoType');
		expect(logoProblem({ type: 'image/svg+xml', size: 2 * 1024 * 1024 + 1 })).toBe('invoice.layouts.problem.logoSize');
		expect(logoProblem({ type: 'image/jpeg', size: 4 * 1024 * 1024 + 1 })).toBe('invoice.layouts.problem.logoSize');
	});

	it('has a plain sentence for every refusal of the server', () => {
		const text = (e: unknown) => layoutProblem(e, (key) => (de as Record<string, string>)[key] ?? (invoiceManifest.messages!.de as Record<string, string>)[key] ?? key);
		const cases: [string, string[]][] = [
			['file', ['not_a_layout', 'newer_version', 'damaged', 'no_table', 'too_complex', 'too_many_pictures', 'picture_too_large', 'picture_damaged']],
			['font', ['invalid', 'web_font', 'font_collection', 'embedding_forbidden', 'too_many']],
			['logo', ['type_mismatch', 'invalid', 'dimensions', 'cmyk', 'text', 'picture', 'effects', 'unsupported', 'script', 'external', 'entities', 'size', 'too_complex', 'pages', 'encrypted', 'attachment', 'form']]
		];
		for (const [field, codes] of cases) {
			for (const code of codes) {
				const shown = text(problem(422, 'validation_failed', field, code));
				expect(shown, `${field}:${code}`).not.toMatch(/invoice\.|validation|_/);
				expect(shown.length).toBeGreaterThan(15);
			}
		}
		expect(text(problem(413, 'payload_too_large', undefined))).not.toContain('invoice.');
		for (const code of ['type_mismatch', 'invalid', 'cmyk']) expect(text(problem(422, 'validation_failed', 'logo', code)), 'says what is allowed').toMatch(/PNG oder JPEG/);
	});

	it('names what the file does not bring in one line per matter', () => {
		const l = layout({ warnings: [{ code: 'unknown_placeholder', detail: 'custom.a' }, { code: 'unknown_placeholder', detail: 'custom.b' }, { code: 'missing_total', detail: null }] });
		const texts = warningTexts(l);
		expect(texts).toEqual([
			{ key: 'invoice.layouts.warning.unknown_placeholder', values: { names: 'custom.a, custom.b' } },
			{ key: 'invoice.layouts.warning.missing_total', values: {} }
		]);
		for (const { key } of texts) for (const catalogue of [invoiceManifest.messages!.de, invoiceManifest.messages!.en] as Record<string, string>[]) expect(catalogue[key], key).toBeTruthy();
	});
});
