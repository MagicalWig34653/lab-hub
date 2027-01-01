import { tx } from '#lib/i18n/index.svelte';

/** When the text of a mail becomes a PDF (card 2769FC47). `never`/`always` are `include_body`, `rules` is `body_rule`. */
export const bodyModes = ['never', 'always', 'rules'] as const;
export type BodyMode = (typeof bodyModes)[number];
export const conditionTypes = ['folder', 'flag', 'sender', 'subject'] as const;
export type ConditionType = (typeof conditionTypes)[number];
export const flagColors = ['red', 'orange', 'yellow', 'green', 'blue', 'purple', 'gray'] as const;
export interface MailRule {
	match: 'any' | 'all';
	conditions: { type: ConditionType; value: string }[];
}

export const bodyModeLabel: Record<BodyMode, string> = { never: 'dms.sources.body.never', always: 'dms.sources.body.always', rules: 'dms.sources.body.rules' };
export const conditionLabel: Record<ConditionType, string> = {
	folder: 'dms.sources.rule.folder',
	flag: 'dms.sources.rule.flag',
	sender: 'dms.sources.rule.sender',
	subject: 'dms.sources.rule.subject'
};
export const flagLabel: Record<string, string> = {
	any: 'dms.sources.flag.any',
	red: 'dms.sources.flag.red',
	orange: 'dms.sources.flag.orange',
	yellow: 'dms.sources.flag.yellow',
	green: 'dms.sources.flag.green',
	blue: 'dms.sources.flag.blue',
	purple: 'dms.sources.flag.purple',
	gray: 'dms.sources.flag.gray'
};

/** `INBOX` is the inbox; levels are only split when the server told its separator. */
export function folderLabel(name: string, delimiter?: string | null): string {
	const parts = delimiter ? name.split(delimiter) : [name];
	if (parts[0] === 'INBOX') parts[0] = tx('dms.sources.folder.inbox');
	return parts.join(' / ');
}

/** The rule in plain words. `label` names a folder the way the form shows it. */
export function ruleSentence(mode: BodyMode, rule: MailRule, label: (name: string) => string = folderLabel): string {
	if (mode !== 'rules') return tx(mode === 'never' ? 'dms.sources.sentence.never' : 'dms.sources.sentence.always');
	if (rule.conditions.length === 0) return tx('dms.sources.sentence.empty');
	const parts = rule.conditions.map(({ type, value }) => {
		if (type === 'folder') return tx('dms.sources.sentence.folder', { value: value ? label(value) : '…' });
		if (type === 'flag') return value === 'any' ? tx('dms.sources.sentence.flagAny') : tx('dms.sources.sentence.flag', { value: tx(flagLabel[value] ?? 'dms.sources.flag.any').toLowerCase() });
		return tx(type === 'sender' ? 'dms.sources.sentence.sender' : 'dms.sources.sentence.subject', { value: value.trim() || '…' });
	});
	return tx('dms.sources.sentence.when', { conditions: parts.join(` ${tx(rule.match === 'any' ? 'dms.sources.sentence.or' : 'dms.sources.sentence.and')} `) });
}

/** Mode and rule of a stored source. */
export function bodyOf(config: Record<string, unknown>): { mode: BodyMode; rule: MailRule } {
	const rule = config.body_rule as MailRule | null | undefined;
	if (rule) return { mode: 'rules', rule: { match: rule.match, conditions: rule.conditions.map((c) => ({ ...c })) } };
	return { mode: config.include_body === true ? 'always' : 'never', rule: { match: 'any', conditions: [] } };
}

export function ruleProblems(rule: MailRule): string[] {
	const problems: string[] = [];
	if (rule.conditions.some((c) => !c.value.trim())) problems.push('ruleValueRequired');
	if (rule.match === 'all' && new Set(rule.conditions.filter((c) => c.type === 'folder' && c.value).map((c) => c.value)).size > 1) problems.push('ruleTwoFolders');
	return problems;
}
