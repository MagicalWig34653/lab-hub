import type { DmsSource, DmsSourceInput } from '#lib/api/client';

/** Form model of a consume folder (WP-F5b); mailboxes are in `mailbox.ts`. Numbers stay strings while typing. */
export interface FolderDraft {
	path: string;
	interval_seconds: string;
	stable_seconds: string;
}
export type SourceKind = DmsSource['kind'];

export const emptyFolder = (): FolderDraft => ({ path: '', interval_seconds: '60', stable_seconds: '10' });

/**
 * A source folder or export directory as the worker looks for it below `DMS_FOLDER_ROOT` / `DMS_IMPORT_ROOT`: the tenant id in
 * lower case (the API hands it out in upper case), then the configured path. `null` while no path is set.
 */
export const serverPath = (tenant: string, path: string): string | null => (path.trim() ? `${tenant.toLowerCase()}/${path.trim()}` : null);

const str = (v: unknown): string => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');

export function folderFromSource(source: DmsSource): FolderDraft {
	const c = source.config as Record<string, unknown>;
	return { path: str(c.path), interval_seconds: str(c.interval_seconds) || '60', stable_seconds: str(c.stable_seconds) || '10' };
}

/** Number inputs bound with `bind:value` hand over a number (or null when empty) at runtime, so accept both. */
const int = (v: string | number | null) => {
	const text = String(v ?? '').trim();
	return /^-?\d+$/.test(text) ? Number(text) : Number.NaN;
};
const inRange = (v: string | number | null, min: number, max: number) => {
	const n = int(v);
	return n >= min && n <= max;
};

export function validateFolder(draft: FolderDraft, name: string): string[] {
	const problems: string[] = [];
	if (!name.trim()) problems.push('nameRequired');
	const path = draft.path.trim();
	if (!path) problems.push('pathRequired');
	else if (!/^[A-Za-z0-9_. -]+(\/[A-Za-z0-9_. -]+)*$/.test(path) || path.split('/').some((s) => s === '.' || s === '..')) problems.push('pathInvalid');
	if (!inRange(draft.interval_seconds, 10, 86400)) problems.push('folderIntervalInvalid');
	if (!inRange(draft.stable_seconds, 0, 3600)) problems.push('stableInvalid');
	return problems;
}

export function folderConfig(draft: FolderDraft): Record<string, unknown> {
	return { path: draft.path.trim(), interval_seconds: int(draft.interval_seconds), stable_seconds: int(draft.stable_seconds) };
}

export function createInput(name: string, draft: FolderDraft): DmsSourceInput {
	return { kind: 'folder', name: name.trim(), config: folderConfig(draft), enabled: true };
}

/** Texts for the error codes a source can report (`last_error`, test result). Literal keys keep the i18n tests honest. */
export const sourceErrorKeys: Record<string, string> = {
	imap_connect_failed: 'dms.sources.error.imap_connect_failed',
	imap_tls_failed: 'dms.sources.error.imap_tls_failed',
	imap_auth_failed: 'dms.sources.error.imap_auth_failed',
	imap_mailbox_not_found: 'dms.sources.error.imap_mailbox_not_found',
	imap_move_failed: 'dms.sources.error.imap_move_failed',
	imap_mark_failed: 'dms.sources.error.imap_mark_failed',
	imap_timeout: 'dms.sources.error.imap_timeout',
	imap_response_too_large: 'dms.sources.error.imap_response_too_large',
	imap_search_not_supported: 'dms.sources.error.imap_search_not_supported',
	rule_folder_not_found: 'dms.sources.error.rule_folder_not_found',
	rule_too_many_mails: 'dms.sources.error.rule_too_many_mails',
	target_not_allowed: 'dms.sources.error.target_not_allowed',
	local_network_blocked: 'dms.sources.error.local_network_blocked',
	host_not_allowed: 'dms.sources.error.host_not_allowed',
	port_not_allowed: 'dms.sources.fieldError.portNotAllowed',
	secret_key_missing: 'dms.sources.error.secret_key_missing',
	secret_unreadable: 'dms.sources.error.secret_unreadable',
	secret_missing: 'dms.sources.error.secret_missing',
	folder_not_found: 'dms.sources.error.folder_not_found',
	folder_root_missing: 'dms.sources.error.folder_root_missing',
	storage_quota_exceeded: 'dms.sources.error.storage_quota_exceeded',
	ingest_failed: 'dms.sources.error.ingest_failed',
	payload_invalid: 'dms.sources.error.payload_invalid',
	poll_failed: 'dms.sources.error.poll_failed',
	scan_failed: 'dms.sources.error.scan_failed',
	folder_timeout: 'dms.sources.error.folder_timeout',
	run_aborted: 'dms.sources.error.run_aborted'
};
export const sourceErrorKey = (code: string): string => sourceErrorKeys[code] ?? 'dms.sources.error.unknown';

/** Field errors of a 422 on create/update: backend field name (`config.host`, `password`) + code to a text key. */
export function fieldErrorKey(field: string, code: string): string {
	if (field === 'password' && code === 'secret_key_missing') return 'dms.sources.error.secret_key_missing';
	if (field === 'config.host' && code === 'ip_literal_not_allowed') return 'dms.sources.fieldError.hostIp';
	if (field === 'config.host' && (code === 'target_not_allowed' || code === 'local_network_blocked' || code === 'host_not_allowed')) return sourceErrorKeys[code];
	if (field === 'config.port' && code === 'port_not_allowed') return 'dms.sources.fieldError.portNotAllowed';
	if (field === 'config.host') return 'dms.sources.fieldError.host';
	if (field === 'config.folders' && code === 'folder_twice') return 'dms.mailbox.fieldError.folderTwice';
	if (field.startsWith('config.folders') && code === 'condition') return 'dms.mailbox.fieldError.condition';
	if (field.startsWith('config.') && code === 'unknown') return 'dms.sources.fieldError.unknown';
	return 'dms.sources.fieldError.generic';
}

/** Counter names of `last_stats` per kind, in display order. */
export const statKeys: Record<SourceKind, { key: string; label: string }[]> = {
	mail: [
		{ key: 'messages', label: 'dms.sources.stat.messages' },
		{ key: 'ingested', label: 'dms.sources.stat.ingested' },
		{ key: 'duplicates', label: 'dms.sources.stat.duplicates' },
		{ key: 'skipped', label: 'dms.sources.stat.skipped' },
		{ key: 'existing', label: 'dms.sources.stat.existing' },
		{ key: 'failed', label: 'dms.sources.stat.failed' }
	],
	folder: [
		{ key: 'files', label: 'dms.sources.stat.files' },
		{ key: 'ingested', label: 'dms.sources.stat.ingested' },
		{ key: 'duplicates', label: 'dms.sources.stat.duplicates' },
		{ key: 'waiting', label: 'dms.sources.stat.waiting' },
		{ key: 'failed', label: 'dms.sources.stat.failed' }
	]
};
