import type { DmsBulkChanges, DmsBulkResult, DmsSavedViewFilter } from '#lib/api/client';

/**
 * WP-PA5: saved views and bulk edit of the document overview. A view stores the overview's URL filters (the URL is the state),
 * so opening a view is a navigation to `?<filters>`; the backend accepts exactly these keys (contract `DmsSavedViewFilter`).
 */
export const VIEW_KEYS = ['q', 'type', 'corr', 'tags', 'from', 'to', 'trash', 'kind', 'min', 'max', 'cur', 'due', 'sort', 'order', 'open', 'source'] as const;

export function viewFilter(sp: URLSearchParams): DmsSavedViewFilter {
	const out: Record<string, string> = {};
	for (const key of VIEW_KEYS) {
		const value = sp.get(key);
		if (value) out[key] = value;
	}
	return out;
}

/** Stable query string (sorted keys) of a view. */
export function viewHref(filter: DmsSavedViewFilter): string {
	const entries = Object.entries(filter as Record<string, string>)
		.filter(([, v]) => v)
		.sort(([a], [b]) => a.localeCompare(b));
	return `?${new URLSearchParams(entries).toString()}`;
}

export const sameFilter = (a: DmsSavedViewFilter, b: DmsSavedViewFilter): boolean => viewHref(a) === viewHref(b);

/** Choice of the bulk bar: `keep` = do not change, `clear` = remove the value, otherwise the ID; empty tag = none. */
export interface BulkChoice {
	type: string;
	corr: string;
	addTag: string;
	removeTag: string;
}

export function bulkPayload(c: BulkChoice): DmsBulkChanges | null {
	const out: DmsBulkChanges = {};
	if (c.type !== 'keep') out.document_type_id = c.type === 'clear' ? null : c.type;
	if (c.corr !== 'keep') out.correspondent_id = c.corr === 'clear' ? null : c.corr;
	if (c.addTag) out.add_tag_ids = [c.addTag];
	if (c.removeTag) out.remove_tag_ids = [c.removeTag];
	return Object.keys(out).length ? out : null;
}

/** Counts of a bulk result; skipped documents (conflict, trashed, gone, invalid) stay selected. */
export function bulkOutcome(r: DmsBulkResult): { updated: number; total: number; skipped: string[] } {
	return { updated: r.updated, total: r.results.length, skipped: r.results.filter((x) => x.status !== 'updated').map((x) => x.id) };
}
