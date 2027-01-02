// Card 96C2AA27: form model of a mailbox with folders, and what the form says about it. The backend validates again and has the last word.
import type { DmsMailFolderSettings, DmsMailRule, DmsSource } from '#lib/api/client';
import { tx } from '#lib/i18n/index.svelte';

export type Match = 'any' | 'all';
export type ConditionType = 'flag' | 'sender' | 'subject' | 'business';
export interface Condition {
	type: ConditionType;
	value: string;
}
export const colors = ['red', 'orange', 'yellow', 'green', 'blue', 'purple', 'gray'] as const;
export const intervals = [60, 300, 900, 3600];
export const maxFolders = 20;

export interface Folder {
	path: string;
	pdf: boolean;
	images: boolean;
	mail_pdf: 'never' | 'rule' | 'always';
	rule: { match: Match; conditions: Condition[] };
	original: boolean;
	older: boolean;
	since: string;
	only: boolean;
	filter: { match: Match; conditions: Condition[] };
	after: 'keep' | 'read' | 'flag' | 'move';
	flag_color: string;
	move_to: string;
}
export interface Mailbox {
	name: string;
	host: string;
	port: string;
	username: string;
	/** Write only: never filled from the backend. */
	password: string;
	interval: number;
	enabled: boolean;
	folders: Folder[];
}

// Spelled out so that the dead-text test sees every key that is picked at runtime.
export const everyKeys: Record<number, string> = { 60: 'dms.mailbox.every.60', 300: 'dms.mailbox.every.300', 900: 'dms.mailbox.every.900', 3600: 'dms.mailbox.every.3600' };
export const colorKeys: Record<string, string> = { red: 'dms.mailbox.color.red', orange: 'dms.mailbox.color.orange', yellow: 'dms.mailbox.color.yellow', green: 'dms.mailbox.color.green', blue: 'dms.mailbox.color.blue', purple: 'dms.mailbox.color.purple', gray: 'dms.mailbox.color.gray' };
export const conditionTypeKeys = { flag: 'dms.mailbox.conditionType.flag', sender: 'dms.mailbox.conditionType.sender', subject: 'dms.mailbox.conditionType.subject', business: 'dms.mailbox.conditionType.business' };
export const placeholderKeys: Record<string, string> = { sender: 'dms.mailbox.placeholder.sender', subject: 'dms.mailbox.placeholder.subject' };
const sayKeys: Record<string, { every: string; filtered: string }> = {
	both: { every: 'dms.mailbox.say.both.every', filtered: 'dms.mailbox.say.both.filtered' },
	pdf: { every: 'dms.mailbox.say.pdf.every', filtered: 'dms.mailbox.say.pdf.filtered' },
	images: { every: 'dms.mailbox.say.images.every', filtered: 'dms.mailbox.say.images.filtered' },
	none: { every: 'dms.mailbox.say.none.every', filtered: 'dms.mailbox.say.none.filtered' }
};
const afterKeys = { keep: 'dms.mailbox.say.keep', read: 'dms.mailbox.say.read' };

