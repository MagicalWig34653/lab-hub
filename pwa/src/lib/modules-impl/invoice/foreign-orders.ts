import type { InvoiceForeignOrder, InvoiceForeignOrderStatus } from '#lib/api/client';

/** Kanban columns of the foreign orders (WP-FA1) in flow order; `cancelled` is the side path and no column. */
export const FLOW: readonly InvoiceForeignOrderStatus[] = ['requested', 'ordered', 'in_progress', 'delivered', 'checked'];
export const ALL_STATUSES: readonly InvoiceForeignOrderStatus[] = [...FLOW, 'cancelled'];

export type MoveRule = 'same' | 'free' | 'note' | 'invalid';

/**
 * Same rules as the backend (`InvoiceForeignOrders.move`), used only to ask for the note before the request and to hide impossible targets:
 * forward is free (skipping columns allowed), backward, to `cancelled` and out of `cancelled` (only back to `requested`) need a note.
 */
export function moveRule(from: InvoiceForeignOrderStatus, to: InvoiceForeignOrderStatus): MoveRule {
	if (from === to) return 'same';
	if (from === 'cancelled') return to === 'requested' ? 'note' : 'invalid';
	if (to === 'cancelled') return 'note';
	return FLOW.indexOf(to) < FLOW.indexOf(from) ? 'note' : 'free';
}

export const movableTargets = (from: InvoiceForeignOrderStatus): InvoiceForeignOrderStatus[] => ALL_STATUSES.filter((to) => moveRule(from, to) !== 'same' && moveRule(from, to) !== 'invalid');

/** A card that is done (delivered, checked, cancelled) has no traffic light. */
export const isOpen = (status: InvoiceForeignOrderStatus): boolean => status === 'requested' || status === 'ordered' || status === 'in_progress';

/** Text key and parameters of the due line; the colour alone never carries the meaning. */
export function dueText(order: Pick<InvoiceForeignOrder, 'due_light' | 'days_left'>): { key: string; params: Record<string, number> } | null {
	const days = order.days_left;
	switch (order.due_light) {
		case 'none':
			return null;
		case 'missing':
			return { key: 'invoice.fo.due.missing', params: {} };
		case 'red':
			return { key: 'invoice.fo.due.overdue', params: { days: Math.abs(days ?? 0) } };
		default:
			return days === 0 ? { key: 'invoice.fo.due.today', params: {} } : { key: 'invoice.fo.due.in', params: { days: days ?? 0 } };
	}
}

/** Badge colours per light (light and dark mode); each pairs with the text from `dueText`. */
export const LIGHT_CLASS: Record<InvoiceForeignOrder['due_light'], string> = {
	green: 'bg-emerald-100 text-emerald-900 dark:bg-emerald-950 dark:text-emerald-100',
	yellow: 'bg-amber-100 text-amber-950 dark:bg-amber-950 dark:text-amber-100',
	red: 'bg-red-100 text-red-950 dark:bg-red-950 dark:text-red-100',
	missing: 'bg-muted text-muted-foreground',
	none: 'bg-muted text-muted-foreground'
};

/** Accepts "12", "12.5" and the German "12,5" with at most two decimals; returns the decimal string or null. */
export function normalizeCost(text: string): string | null {
	const value = text.trim().replace(',', '.');
	return /^\d{1,14}(\.\d{1,2})?$/.test(value) ? value : null;
}
