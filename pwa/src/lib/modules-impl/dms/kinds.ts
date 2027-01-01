import type { DmsDocumentKind } from '#lib/api/client';
import { tx } from '#lib/i18n/index.svelte';
import { KIND_LABEL, KINDS } from './overview';

/**
 * Card C7552498: one field "Art" with built-in and own kinds. An own kind named like a built-in one (or carrying its code)
 * stands in its place, so every kind is listed once. Same names as `DMSKinds.builtIn` on the server.
 */
const NAMES: Record<DmsDocumentKind, string[]> = {
	invoice: ['rechnung', 'invoice'],
	credit_note: ['gutschrift', 'credit_note', 'credit note'],
	receipt: ['beleg', 'receipt', 'quittung'],
	contract: ['vertrag', 'contract'],
	letter: ['brief', 'letter'],
	bank_statement: ['kontoauszug', 'bank_statement', 'bank statement'],
	insurance: ['versicherung', 'insurance'],
	tax_notice: ['steuerbescheid', 'tax_notice', 'tax notice'],
	reminder: ['mahnung', 'reminder'],
	other: ['sonstiges', 'other']
};

export interface KindRow {
	id: string;
	name: string;
	code?: string;
}

/** Value of a built-in kind that has no row yet. */
export const BUILTIN_PREFIX = 'builtin:';

const standsFor = (row: KindRow, kind: DmsDocumentKind) => NAMES[kind].includes(row.name.toLowerCase()) || row.code === kind;

export function builtInRow(rows: readonly KindRow[], kind: DmsDocumentKind): KindRow | undefined {
	return rows.find((r) => NAMES[kind].includes(r.name.toLowerCase())) ?? rows.find((r) => r.code === kind);
}

/** The built-in kinds (a row standing for one replaces it) and the own kinds, for choosing the kind of a document. */
export function kindGroups(rows: readonly KindRow[]): { builtIn: { value: string; label: string }[]; own: { value: string; label: string }[] } {
	const builtIn = KINDS.map((kind) => {
		const row = builtInRow(rows, kind);
		return row ? { value: row.id, label: row.name } : { value: `${BUILTIN_PREFIX}${kind}`, label: tx(KIND_LABEL[kind]) };
	});
	const taken = new Set(builtIn.map((o) => o.value));
	return { builtIn, own: rows.filter((r) => !taken.has(r.id)).map((r) => ({ value: r.id, label: r.name })) };
}

/** Filter values: a built-in kind also finds the own kinds that count as it (`kind:invoice`), an own kind only itself. */
export function ownKinds(rows: readonly KindRow[]): KindRow[] {
	return rows.filter((r) => !KINDS.some((k) => standsFor(r, k) && builtInRow(rows, k)?.id === r.id));
}
