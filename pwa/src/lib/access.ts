import type { MessageKey } from '#lib/i18n/index.svelte';

// Card CFEFB4A7: what an AI client may do is shown in plain words; the scope names stay inside the API.

/** The operator's system scopes reach the whole instance (`SystemScope` in the backend), all others one tenant. */
const INSTANCE = ['backup.read', 'backup.run', 'company.manage', 'user.read', 'user.manage'];

export function accessTitle(scope: string, text: (key: MessageKey) => string): string {
	return text(`access.${scope}.title` as MessageKey);
}

export function splitByReach(scopes: string[]): { instance: string[]; tenant: string[] } {
	return { instance: scopes.filter((s) => INSTANCE.includes(s)), tenant: scopes.filter((s) => !INSTANCE.includes(s)) };
}
