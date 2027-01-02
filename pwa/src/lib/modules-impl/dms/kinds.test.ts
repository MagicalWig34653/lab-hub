import { describe, expect, it } from 'vitest';
import { BUILTIN_PREFIX, builtInRow, kindGroups, ownKinds } from './kinds';

describe('one kind field (card C7552498)', () => {
	const rows = [
		{ id: 'a', name: 'Rechnung', code: 'invoice' },
		{ id: 'b', name: 'Nebenkosten' }
	];

	it('lists every kind once: a row named like a built-in kind stands in its place', () => {
		const { builtIn, own } = kindGroups(rows);
		expect(builtIn).toHaveLength(10);
		expect(builtIn[0]).toEqual({ value: 'a', label: 'Rechnung' });
		expect(builtIn.map((o) => o.value)).toContain(`${BUILTIN_PREFIX}contract`);
		expect(own).toEqual([{ value: 'b', label: 'Nebenkosten' }]);
	});

	it('keeps a second row of the same built-in kind as an own kind', () => {
		const twice = [...rows, { id: 'c', name: 'Ausgangsrechnung', code: 'invoice' }];
		expect(builtInRow(twice, 'invoice')?.id).toBe('a');
		expect(ownKinds(twice).map((r) => r.id)).toEqual(['b', 'c']);
	});
});
