/** Card 62A39513: folders and the list of all documents as the backend answers them, small enough for invented data. */
import { randomUUID } from 'node:crypto';

export interface MockFolder {
	id: string;
	name: string;
	parent_id: string | null;
	created_at: string;
	updated_at: string;
}

export interface ListEntry {
	id: string;
	title: string;
	rev: number;
	status: string;
	received_at: string;
	kind_id: string | null;
	kind: string | null;
	kind_label: string | null;
	folder_id: string | null;
	folder: string;
	source: string;
	asn: number | null;
	tag_ids: string[];
	has_thumbnail: boolean;
	open_suggestions: number;
	duplicate: boolean;
	overdue: boolean;
	kind_uncertain: boolean;
	detected_kind: string | null;
	kind_conflict: boolean;
	date: string | null;
	amount: string | null;
	currency: string | null;
	due_date: string | null;
	reference: string | null;
	correspondent_id: string | null;
	correspondent: string | null;
	text: string;
	trashed: boolean;
}

const STATES: Record<string, (e: ListEntry) => boolean> = {
	inbox: (e) => !e.folder_id,
	review: (e) => e.open_suggestions > 0,
	duplicate: (e) => e.duplicate,
	overdue: (e) => e.overdue,
	unreadable: (e) => e.status === 'quarantine',
	kind_conflict: (e) => e.kind_conflict
};

/** The folder and everything below it. */
export function subtree(folders: MockFolder[], id: string): Set<string> {
	const out = new Set([id]);
	for (let size = 0; size !== out.size; ) {
		size = out.size;
		for (const f of folders) if (f.parent_id && out.has(f.parent_id)) out.add(f.id);
	}
	return out;
}

export function folderTree(folders: MockFolder[], docs: { folder_id?: string | null; trashed_at: string | null }[]) {
	const live = docs.filter((d) => !d.trashed_at);
	return {
		items: folders.map(({ parent_id, ...folder }) => {
			const below = subtree(folders, folder.id);
			return {
				...folder,
				...(parent_id ? { parent_id } : {}),
				documents: live.filter((d) => d.folder_id === folder.id).length,
				documents_total: live.filter((d) => d.folder_id && below.has(d.folder_id)).length
			};
		}),
		inbox: live.filter((d) => !d.folder_id).length
	};
}

export function newFolder(name: string, parent: string | null): MockFolder {
	const now = new Date().toISOString();
	return { id: randomUUID(), name, parent_id: parent, created_at: now, updated_at: now };
}

/** Does the entry match the filter values (keys of the page address)? */
export function matches(e: ListEntry, f: Record<string, string>, folders: MockFolder[], today: string, except = ''): boolean {
	const list = (key: string) => (f[key] ?? '').split(',').filter(Boolean);
	if (e.trashed !== (f.trash === '1')) return false;
	if (f.q && !f.q.toLowerCase().split(/\s+/).every((t) => `${e.title} ${e.text} ${e.correspondent ?? ''}`.toLowerCase().includes(t))) return false;
	if (f.folder === 'inbox' && e.folder_id) return false;
	if (f.folder && f.folder !== 'inbox') {
		const below = f.subfolders === 'false' ? new Set([f.folder]) : subtree(folders, f.folder);
		if (!e.folder_id || !below.has(e.folder_id)) return false;
	}
	const types = list('type');
	const kinds = list('kind');
	if (except !== 'kind' && (types.length || kinds.length) && !types.includes(e.kind_id ?? '') && !kinds.includes(e.kind ?? '')) return false;
	if (except !== 'correspondent' && list('corr').length && !list('corr').includes(e.correspondent_id ?? '')) return false;
	const tags = list('tags');
	if (except !== 'tag' && tags.length && !(f.tagmode === 'any' ? tags.some((t) => e.tag_ids.includes(t)) : tags.every((t) => e.tag_ids.includes(t)))) return false;
	if (except !== 'source' && list('source').length && !list('source').includes(e.source)) return false;
	const states = [...list('state'), ...(f.open === '1' ? ['review'] : [])];
	if (except !== 'state' && states.length && !states.some((s) => STATES[s]?.(e))) return false;
	if (except !== 'year' && ((f.from && (!e.date || e.date < f.from)) || (f.to && (!e.date || e.date > f.to)))) return false;
	if (except !== 'amount' && ((f.min && (!e.amount || Number(e.amount) < Number(f.min))) || (f.max && (!e.amount || Number(e.amount) > Number(f.max))))) return false;
	if (except !== 'currency' && f.cur && e.currency !== f.cur.toUpperCase()) return false;
	if (except !== 'due' && f.due) {
		if (f.due === 'none') return !e.due_date;
		if (!e.due_date) return false;
		const limit = new Date(`${today}T00:00:00Z`);
		limit.setUTCDate(limit.getUTCDate() + (f.due === 'week' ? 6 : f.due === 'month' ? 30 : 0));
		const end = limit.toISOString().slice(0, 10);
		if (f.due === 'overdue' ? e.due_date >= today : e.due_date > end) return false;
		if ((f.due === 'week' || f.due === 'month') && e.due_date < today) return false;
	}
	return true;
}

