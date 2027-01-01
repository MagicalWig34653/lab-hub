import type { ManagedUser } from '#lib/api/client';
import type { Locale, MessageKey } from '#lib/i18n/index.svelte';

// Card 093FA4B6: how the list of accounts says in words what the server answers.

type Text = (key: MessageKey, params?: Record<string, string | number>) => string;

const ACTIVE_MS = 5 * 60_000;
const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();

/** "active just now", "last active yesterday", else the date. */
export function lastSeen(value: string | undefined, now: Date, locale: Locale, text: Text, active = true): string {
	const date = value ? new Date(value) : null;
	if (!date || Number.isNaN(date.getTime())) return text('users.neverSeen');
	if (active && now.getTime() - date.getTime() < ACTIVE_MS) return text('users.seenNow');
	const days = Math.round((startOfDay(now) - startOfDay(date)) / 86_400_000);
	if (days <= 0) return text('users.seenToday');
	if (days === 1) return text('users.seenYesterday');
	return text('users.seenOn', { date: new Intl.DateTimeFormat(locale, { dateStyle: 'medium' }).format(date) });
}

export function companyCount(count: number, text: Text): string {
	return count === 0 ? text('users.noCompany') : count === 1 ? text('users.oneCompany') : text('users.companies', { count });
}

/** The state of an account, the most important fact first. */
export function stateText(user: ManagedUser, now: Date, locale: Locale, text: Text): string {
	if (user.state === 'disabled') return text('users.blocked');
	if (user.state === 'pending') return text(user.link_expires_at ? 'users.linkOpen' : 'users.linkExpired');
	// Signed out a moment ago is not active: then the last activity says only the day.
	const seen = user.signed_in ? lastSeen(user.last_seen_at, now, locale, text) : user.last_seen_at ? text('users.signedOut', { seen: lastSeen(user.last_seen_at, now, locale, text, false) }) : text('users.neverSeen');
	return user.is_operator ? text('users.operatorState', { seen }) : seen;
}
