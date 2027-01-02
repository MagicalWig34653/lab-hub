import { ApiError, type InvoiceImportedLayoutParams, type InvoiceLayout, type InvoiceLayoutPatch } from '#lib/api/client';
import { errorMessage, tx } from '#lib/i18n/index.svelte';

// Page "Rechnungslayout": what the form sends and how refusals and hints are worded.

export type FontUse = InvoiceImportedLayoutParams['fonts'][number];
export const LAYOUT_FILE = '.taxlayout';
export const MAX_LAYOUT_BYTES = 20_000_000;
export const MAX_LOGO_BYTES = 4 * 1024 * 1024;
export const MAX_SVG_BYTES = 2 * 1024 * 1024;
const LOGO_TYPES: Record<string, string> = { svg: 'image/svg+xml', pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg' };
export const LOGO_ACCEPT = '.svg,.pdf,.png,.jpg,.jpeg,image/svg+xml,application/pdf,image/png,image/jpeg';

/** What kind of logo a file is; some systems do not know SVG, then the ending tells. */
export const logoType = (file: { type: string; name?: string }): string | undefined =>
	Object.values(LOGO_TYPES).find((t) => t === file.type) ?? (file.type ? undefined : LOGO_TYPES[file.name?.split('.').pop()?.toLowerCase() ?? '']);

/** Parameters of an imported layout; `null` for a layout that was not made from a file (no logo place, no fonts, no export). */
export const importedParams = (l: InvoiceLayout): InvoiceImportedLayoutParams | null => (l.params.schema === 2 ? (l.params as InvoiceImportedLayoutParams) : null);

export const fontKey = (area: string, name: string) => `${area}:${name}`;

export interface LayoutForm {
	name: string;
	/** `undefined` unchanged, `null` taken out, otherwise the stored picture */
	logo: string | null | undefined;
	/** by `fontKey`; empty: the free substitute */
	fonts: Record<string, string>;
}

/** Only what was changed: logo and fonts make a new version on the server. */
export function layoutChanges(l: InvoiceLayout, form: LayoutForm): InvoiceLayoutPatch {
	const patch: InvoiceLayoutPatch = {};
	const params = importedParams(l);
	if (form.name.trim() !== l.name) patch.name = form.name.trim();
	if (params && form.logo !== undefined && form.logo !== params.logo_sha256) patch.logo_sha256 = form.logo;
	const fonts = (params?.fonts ?? []).flatMap((use) => {
		const chosen = form.fonts[fontKey(use.area, use.name)];
		return chosen === undefined || chosen === (use.sha256 ?? '') ? [] : [{ area: use.area, name: use.name, sha256: chosen || null }];
	});
	if (fonts.length > 0) patch.fonts = fonts;
	return patch;
}

/** Text key of what is wrong with a chosen picture, before it is sent. */
export function logoProblem(file: { type: string; size: number; name?: string }): string | null {
	const type = logoType(file);
	if (!type) return 'invoice.layouts.problem.logoType';
	return file.size > (type === 'image/svg+xml' ? MAX_SVG_BYTES : MAX_LOGO_BYTES) ? 'invoice.layouts.problem.logoSize' : null;
}

/** A refusal in plain words: what is wrong with the file and what helps. */
export function layoutProblem(e: unknown, text: (key: string) => string = tx): string {
	if (e instanceof ApiError) {
		if (e.code === 'payload_too_large') return text('invoice.layouts.problem.tooLarge');
		for (const { field, code } of e.fieldErrors) {
			const key = `invoice.layouts.problem.${field}.${code}`;
			if (text(key) !== key) return text(key);
		}
	}
	return errorMessage(e);
}

/** One line per matter; unknown places of the file are named together. */
export function warningTexts(l: InvoiceLayout): { key: string; values: Record<string, string> }[] {
	const byCode = new Map<string, string[]>();
	for (const w of importedParams(l)?.warnings ?? []) byCode.set(w.code, [...(byCode.get(w.code) ?? []), ...(w.detail ? [w.detail] : [])]);
	return [...byCode].map(([code, names]) => ({ key: `invoice.layouts.warning.${code}`, values: code === 'unknown_placeholder' ? { names: names.join(', ') } : ({} as Record<string, string>) }));
}
