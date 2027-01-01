import type { DmsOrigin } from '#lib/api/client';
import { formatDateTime } from '#lib/format';
import type { Locale } from '#lib/i18n/index.svelte';

/** One line of "Herkunft": a text key with its values. */
export interface OriginLine {
	key: string;
	params?: Record<string, string>;
}

const HEAD = {
	import: 'dms.origin.import',
	mail: 'dms.origin.mail',
	folder: 'dms.origin.folder',
	upload: 'dms.origin.upload',
	share: 'dms.origin.share',
	api: 'dms.origin.api',
	record: 'dms.origin.record',
	unknown: 'dms.origin.unknown'
} as const;

/** Where a document came from, in words. Only stored values appear; nothing is guessed. */
export function originLines(o: DmsOrigin, locale: Locale): OriginLine[] {
	const lines: OriginLine[] = [{ key: HEAD[o.kind], params: { at: formatDateTime(o.at, locale) } }];
	const add = (key: string, value: string | undefined) => {
		if (value) lines.push({ key, params: { value } });
	};
	add('dms.origin.paperlessId', o.paperless_id === undefined ? undefined : String(o.paperless_id));
	add('dms.origin.mailFrom', o.mail_from);
	add('dms.origin.mailSubject', o.mail_subject);
	// `formatDateTime` shows a date line it cannot read as it came
	add('dms.origin.mailDate', o.mail_date && formatDateTime(o.mail_date, locale));
	add('dms.origin.file', o.file_name);
	add('dms.origin.by', o.by);
	return lines;
}
