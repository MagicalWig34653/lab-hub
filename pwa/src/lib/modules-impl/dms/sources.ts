import type { DmsSource, DmsSourceInput } from '#lib/api/client';
import { bodyOf, ruleProblems, type BodyMode, type MailRule } from './mail-rule';

/** Whether the mail itself is stored (`config.keep_mail`); the backend treats a missing value as `relevant`. */
export const keepMailModes = ['never', 'relevant', 'always'] as const;
export type KeepMail = (typeof keepMailModes)[number];
export const keepMailOf = (config: Record<string, unknown>): KeepMail => keepMailModes.find((m) => m === config.keep_mail) ?? 'relevant';
export const keepMailLabel: Record<KeepMail, string> = {
	never: 'dms.sources.keepMail.never',
	relevant: 'dms.sources.keepMail.relevant',
	always: 'dms.sources.keepMail.always'
};
export const keepMailHint: Record<KeepMail, string> = {
	never: 'dms.sources.keepMailHint.never',
	relevant: 'dms.sources.keepMailHint.relevant',
	always: 'dms.sources.keepMailHint.always'
};

/** Form model of a source (WP-F5b). Numbers stay strings while typing; `mailConfig`/`folderConfig` convert and drop empty optional fields. */
export interface MailDraft {
	host: string;
	port: string;
	username: string;
	/** Write only: never filled from the backend. On edit an empty value keeps the stored password. */
	password: string;
	mailbox: string;
	processed_mailbox: string;
	interval_seconds: string;
	sender_contains: string;
	subject_contains: string;
	body_mode: BodyMode;
	body_rule: MailRule;
	keep_mail: KeepMail;
	max_per_run: string;
}
export interface FolderDraft {
	path: string;
	interval_seconds: string;
	stable_seconds: string;
}
export type SourceKind = DmsSource['kind'];

export const emptyMail = (): MailDraft => ({
	host: '',
	port: '993',
	username: '',
	password: '',
	mailbox: 'INBOX',
	processed_mailbox: '',
	interval_seconds: '120',
	sender_contains: '',
	subject_contains: '',
	body_mode: 'never',
	body_rule: { match: 'any', conditions: [] },
	keep_mail: 'relevant',
	max_per_run: '50'
});
export const emptyFolder = (): FolderDraft => ({ path: '', interval_seconds: '60', stable_seconds: '10' });

/**
 * A source folder or export directory as the worker looks for it below `DMS_FOLDER_ROOT` / `DMS_IMPORT_ROOT`: the tenant id in
 * lower case (the API hands it out in upper case), then the configured path. `null` while no path is set.
 */
export const serverPath = (tenant: string, path: string): string | null => (path.trim() ? `${tenant.toLowerCase()}/${path.trim()}` : null);

const str = (v: unknown): string => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');

export function mailFromSource(source: DmsSource): MailDraft {
	const c = source.config as Record<string, unknown>;
	const body = bodyOf(c);
	return {
		host: str(c.host),
		port: str(c.port) || '993',
		username: str(c.username),
		password: '',
		mailbox: str(c.mailbox) || 'INBOX',
		processed_mailbox: str(c.processed_mailbox),
		interval_seconds: str(c.interval_seconds) || '120',
		sender_contains: str(c.sender_contains),
		subject_contains: str(c.subject_contains),
		body_mode: body.mode,
		body_rule: body.rule,
		keep_mail: keepMailOf(c),
		max_per_run: str(c.max_per_run) || '50'
	};
}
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

/** Problem keys (not texts) of a draft; empty means it can be sent. The backend validates again and has the last word. */
export function validateMail(draft: MailDraft, name: string, editing: boolean): string[] {
	const problems: string[] = [];
	if (!name.trim()) problems.push('nameRequired');
	if (!draft.host.trim()) problems.push('hostRequired');
	else if (!/^[A-Za-z0-9]([A-Za-z0-9.:-]*[A-Za-z0-9])?$/.test(draft.host.trim())) problems.push('hostInvalid');
	if (!inRange(draft.port, 1, 65535)) problems.push('portInvalid');
	if (!draft.username.trim()) problems.push('usernameRequired');
	if (!editing && !draft.password) problems.push('passwordRequired');
	if (!inRange(draft.interval_seconds, 30, 86400)) problems.push('mailIntervalInvalid');
	if (!inRange(draft.max_per_run, 1, 200)) problems.push('maxInvalid');
	for (const value of [draft.mailbox, draft.processed_mailbox, draft.sender_contains, draft.subject_contains]) {
		if ([...value].some((ch) => ch.charCodeAt(0) < 32 || ch.charCodeAt(0) > 126)) {
			problems.push('asciiOnly');
			break;
		}
	}
	if (draft.body_mode === 'rules') problems.push(...ruleProblems(draft.body_rule));
	return problems;
}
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

export function mailConfig(draft: MailDraft): Record<string, unknown> {
	const config: Record<string, unknown> = {
		host: draft.host.trim().toLowerCase(),
		port: int(draft.port),
		username: draft.username.trim(),
		mailbox: draft.mailbox.trim() || 'INBOX',
		interval_seconds: int(draft.interval_seconds),
		include_body: draft.body_mode === 'always',
		keep_mail: draft.keep_mail,
		max_per_run: int(draft.max_per_run)
	};
	if (draft.body_mode === 'rules') {
		// folder names stay as the server wrote them
		const conditions = draft.body_rule.conditions.map((c) => ({ type: c.type, value: c.type === 'folder' ? c.value : c.value.trim() }));
		config.body_rule = { match: draft.body_rule.match, conditions };
	}
	if (draft.processed_mailbox.trim()) config.processed_mailbox = draft.processed_mailbox.trim();
	if (draft.sender_contains.trim()) config.sender_contains = draft.sender_contains.trim();
	if (draft.subject_contains.trim()) config.subject_contains = draft.subject_contains.trim();
	return config;
}
export function folderConfig(draft: FolderDraft): Record<string, unknown> {
	return { path: draft.path.trim(), interval_seconds: int(draft.interval_seconds), stable_seconds: int(draft.stable_seconds) };
}

export function createInput(kind: SourceKind, name: string, draft: MailDraft | FolderDraft): DmsSourceInput {
	if (kind === 'mail') {
		const mail = draft as MailDraft;
		return { kind, name: name.trim(), config: mailConfig(mail), password: mail.password, enabled: true };
	}
	return { kind, name: name.trim(), config: folderConfig(draft as FolderDraft), enabled: true };
}

/** Texts for the error codes a source can report (`last_error`, test result). Literal keys keep the i18n tests honest. */
export const sourceErrorKeys: Record<string, string> = {
	imap_connect_failed: 'dms.sources.error.imap_connect_failed',
	imap_tls_failed: 'dms.sources.error.imap_tls_failed',
	imap_auth_failed: 'dms.sources.error.imap_auth_failed',
	imap_mailbox_not_found: 'dms.sources.error.imap_mailbox_not_found',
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
	folder_not_readable: 'dms.sources.error.folder_not_readable',
	file_not_readable: 'dms.sources.error.file_not_readable',
	file_not_movable: 'dms.sources.error.file_not_movable',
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