function sums(entries: ListEntry[]) {
	const by = new Map<string | null, { cents: number; count: number }>();
	for (const e of entries) {
		if (e.amount === null) continue;
		const found = by.get(e.currency) ?? { cents: 0, count: 0 };
		found.cents += Math.round(Number(e.amount) * 100);
		found.count += 1;
		by.set(e.currency, found);
	}
	return [...by].sort(([a], [b]) => (a ?? '~').localeCompare(b ?? '~')).map(([currency, s]) => ({ currency, sum: (s.cents / 100).toFixed(2), count: s.count }));
}

function counted(entries: ListEntry[], values: (e: ListEntry) => [string, string][]) {
	const out = new Map<string, { value: string; label: string; count: number }>();
	for (const entry of entries)
		for (const [value, label] of values(entry)) {
			const found = out.get(value) ?? { value, label, count: 0 };
			found.count += 1;
			out.set(value, found);
		}
	return [...out.values()].sort((a, b) => a.label.localeCompare(b.label, 'de'));
}

const SORTS: Record<string, (e: ListEntry) => string | number | null> = {
	title: (e) => e.title.toLowerCase(),
	sender: (e) => e.correspondent?.toLowerCase() ?? null,
	date: (e) => e.date,
	received: (e) => e.received_at,
	amount: (e) => (e.amount === null ? null : Number(e.amount)),
	due: (e) => e.due_date,
	folder: (e) => e.folder.toLowerCase() || null,
	kind: (e) => e.kind_label?.toLowerCase() ?? null,
	source: (e) => e.source,
	asn: (e) => e.asn,
	reference: (e) => e.reference?.toLowerCase() ?? null,
	relevance: (e) => e.received_at
};

/** All hits in the order of the list; `automatic` is the stored filter of the open automatic folder. */
export function hits(entries: ListEntry[], query: URLSearchParams, folders: MockFolder[], automatic: ((e: ListEntry) => boolean) | null) {
	const values = Object.fromEntries(query);
	const today = query.get('today') || new Date().toISOString().slice(0, 10);
	const key = query.get('sort') ?? 'date';
	const desc = query.get('sort') ? query.get('order') === 'desc' : true;
	const value = SORTS[key] ?? SORTS.date;
	const scope = entries.filter((e) => automatic?.(e) ?? true);
	const found = scope
		.filter((e) => matches(e, values, folders, today))
		.sort((a, b) => {
			const [x, y] = [value(a), value(b)];
			if (x === null || y === null) return x === y ? 0 : x === null ? 1 : -1;
			const order = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), 'de');
			return (desc ? -order : order) || b.received_at.localeCompare(a.received_at);
		});
	return { found, scope, values, today, key, desc };
}

export function tableAnswer(
	entries: ListEntry[],
	query: URLSearchParams,
	folders: MockFolder[],
	automatic: ((e: ListEntry) => boolean) | null,
	tagName: (id: string) => string,
	snippet: (text: string, words: string[]) => string | null
) {
	const { found, scope, values, today, key, desc } = hits(entries, query, folders, automatic);
	const offset = Number(query.get('offset') ?? 0);
	const limit = Number(query.get('limit') ?? 200);
	const more = offset + limit < found.length;
	const base = (except: string) => scope.filter((e) => matches(e, values, folders, today, except));
	const out: Record<string, unknown> = {
		items: found.slice(offset, offset + limit).map((e) => {
			const { kind_label, folder, text, trashed, kind_conflict, ...item } = e;
			void [kind_label, folder, trashed, kind_conflict];
			return { ...item, ...(values.q ? { snippet: snippet(text, values.q.toLowerCase().split(/\s+/).filter(Boolean)) } : {}) };
		}),
		total: found.length,
		all: scope.filter((e) => matches(e, { trash: values.trash, folder: values.folder, subfolders: values.subfolders }, folders, today)).length,
		has_more: more,
		...(more ? { next_offset: offset + limit } : {}),
		sums: sums(found)
	};
	if ((key === 'date' || key === 'received') && query.get('groups') !== 'false') {
		const months = new Map<string | null, ListEntry[]>();
		for (const e of found) {
			const month = (key === 'date' ? e.date : e.received_at)?.slice(0, 7) ?? null;
			months.set(month, [...(months.get(month) ?? []), e]);
		}
		out.groups = [...months]
			.sort(([a], [b]) => (a === null ? 1 : b === null ? -1 : desc ? b.localeCompare(a) : a.localeCompare(b)))
			.map(([month, list]) => ({ key: month, count: list.length, sums: sums(list) }));
	}
	if (query.get('facets') === 'true') {
		out.facets = {
			kind: counted(base('kind'), (e) => (e.kind_id ? [[e.kind_id, e.kind_label ?? '']] : e.kind ? [[`kind:${e.kind}`, `kind:${e.kind}`]] : [])),
			correspondent: counted(base('correspondent'), (e) => (e.correspondent_id ? [[e.correspondent_id, e.correspondent ?? '']] : [])),
			source: counted(base('source'), (e) => [[e.source, e.source]]),
			year: counted(base('year'), (e) => (e.date ? [[e.date.slice(0, 4), e.date.slice(0, 4)]] : [])),
			currency: counted(base('currency'), (e) => (e.currency ? [[e.currency, e.currency]] : []))
		};
		out.tag_values = counted(base('tag'), (e) => e.tag_ids.map((id) => [id, tagName(id)]));
		out.state_values = counted(base('state'), (e) => Object.entries(STATES).filter(([, is]) => is(e)).map(([state]) => [state, state]));
	}
	return out;
}
