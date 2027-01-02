import { describe, expect, it } from 'vitest';
import { apiQuery, chips, clearAll, nextSort, plainAmount, sortOf, withChanges, withSelected, type Category } from './list-state';

const categories: Category[] = [
	{ type: 'options', key: 'state', label: 'State', options: [{ value: 'open', label: 'Open', count: 2 }] },
	{ type: 'dates', key: 'period', label: 'Period', from: 'from', to: 'to', years: [] },
	{ type: 'amount', key: 'amount', label: 'Amount', min: 'min', max: 'max' }
];
const texts = { from: (d: string) => `from ${d}`, to: (d: string) => `to ${d}`, range: (a: string, b: string) => `${a}-${b}`, date: (d: string) => d, amountFrom: (a: string) => `>=${a}`, amountTo: (a: string) => `<=${a}` };

describe('list state in the address', () => {
	it('keeps repeated values and drops emptied names', () => {
		const next = withChanges(new URLSearchParams('state=open&q=x'), { state: ['open', 'draft'], q: null });
		expect(next.toString()).toBe('state=open&state=draft');
	});
	it('reads the order and turns it round on the same column', () => {
		expect(sortOf(new URLSearchParams(''), { key: 'date', desc: true })).toEqual({ key: 'date', desc: true });
		expect(sortOf(new URLSearchParams('sort=total&order=asc'), { key: 'date', desc: true })).toEqual({ key: 'total', desc: false });
		expect(nextSort({ key: 'date', desc: true }, { key: 'date', label: 'Date', desc: true })).toEqual({ key: 'date', desc: false });
		expect(nextSort({ key: 'date', desc: true }, { key: 'total', label: 'Total', desc: true })).toEqual({ key: 'total', desc: true });
	});
	it('asks the server only for known names', () => {
		const query = apiQuery(new URLSearchParams('state=open&unknown=1'), ['state'], { key: 'date', desc: false });
		expect(query.toString()).toBe('state=open&sort=date&order=asc');
	});
	it('shows one removable chip per value, and a whole year as the year', () => {
		const params = new URLSearchParams('state=open&from=2026-01-01&to=2026-12-31&min=5');
		expect(chips(params, categories, texts).map((c) => c.text)).toEqual(['State: Open', 'Period: 2026', '>=5']);
		expect(withChanges(params, clearAll(categories)).toString()).toBe('');
	});
	it('reads amounts as typed in either language', () => {
		expect([plainAmount('1.234,50 €'), plainAmount('1234.5'), plainAmount('abc'), plainAmount('1,234,5')]).toEqual(['1234.50', '1234.5', null, null]);
	});
	it('keeps a set value that no entry has any more', () => {
		expect(withSelected([], ['x'], (v) => `name ${v}`)).toEqual([{ value: 'x', label: 'name x', count: 0 }]);
	});
});
