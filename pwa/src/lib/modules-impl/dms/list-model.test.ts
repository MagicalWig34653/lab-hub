import { describe, expect, it } from 'vitest';
import { apiParams, folderFilter, layout, legacyChanges, pagesFor, PAGE, visibleRange, addressOf } from './list-model';

const p = (text: string) => new URLSearchParams(text);

describe('address to request', () => {
	it('joins repeated values and splits the one field "Art" into ids and built-in kinds', () => {
		const q = apiParams(p('art=kind:invoice&art=A1&corr=C1&corr=C2&q=strom&utm=1'), { key: 'date', desc: true });
		expect(Object.fromEntries(q)).toEqual({ q: 'strom', kind: 'invoice', type: 'A1', corr: 'C1,C2', sort: 'date', order: 'desc' });
	});

	it('stores an automatic folder with the filter keys only, never with position or day', () => {
		expect(folderFilter(p('art=kind:invoice&min=500&folder=F1&sort=title&auto=A&group=2026&today=2027-01-02'))).toEqual({ kind: 'invoice', min: '500', folder: 'F1' });
	});

	it('translates addresses of the former overview', () => {
		expect(legacyChanges(p('open=1&type=T1&kind=receipt&conflict=1'))).toEqual({ open: null, type: null, kind: null, conflict: null, state: ['review', 'kind_conflict'], art: ['T1', 'kind:receipt'] });
		expect(legacyChanges(p('q=a'))).toBeNull();
	});
});

describe('rows of the list', () => {
	const groups = [
		{ key: '2026-12', count: 2, sums: [] },
		{ key: null, count: 1, sums: [] }
	];

	it('puts a month line before each group and knows the place of every document', () => {
		const l = layout(3, groups);
		expect(l.count).toBe(5);
		expect([0, 1, 2, 3, 4].map((i) => l.at(i))).toEqual([
			{ kind: 'group', index: 0 },
			{ kind: 'doc', offset: 0 },
			{ kind: 'doc', offset: 1 },
			{ kind: 'group', index: 1 },
			{ kind: 'doc', offset: 2 }
		]);
		expect(l.rowOf(2)).toBe(4);
		expect(l.start(1)).toBe(2);
	});

	it('has one row per document without groups, also for 5,000', () => {
		const l = layout(5000, null);
		expect(l.count).toBe(5000);
		expect(l.at(4999)).toEqual({ kind: 'doc', offset: 4999 });
		expect(l.rowOf(4999)).toBe(4999);
	});

	it('renders only what is near the screen and asks for the pages behind it', () => {
		expect(visibleRange(0, 480, 48, 5000, 5)).toEqual([0, 15]);
		expect(visibleRange(48_000, 480, 48, 5000, 5)).toEqual([995, 1015]);
		expect(visibleRange(-300, 480, 48, 3, 5)).toEqual([0, 3]);
		expect(visibleRange(-1100, 720, 48, 4, 10)).toEqual([0, 4]); // below the screen

		expect(pagesFor(layout(5000, null), 995, 1015)).toEqual([4, 5]);
	});
});

describe('stored filter of an automatic folder', () => {
	it('comes back from the address unchanged, so it can be edited there', () => {
		const filter = { q: 'strom, gas', kind: 'invoice,credit_note', type: 'T1', corr: 'A,B', tags: 'X,Y', min: '5', folder: 'F' };
		expect(folderFilter(addressOf(filter))).toEqual(filter);
	});
});
