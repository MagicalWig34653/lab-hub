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
export function bulkOutcome(r: DmsBulkResult): {
	updated: number;
	total: number;
	skipped: string[];
	details: { id: string; status: string }[];
} {
	const rest = r.results.filter((x) => x.status !== 'updated');
	return {
		updated: r.updated,
		total: r.results.length,
		skipped: rest.map((x) => x.id),
		details: rest.map((x) => ({ id: x.id, status: x.status }))
	};
}

/** Names the first skipped documents with the reason, e.g. „Rechnung B“ (inzwischen geändert); the others are only counted. */
export function skippedSummary(
	details: { id: string; status: string }[],
	titleOf: (id: string) => string,
	reasonOf: (status: string) => string,
	moreText: (count: number) => string
): string {
	const names = details
		.slice(0, NAMED_SKIPPED)
		.map((d) => `„${titleOf(d.id) || d.id}“ (${reasonOf(d.status)})`)
		.join(', ');
	const more = details.length - NAMED_SKIPPED;
	return more > 0 ? `${names} ${moreText(more)}` : names;
}

const NAMED_SKIPPED = 5;

/** Documents of one bulk request. The API accepts 200; smaller blocks let the progress move and keep each request short. */
export const BULK_BLOCK = 100;

/**
 * Sends a selection of any size block by block and adds the results up. A failed block ends the run: `error` is set, `rest` holds the
 * documents that were not processed (they stay selected). Nothing is sent twice, because each block carries the known revisions.
 */
export async function runInBlocks<T extends { id: string }>(
	targets: T[],
	send: (block: T[]) => Promise<DmsBulkResult>,
	progress: (done: number) => void,
	/** Asked before each further block; true ends the run without an error. */
	stopped: () => boolean = () => false,
	size = BULK_BLOCK
): Promise<{ result: DmsBulkResult; rest: T[]; error: unknown }> {
	const result: DmsBulkResult = { results: [], updated: 0 };
	for (let start = 0; start < targets.length; start += size) {
		if (start > 0 && stopped()) return { result, rest: targets.slice(start), error: null };
		try {
			const part = await send(targets.slice(start, start + size));
			result.results.push(...part.results);
			result.updated += part.updated;
		} catch (error) {
			return { result, rest: targets.slice(start), error };
		}
		progress(Math.min(start + size, targets.length));
	}
	return { result, rest: [], error: null };
}
