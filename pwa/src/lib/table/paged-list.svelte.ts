/** One load of a sorted and filtered table, as every list route answers it. */
export interface TablePage<T> {
	items: T[];
	total: number;
	has_more: boolean;
	next_offset?: number;
	facets?: Record<string, { value: string; label: string; count: number }[]>;
}

export const PAGE_SIZE = 50;

/**
 * The entries of one table: the first load with the counts per filter value, then further loads appended. A change of the query
 * starts over; answers of an older query are dropped. The rows on screen stay while the new ones load.
 */
export class PagedList<T extends { id: string }> {
	items = $state<T[] | null>(null);
	total = $state(0);
	facets = $state<NonNullable<TablePage<T>['facets']>>({});
	loading = $state(false);
	failed = $state<unknown>(null);
	moreBusy = $state(false);
	moreFailed = $state(false);
	next = $state<number | null>(null);
	/** The query the rows on screen belong to. */
	shown = $state('');
	#run = 0;

	constructor(private readonly fetchPage: (query: URLSearchParams) => Promise<TablePage<T>>) {}

	#query(query: string, offset: number, facets: boolean): URLSearchParams {
		const params = new URLSearchParams(query);
		params.set('limit', String(PAGE_SIZE));
		params.set('offset', String(offset));
		if (facets) params.set('facets', 'true');
		return params;
	}

	async load(query: string): Promise<void> {
		const run = ++this.#run;
		this.loading = true;
		this.moreBusy = false;
		this.moreFailed = false;
		try {
			const page = await this.fetchPage(this.#query(query, 0, true));
			if (run !== this.#run) return;
			this.items = page.items;
			this.total = page.total;
			this.facets = page.facets ?? {};
			this.next = page.has_more ? (page.next_offset ?? null) : null;
			this.shown = query;
			this.failed = null;
		} catch (error) {
			if (run === this.#run) this.failed = error;
		} finally {
			if (run === this.#run) this.loading = false;
		}
	}

	async more(): Promise<void> {
		if (this.next === null || this.moreBusy) return;
		const run = this.#run;
		this.moreBusy = true;
		this.moreFailed = false;
		try {
			const page = await this.fetchPage(this.#query(this.shown, this.next, false));
			if (run !== this.#run) return;
			// An entry added meanwhile shifts the rest by one; never show one twice.
			const known = new Set(this.items?.map((item) => item.id));
			this.items = [...(this.items ?? []), ...page.items.filter((item) => !known.has(item.id))];
			this.total = page.total;
			this.next = page.has_more ? (page.next_offset ?? null) : null;
		} catch {
			if (run === this.#run) this.moreFailed = true;
		} finally {
			if (run === this.#run) this.moreBusy = false;
		}
	}
}