export const today = (now = new Date()): string => `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;

export const newCondition = (type: ConditionType = 'sender'): Condition => ({ type, value: type === 'flag' ? 'any' : type === 'business' ? 'document' : '' });

/** The inbox takes attachments of new mails; any other folder is one you move mails into, so the mail itself counts and its age does not. */
export function newFolder(path: string, defaults: Partial<Folder> = {}): Folder {
	const inbox = path === 'INBOX';
	return {
		path,
		pdf: true,
		images: false,
		mail_pdf: inbox ? 'never' : 'always',
		rule: { match: 'any', conditions: [newCondition('flag')] },
		original: false,
		older: !inbox,
		since: today(),
		only: false,
		filter: { match: 'any', conditions: [newCondition()] },
		after: 'keep',
		flag_color: '',
		move_to: '',
		...defaults
	};
}

export const emptyMailbox = (): Mailbox => ({ name: '', host: '', port: '993', username: '', password: '', interval: 300, enabled: true, folders: [] });

const str = (v: unknown): string => (typeof v === 'string' ? v : typeof v === 'number' ? String(v) : '');

/** Folder names of the old form are written as they go over the wire (modified UTF-7). */
export function folderName(wire: string): string {
	return wire.replace(/&([^-]*)-/g, (all, code: string) => {
		if (!code) return '&';
		try {
			const bytes = atob(code.replaceAll(',', '/'));
			let out = '';
			for (let i = 0; i + 1 < bytes.length; i += 2) out += String.fromCharCode((bytes.charCodeAt(i) << 8) | bytes.charCodeAt(i + 1));
			return out;
		} catch {
			return all;
		}
	});
}

function fromSettings(f: DmsMailFolderSettings): Folder {
	const base = newFolder(f.path);
	return {
		...base,
		pdf: f.pdf ?? true,
		images: f.images ?? false,
		mail_pdf: f.mail_pdf ?? 'never',
		rule: f.rule ? { match: f.rule.match, conditions: f.rule.conditions.map((c) => ({ ...c })) } : base.rule,
		original: f.original ?? false,
		older: !f.since,
		since: f.since ?? today(),
		only: !!f.only,
		filter: f.only ? { match: f.only.match, conditions: f.only.conditions.map((c) => ({ ...c })) } : base.filter,
		after: f.after ?? 'keep',
		flag_color: f.flag_color ?? '',
		move_to: f.move_to ?? ''
	};
}

export const hasFolders = (source: DmsSource): boolean => Array.isArray((source.config as Record<string, unknown>).folders);

/** A source from before the folders, as close as the folder settings say it. Saving it is what changes how it runs. */
function fromOldForm(c: Record<string, unknown>): Folder[] {
	const mailbox = folderName(str(c.mailbox) || 'INBOX');
	const rule = c.body_rule as DmsMailRule | null | undefined;
	const named = rule?.conditions.filter((x) => (x.type as string) === 'folder') ?? [];
	const rest = (rule?.conditions.filter((x) => (x.type as string) !== 'folder') ?? []) as Condition[];
	const keep = str(c.keep_mail) || 'relevant';
	const filter: Condition[] = [
		...(c.sender_contains ? [{ type: 'sender' as const, value: str(c.sender_contains) }] : []),
		...(c.subject_contains ? [{ type: 'subject' as const, value: str(c.subject_contains) }] : [])
	];
	let mail_pdf: Folder['mail_pdf'] = 'never';
	let conditions = rest;
	if (c.include_body || keep === 'always') mail_pdf = 'always';
	else if (rest.length) mail_pdf = 'rule';
	else if (keep === 'relevant') {
		mail_pdf = 'rule';
		conditions = [newCondition('business')];
	}
	const main = newFolder(mailbox, {
		images: true,
		mail_pdf,
		rule: conditions.length ? { match: rule?.match ?? 'any', conditions: conditions.map((x) => ({ ...x })) } : { match: 'any', conditions: [newCondition('flag')] },
		original: keep !== 'never' && mail_pdf !== 'never',
		older: false,
		only: filter.length > 0,
		filter: { match: 'all', conditions: filter.length ? filter : [newCondition()] },
		after: c.processed_mailbox ? 'move' : 'read',
		move_to: folderName(str(c.processed_mailbox))
	});
	const marked = named
		.filter((x) => x.value !== mailbox)
		.map((x) => newFolder(x.value, { pdf: false, images: false, mail_pdf: 'always', older: true, after: 'keep' }));
	return [main, ...marked];
}

export function mailboxFromSource(source: DmsSource): Mailbox {
	const c = source.config as Record<string, unknown>;
	return {
		name: source.name,
		host: str(c.host),
		port: str(c.port) || '993',
		username: str(c.username),
		password: '',
		interval: Number(c.interval_seconds) || 300,
		enabled: source.enabled,
		folders: hasFolders(source) ? (c.folders as DmsMailFolderSettings[]).map(fromSettings) : fromOldForm(c)
	};
}

const filled = (list: Condition[]) => list.filter((c) => c.type === 'flag' || c.type === 'business' || c.value.trim());

export function folderSettings(f: Folder): DmsMailFolderSettings {
	const out: DmsMailFolderSettings = { path: f.path, pdf: f.pdf, images: f.images, mail_pdf: f.mail_pdf, original: f.mail_pdf !== 'never' && f.original, after: f.after };
	if (f.mail_pdf === 'rule') out.rule = { match: f.rule.match, conditions: filled(f.rule.conditions) };
	if (!f.older) out.since = f.since;
	if (f.only && filled(f.filter.conditions).length) out.only = { match: f.filter.match, conditions: filled(f.filter.conditions) };
	if (f.after === 'flag' && f.flag_color) out.flag_color = f.flag_color as DmsMailFolderSettings['flag_color'];
	if (f.after === 'move') out.move_to = f.move_to;
	return out;
}

export const serverConfig = (m: Mailbox) => ({ host: m.host.trim().toLowerCase(), port: Number(m.port), username: m.username.trim() });
export const mailboxConfig = (m: Mailbox): Record<string, unknown> => ({ ...serverConfig(m), interval_seconds: m.interval, folders: m.folders.map(folderSettings) });

/** What stands in the way of saving, per folder or for the mailbox, as text keys with parameters. */
export function mailboxProblems(m: Mailbox, editing: boolean): { key: string; folder?: string }[] {
	const out: { key: string; folder?: string }[] = [];
	if (!m.name.trim()) out.push({ key: 'dms.sources.problem.nameRequired' });
	if (!m.host.trim()) out.push({ key: 'dms.sources.problem.hostRequired' });
	else if (!/^[A-Za-z0-9]([A-Za-z0-9.:-]*[A-Za-z0-9])?$/.test(m.host.trim())) out.push({ key: 'dms.sources.problem.hostInvalid' });
	if (!(Number(m.port) >= 1 && Number(m.port) <= 65535)) out.push({ key: 'dms.sources.problem.portInvalid' });
	if (!m.username.trim()) out.push({ key: 'dms.sources.problem.usernameRequired' });
	if (!editing && !m.password) out.push({ key: 'dms.sources.problem.passwordRequired' });
	if (!m.folders.length) out.push({ key: 'dms.mailbox.problem.noFolder' });
	for (const f of m.folders) {
		if (f.mail_pdf === 'rule' && !filled(f.rule.conditions).length) out.push({ key: 'dms.mailbox.problem.noCondition', folder: f.path });
		if (f.only && !filled(f.filter.conditions).length) out.push({ key: 'dms.mailbox.problem.noCondition', folder: f.path });
		if (!f.older && !/^\d{4}-\d{2}-\d{2}$/.test(f.since)) out.push({ key: 'dms.mailbox.problem.noDate', folder: f.path });
		if (f.after === 'move' && (!f.move_to || f.move_to === f.path)) out.push({ key: 'dms.mailbox.problem.noTarget', folder: f.path });
	}
	return out;
}

export const folderLabel = (path: string): string => (path === 'INBOX' ? tx('dms.mailbox.inbox') : path);

export function shortDate(iso: string, locale: string): string {
	const [y, m, d] = iso.split('-').map(Number);
	return new Date(y, m - 1, d).toLocaleDateString(locale === 'de' ? 'de-DE' : 'en-GB', { day: '2-digit', month: '2-digit', year: 'numeric' });
}

/** The one line under a folder name. */
export function folderSummary(f: Folder, locale: string): string {
	const parts: string[] = [];
	if (f.mail_pdf === 'always') parts.push(tx('dms.mailbox.short.mail'));
	if (f.mail_pdf === 'rule') parts.push(tx('dms.mailbox.short.mailSome'));
	if (f.pdf) parts.push(tx('dms.mailbox.short.pdf'));
	if (f.images) parts.push(tx('dms.mailbox.short.images'));
	const what = parts.join(', ') || tx('dms.mailbox.short.nothing');
	return f.older ? what : `${what} · ${tx('dms.mailbox.short.since', { date: shortDate(f.since, locale) })}`;
}

/** What happens in this folder, in sentences. */
export function folderSentence(f: Folder, locale: string): string {
	const folder = folderLabel(f.path);
	const out: string[] = [];
	const what = f.pdf && f.images ? 'both' : f.pdf ? 'pdf' : f.images ? 'images' : 'none';
	out.push(tx(sayKeys[what][f.only ? 'filtered' : 'every'], { folder }));
	if (f.mail_pdf === 'always') out.push(tx('dms.mailbox.say.mailAlways'));
	if (f.mail_pdf === 'rule') out.push(tx(f.rule.match === 'all' ? 'dms.mailbox.say.mailAll' : 'dms.mailbox.say.mailAny'));
	out.push(f.older ? tx('dms.mailbox.say.anyAge') : tx('dms.mailbox.say.since', { date: shortDate(f.since, locale) }));
	if (f.after === 'flag') out.push(f.flag_color ? tx('dms.mailbox.say.flagColor', { color: tx(colorKeys[f.flag_color]) }) : tx('dms.mailbox.say.flag'));
	else if (f.after === 'move') out.push(tx('dms.mailbox.say.move', { folder: f.move_to ? folderLabel(f.move_to) : '…' }));
	else out.push(tx(afterKeys[f.after]));
	return out.join(' ');
}
