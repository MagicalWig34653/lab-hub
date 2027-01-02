import { tick } from 'svelte';
import { ApiError } from '#lib/api/client';
import { isUnclear } from '#lib/api/create-once';
import { errorMessage, tx } from '#lib/i18n/index.svelte';
import type { FieldErrors } from './customers';

/** "Nicht gespeichert. Bitte zwei Felder prüfen." */
export function checkMessage(errors: FieldErrors): string | null {
	const count = Object.keys(errors).length;
	if (count === 0) return null;
	return count === 1 ? tx('invoice.check.one') : tx('invoice.check.many', { count: count <= 5 ? tx(`invoice.check.${count}`) : count });
}

/** Field errors of the server as text keys at the fields of the form; `null` if the failure is no matter of a visible field. */
export function serverFieldErrors(e: unknown, fields: Record<string, string>): FieldErrors | null {
	if (!(e instanceof ApiError)) return null;
	const known = e.fieldErrors.filter((f) => fields[f.field]);
	if (known.length === 0 || known.length < e.fieldErrors.length) return null;
	return Object.fromEntries(known.map((f) => [fields[f.field], f.code === 'too_long' ? 'invoice.problem.tooLong' : 'invoice.problem.invalid']));
}

/** Saving failed; without an answer nobody knows whether it did. Every form that says this may be saved again without doing anything twice. */
export const notSaved = (e: unknown): string => (isUnclear(e) ? tx('invoice.saveUnclear') : tx('invoice.notSaved', { reason: errorMessage(e) }));

/** Jump to the first field that needs a correction, in the order of the form. */
export async function focusFirstInvalid(form: HTMLElement | null) {
	await tick();
	const field = form?.querySelector<HTMLElement>('[aria-invalid="true"]');
	// a field inside a folded section must be visible before it can take the focus
	field?.closest('details')?.setAttribute('open', '');
	field?.focus({ preventScroll: true });
	field?.scrollIntoView({ block: 'center' });
}
