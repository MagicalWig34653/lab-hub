import { tx } from '#lib/i18n/index.svelte';

/** Navigation label of a module if the frontend knows one ("docs" for dms), else the bare key (module without frontend). */
export function moduleLabel(key: string): string {
	const text = tx(`nav.${key}`);
	return text === `nav.${key}` ? key : text;
}
