/** The sorted and filtered tables (card 841EB776) as the backend answers them, small enough for invented data. */
export interface MockTable<T> {
	entries: T[];
	/** Text the search field looks in. */
	text: (entry: T) => string;
	/** Per filter name: the entry's value; `param` differs where the count has another name than the query. */
	facets: { name: string; param?: string; value: (entry: T) => string; label?: (entry: T) => string }[];
	sorts: Record<string, (entry: T) => string | number>;
	defaultSort: [string, boolean];
	/** Further conditions that are no value list (period, amount, unpaid). */
	where?: (entry: T) => boolean;
}

export function tableAnswer<T, R>(table: MockTable<T>, query: URLSearchParams, item: (entry: T) => R) {
	const q = (query.get('q') ?? '').trim().toLowerCase();
	const base = table.entries.filter((e) => (!q || table.text(e).toLowerCase().includes(q)) && (table.where?.(e) ?? true));
	const matches = (entry: T, except?: string) =>
		table.facets.every((f) => {
			const set = query.getAll(f.param ?? f.name);
			return f.name === except || !set.length || set.includes(f.value(entry));
		});
	const [fallback, fallbackDesc] = table.defaultSort;
	const key = query.get('sort') ?? fallback;
	const desc = query.get('sort') ? query.get('order') === 'desc' : fallbackDesc;
	const value = table.sorts[key] ?? table.sorts[fallback];
	const found = base
		.filter((e) => matches(e))
		.sort((a, b) => {
			const [x, y] = [value(a), value(b)];
			const order = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), 'de');
			return desc ? -order : order;
		});
	const limit = Number(query.get('limit') ?? 1000);
	const offset = Number(query.get('offset') ?? 0);
	const facets = Object.fromEntries(
		table.facets.map((f) => {
			const counts = new Map<string, { value: string; label: string; count: number }>();
			for (const entry of base.filter((e) => matches(e, f.name))) {
				const v = f.value(entry);
				if (!v) continue;
				const found = counts.get(v) ?? { value: v, label: f.label?.(entry) ?? v, count: 0 };
				found.count += 1;
				counts.set(v, found);
			}
			return [f.name, [...counts.values()].sort((a, b) => a.label.localeCompare(b.label, 'de'))];
		})
	);
	const more = offset + limit < found.length;
	return {
		items: found.slice(offset, offset + limit).map(item),
		total: found.length,
		has_more: more,
		...(more ? { next_offset: offset + limit } : {}),
		...(query.get('facets') === 'true' ? { facets } : {})
	};
}
