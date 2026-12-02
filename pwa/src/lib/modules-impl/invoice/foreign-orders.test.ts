import { describe, expect, it } from 'vitest';
import { dueText, isOpen, moveRule, movableTargets, normalizeCost } from './foreign-orders';

describe('moveRule (same rules as the backend)', () => {
	it('forward is free, also skipping columns', () => {
		expect(moveRule('requested', 'ordered')).toBe('free');
		expect(moveRule('requested', 'delivered')).toBe('free');
		expect(moveRule('in_progress', 'checked')).toBe('free');
	});
	it('backward and cancelling need a note', () => {
		expect(moveRule('in_progress', 'ordered')).toBe('note');
		expect(moveRule('checked', 'requested')).toBe('note');
		expect(moveRule('ordered', 'cancelled')).toBe('note');
	});
	it('out of cancelled only back to requested, with a note', () => {
		expect(moveRule('cancelled', 'requested')).toBe('note');
		expect(moveRule('cancelled', 'ordered')).toBe('invalid');
	});
	it('the same status is no move; targets exclude same and invalid', () => {
		expect(moveRule('ordered', 'ordered')).toBe('same');
		expect(movableTargets('cancelled')).toEqual(['requested']);
		expect(movableTargets('ordered')).not.toContain('ordered');
		expect(movableTargets('ordered')).toContain('cancelled');
	});
});

describe('dueText', () => {
	it('names the state in words, not only by colour', () => {
		expect(dueText({ due_light: 'none', days_left: null })).toBeNull();
		expect(dueText({ due_light: 'missing', days_left: null })?.key).toBe('invoice.fo.due.missing');
		expect(dueText({ due_light: 'red', days_left: -2 })).toEqual({ key: 'invoice.fo.due.overdue', params: { days: 2 } });
		expect(dueText({ due_light: 'yellow', days_left: 0 })?.key).toBe('invoice.fo.due.today');
		expect(dueText({ due_light: 'green', days_left: 10 })).toEqual({ key: 'invoice.fo.due.in', params: { days: 10 } });
	});
});

describe('helpers', () => {
	it('open means still with the supplier', () => {
		expect(isOpen('in_progress')).toBe(true);
		expect(isOpen('delivered')).toBe(false);
		expect(isOpen('cancelled')).toBe(false);
	});
	it('normalizeCost takes German decimals with at most two places', () => {
		expect(normalizeCost('12,5')).toBe('12.5');
		expect(normalizeCost(' 99.90 ')).toBe('99.90');
		expect(normalizeCost('1.234')).toBeNull();
		expect(normalizeCost('-1')).toBeNull();
		expect(normalizeCost('abc')).toBeNull();
	});
});
