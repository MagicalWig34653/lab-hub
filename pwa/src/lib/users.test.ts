import { describe, expect, it } from 'vitest';
import type { ManagedUser } from '#lib/api/client';
import { format } from '#lib/i18n/index.svelte';
import { de } from '#lib/i18n/de';
import { companyCount, lastSeen, stateText } from '#lib/users';

const text = (key: string, params?: Record<string, string | number>) => format((de as Record<string, string>)[key]!, params);
const now = new Date(2027, 0, 2, 0, 30);
const at = (...parts: [number, number, number, number, number]) => new Date(...parts).toISOString();
const user = (more: Partial<ManagedUser>): ManagedUser => ({
	id: 'u', display_name: 'Paula Muster', handle: 'paula', state: 'active', signed_in: true, is_operator: false, may_create_company: true, company_count: 1, created_at: at(2027, 0, 1, 8, 0), ...more
});

describe('accounts in words', () => {
	it('names the last activity by calendar day, not by hours', () => {
		expect(lastSeen(at(2027, 0, 2, 0, 28), now, 'de', text)).toBe('gerade aktiv');
		expect(lastSeen(at(2027, 0, 2, 0, 1), now, 'de', text)).toBe('zuletzt heute');
		expect(lastSeen(at(2027, 0, 1, 23, 50), now, 'de', text)).toBe('zuletzt gestern');
		expect(lastSeen(at(2026, 11, 24, 9, 0), now, 'de', text)).toBe('zuletzt am 24.12.2026');
		expect(lastSeen(undefined, now, 'de', text)).toBe('noch nie angemeldet');
	});

	it('puts a block and an open link before the last activity', () => {
		expect(stateText(user({ state: 'disabled', last_seen_at: at(2027, 0, 2, 0, 29), is_operator: true }), now, 'de', text)).toBe('Gesperrt');
		expect(stateText(user({ state: 'pending', link_expires_at: at(2027, 0, 7, 0, 0) }), now, 'de', text)).toBe('Link noch offen');
		expect(stateText(user({ state: 'pending' }), now, 'de', text)).toBe('Link abgelaufen');
		expect(stateText(user({ is_operator: true, last_seen_at: at(2027, 0, 2, 0, 29) }), now, 'de', text)).toBe('Betreiber, gerade aktiv');
	});

	it('never calls somebody active who is signed out', () => {
		const seconds = at(2027, 0, 2, 0, 29);
		expect(stateText(user({ signed_in: false, last_seen_at: seconds }), now, 'de', text)).toBe('abgemeldet, zuletzt heute');
		expect(stateText(user({ signed_in: false, last_seen_at: at(2027, 0, 1, 9, 0), is_operator: true }), now, 'de', text)).toBe('Betreiber, abgemeldet, zuletzt gestern');
		expect(stateText(user({ signed_in: false }), now, 'de', text)).toBe('noch nie angemeldet');
	});

	it('counts companies', () => {
		expect([0, 1, 3].map((n) => companyCount(n, text))).toEqual(['Keine Firma', '1 Firma', '3 Firmen']);
	});
});
