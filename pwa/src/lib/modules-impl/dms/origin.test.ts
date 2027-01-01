import { describe, expect, it } from 'vitest';
import { ApiError } from '#lib/api/errors';
import { errorMessage } from '#lib/i18n/index.svelte';
import { originLines } from './origin';

const at = '2026-12-30T10:00:00Z';
const keys = (o: Parameters<typeof originLines>[0]) => originLines(o, 'de').map((l) => l.key.replace('dms.origin.', ''));

describe('E48E431C: origin of a document', () => {
	it('names number, sender, subject and file where they are stored', () => {
		expect(keys({ kind: 'import', at, paperless_id: 101, file_name: 'a.pdf', by: 'Alex' })).toEqual(['import', 'paperlessId', 'file', 'by']);
		expect(keys({ kind: 'mail', at, mail_from: 'a@example.org', mail_subject: 'Rechnung', mail_date: 'Mon, 01 Dec 2025 10:00:00 +0100' })).toEqual(['mail', 'mailFrom', 'mailSubject', 'mailDate']);
	});
	it('shows nothing that was never stored, and an unreadable mail date as it came', () => {
		expect(keys({ kind: 'mail', at })).toEqual(['mail']);
		expect(originLines({ kind: 'mail', at, mail_date: 'gestern' }, 'de')[1].params).toEqual({ value: 'gestern' });
	});
});

describe('E48E431C: a refused input names the reason', () => {
	const refused = (code: string, max?: number) => errorMessage(new ApiError(422, 'validation_failed', 'x', undefined, [{ field: 'documents', code, max }]));
	it('with the limit when the server sends one', () => {
		expect(refused('too_many', 200)).toMatch(/höchstens 200|200 are possible/);
		expect(refused('required')).toMatch(/Pflichtangabe|required entry/);
	});
	it('keeps the plain sentence for a code without a text', () => {
		expect(refused('some_new_code')).toMatch(/^(Die Eingabe ist ungültig|The input is invalid)\.$/);
	});
});
