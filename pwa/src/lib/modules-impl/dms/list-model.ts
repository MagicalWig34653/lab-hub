import type { Changes, Params, Sort } from '#lib/table/list-state';

/** Card 62A39513, the list of all documents: what the address means to the server, and where each row stands. */

/** Documents of one request; the list loads the pages behind the rows on screen. */
export const PAGE = 200;

/** Filter names of the address that the server takes as they are; lists may repeat. `art` is the one field for ids and built-in kinds. */
export const FILTER_KEYS = ['q', 'corr', 'tags', 'tagmode', 'source', 'state', 'from', 'to', 'min', 'max', 'cur', 'due', 'folder', 'subfolders'] as const;
const VIEW_KEYS = ['auto', 'group'] as const;
const KIND_PREFIX = 'kind:';

function filterOf(params: Params): Record<string, string> {
	const out: Record<string, string> = {};
	for (const key of FILTER_KEYS) {
		const value = params.getAll(key).filter(Boolean).join(',');
		if (value) out[key] = value;
	}
	const art = params.getAll('art').filter(Boolean);
	const kinds = art.filter((a) => a.startsWith(KIND_PREFIX)).map((a) => a.slice(KIND_PREFIX.length));
	const types = art.filter((a) => !a.startsWith(KIND_PREFIX));
	if (kinds.length) out.kind = kinds.join(',');
	if (types.length) out.type = types.join(',');
	return out;
}

export function apiParams(params: Params, sort: Sort): URLSearchParams {
	const query = new URLSearchParams(filterOf(params));
	for (const key of VIEW_KEYS) {
		const value = params.get(key);
		if (value) query.set(key, value);
	}
	query.set('sort', sort.key);
	query.set('order', sort.desc ? 'desc' : 'asc');
	return query;
}

/** What an automatic folder stores. */
export const folderFilter = (params: Params): Record<string, string> => filterOf(params);

/** The way back: a stored filter as the address of the list, to change it there. */
export function addressOf(filter: Record<string, string>): URLSearchParams {
	const out = new URLSearchParams();
	for (const [key, value] of Object.entries(filter)) {
		if (key === 'kind' || key === 'type') for (const v of value.split(',')) out.append('art', key === 'kind' ? KIND_PREFIX + v : v);
		else if (['corr', 'tags', 'source', 'state'].includes(key)) for (const v of value.split(',')) out.append(key, v);
		else out.set(key, value);
	}
	return out;
}

/** Addresses of the former overview (links, bookmarks, dashboard); `null` when there is nothing to translate. */
export function legacyChanges(params: Params): Changes | null {
	const old = ['open', 'type', 'kind', 'conflict'].filter((k) => params.get(k));
	if (!old.length) return null;
	const out: Changes = Object.fromEntries(old.map((k) => [k, null]));
	const state = [...params.getAll('state')];
	if (params.get('open') === '1') state.push('review');
	if (params.get('conflict') === '1') state.push('kind_conflict');
	if (state.length) out.state = state;
	const art = [...params.getAll('art')];
	const type = params.get('type');
	if (type) art.push(...type.split(','));
	const kind = params.get('kind');
	if (kind) art.push(...kind.split(',').map((k) => KIND_PREFIX + k));
	if (art.length) out.art = art;
	return out;
}

export type Row = { kind: 'group'; index: number } | { kind: 'doc'; offset: number };

export interface Layout {
	/** All rows: documents and month lines. */
	count: number;
	at(row: number): Row;
	/** Row of the document at this offset. */
	rowOf(offset: number): number;
	/** Offset of the first document of a group. */
	start(group: number): number;
}

export function layout(total: number, groups: readonly { count: number }[] | null | undefined): Layout {
	if (!groups?.length) return { count: total, at: (row) => ({ kind: 'doc', offset: row }), rowOf: (offset) => offset, start: () => 0 };
	const offsets: number[] = [];
	const rows: number[] = [];
	let offset = 0;
	for (const [i, group] of groups.entries()) {
		offsets.push(offset);
		rows.push(offset + i);
		offset += group.count;
	}
	/** Index of the last entry not greater than `value`. */
	const last = (list: number[], value: number) => {
		let low = 0;
		let high = list.length - 1;
		while (low < high) {
			const middle = (low + high + 1) >> 1;
			if (list[middle] <= value) low = middle;
			else high = middle - 1;
		}
		return low;
	};
	return {
		count: offset + groups.length,
		at(row) {
			const i = last(rows, row);
			return rows[i] === row ? { kind: 'group', index: i } : { kind: 'doc', offset: row - i - 1 };
		},
		rowOf: (o) => o + last(offsets, o) + 1,
		start: (group) => offsets[group]
	};
}

/** First and end row to render for a list whose top is `scrolled` pixels above the screen. */
export function visibleRange(scrolled: number, height: number, rowHeight: number, count: number, overscan: number): [number, number] {
	const first = Math.floor(scrolled / rowHeight);
	// A list that starts far below the screen (a long upload panel above it) still renders its first rows.
	const end = Math.ceil(Math.max(0, scrolled + height) / rowHeight);
	return [Math.max(0, Math.min(count, first - overscan)), Math.max(0, Math.min(count, end + overscan))];
}

/** The pages (offset / PAGE) holding the documents of the rows `from`..`to`. */
export function pagesFor(rows: Layout, from: number, to: number): number[] {
	const out = new Set<number>();
	for (let i = from; i < to; i++) {
		const row = rows.at(i);
		if (row.kind === 'doc') out.add(Math.floor(row.offset / PAGE));
	}
	return [...out];
}
