// Card 841EB776: what a table shows (search, filters, sort order) lives in the address of the page, so it survives a reload,
// going back and sharing the link. Names in the address are the names of the API query.

export interface Option {
	value: string;
	label: string;
	count: number;
}

export type Category =
	/** `single`: ticking one value replaces the other (yes/no questions). */
	| { type: 'options'; key: string; label: string; options: Option[]; single?: boolean }
	/** A period: two dates plus the years that occur. */
	| { type: 'dates'; key: string; label: string; from: string; to: string; years: Option[]; presets?: { label: string; from: string; to: string }[] }
	| { type: 'amount'; key: string; label: string; min: string; max: string };

export interface SortChoice {
	key: string;
	label: string;
	/** First click sorts this way round (newest, largest first). */
	desc?: boolean;
}

export interface Sort {
	key: string;
	desc: boolean;
}

/** What is read from the address; the page's own parameters are read-only. */
export type Params = Pick<URLSearchParams, 'get' | 'getAll' | 'toString'>;

export type Changes = Record<string, string | string[] | null>;

export function withChanges(current: Params, changes: Changes): URLSearchParams {
	const next = new URLSearchParams(current.toString());
	for (const [key, value] of Object.entries(changes)) {
		next.delete(key);
		for (const one of Array.isArray(value) ? value : [value]) if (one) next.append(key, one);
	}
	return next;
}

export function sortOf(params: Params, fallback: Sort): Sort {
	const key = params.get('sort');
	return key ? { key, desc: params.get('order') === 'desc' } : fallback;
}

/** A second click on the same column turns the order round. */
export function nextSort(current: Sort, choice: SortChoice): Sort {
	return current.key === choice.key ? { key: choice.key, desc: !current.desc } : { key: choice.key, desc: choice.desc === true };
}

export const sortChanges = (sort: Sort): Changes => ({ sort: sort.key, order: sort.desc ? 'desc' : 'asc' });

/** The query for the server: the filter names of the address plus the effective sort order. */
export function apiQuery(params: Params, names: readonly string[], sort: Sort): URLSearchParams {
	const query = new URLSearchParams();
	for (const name of names) for (const value of params.getAll(name)) if (value) query.append(name, value);
	query.set('sort', sort.key);
	query.set('order', sort.desc ? 'desc' : 'asc');
	return query;
}

/** "1.234,50", "1234.5" or "1234" as the server takes it; `null` for anything else. */
export function plainAmount(text: string): string | null {
	const value = text.trim().replace(/\s/g, '').replace(/€/g, '');
	const plain = /^\d{1,3}(\.\d{3})+(,\d{1,2})?$/.test(value) ? value.replaceAll('.', '') : value;
	const amount = plain.replace(',', '.');
	return /^\d{1,12}(\.\d{1,2})?$/.test(amount) ? amount : null;
}

export interface Chip {
	id: string;
	text: string;
	/** Removes this filter. */
	clear: Changes;
}

export interface ChipTexts {
	from: (date: string) => string;
	to: (date: string) => string;
	range: (from: string, to: string) => string;
	date: (iso: string) => string;
	amountFrom: (amount: string) => string;
	amountTo: (amount: string) => string;
}

/** The set filters as removable chips. Each value gets its own chip. */
export function chips(params: Params, categories: readonly Category[], texts: ChipTexts): Chip[] {
	const out: Chip[] = [];
	for (const category of categories) {
		if (category.type === 'options') {
			const set = params.getAll(category.key);
			for (const value of set) {
				const label = category.options.find((o) => o.value === value)?.label ?? value;
				out.push({ id: `${category.key}=${value}`, text: `${category.label}: ${label}`, clear: { [category.key]: set.filter((v) => v !== value) } });
			}
		} else if (category.type === 'dates') {
			const from = params.get(category.from) ?? '';
			const to = params.get(category.to) ?? '';
			if (!from && !to) continue;
			const year = /^(\d{4})-01-01$/.exec(from)?.[1];
			const text =
				year && to === `${year}-12-31` ? year : from && to ? texts.range(texts.date(from), texts.date(to)) : from ? texts.from(texts.date(from)) : texts.to(texts.date(to));
			out.push({ id: category.key, text: `${category.label}: ${text}`, clear: { [category.from]: null, [category.to]: null } });
		} else {
			const min = params.get(category.min);
			const max = params.get(category.max);
			if (min) out.push({ id: category.min, text: texts.amountFrom(min), clear: { [category.min]: null } });
			if (max) out.push({ id: category.max, text: texts.amountTo(max), clear: { [category.max]: null } });
		}
	}
	return out;
}

/** Every address name the categories write. */
export const filterNames = (categories: readonly Category[]): string[] =>
	categories.flatMap((c) => (c.type === 'options' ? [c.key] : c.type === 'dates' ? [c.from, c.to] : [c.min, c.max]));

export const clearAll = (categories: readonly Category[]): Changes => Object.fromEntries(filterNames(categories).map((name) => [name, null]));

/** A set value that no loaded entry has any more stays in the list, so it can be unticked and its chip keeps its name. */
export function withSelected(options: Option[], selected: readonly string[], label: (value: string) => string): Option[] {
	return [...options, ...selected.filter((value) => !options.some((o) => o.value === value)).map((value) => ({ value, label: label(value), count: 0 }))];
}
