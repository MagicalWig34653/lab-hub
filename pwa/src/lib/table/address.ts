import { goto } from '$app/navigation';
import { page } from '$app/state';
import { withChanges, type Changes } from './list-state';

/** Writes search, filters and sort order into the address, without a new history entry per click. */
export function changeAddress(changes: Changes): void {
	const text = withChanges(page.url.searchParams, changes).toString();
	void goto(text ? `?${text}` : page.url.pathname, { replace: true, reset: false, state: page.state });
}
