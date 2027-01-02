<script lang="ts">
	import { ApiError, dmsSourcesApi, type DmsSource, type MailFolders } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { glide } from '#lib/motion/glide';
	import X from '@lucide/svelte/icons/x';
	import { bodyModeLabel, bodyModes, conditionLabel, conditionTypes, flagColors, flagLabel, folderLabel, ruleSentence, type BodyMode, type ConditionType } from './mail-rule';
	import { fieldErrorKey, sourceErrorKey, type MailDraft } from './sources';

	/** When the text of a mail becomes a PDF: never, always or by rule. Folders and colours come from the mail server itself. */
	let {
		tenant,
		source,
		mail = $bindable(),
		includeExisting = $bindable(),
		invalid
	}: { tenant: string; source: DmsSource | null; mail: MailDraft; includeExisting: boolean; invalid: boolean } = $props();

	const selectClass = 'border-input bg-background h-11 w-full min-w-0 rounded-lg border px-2.5 text-base sm:text-sm';
	const rule = $derived(mail.body_rule);
	let server = $state<MailFolders | null>(null);
	let loading = $state(false);
	let loadError = $state<string | null>(null);

	const label = (name: string) => folderLabel(name, server?.folders?.find((f) => f.name === name)?.delimiter);
	const connected = $derived(!!mail.host.trim() && !!mail.username.trim() && (!!mail.password || !!source?.has_secret));
	const hasFlag = $derived(rule.conditions.some((c) => c.type === 'flag'));
	/** Conditions without a folder look into the folder of the source and the one for worked through mails. */
	const ownFolders = $derived([mail.mailbox.trim() || 'INBOX', mail.processed_mailbox.trim()].filter(Boolean).map((name) => `„${label(name)}“`));
	const usesOwnFolders = $derived(rule.conditions.some((c) => c.type !== 'folder') && (rule.match === 'any' || !rule.conditions.some((c) => c.type === 'folder')));
	const filtered = $derived(!!mail.sender_contains.trim() || !!mail.subject_contains.trim());

	async function load() {
		if (!connected || loading) return;
		loading = true;
		loadError = null;
		try {
			const body = { host: mail.host.trim().toLowerCase(), port: Number(mail.port), username: mail.username.trim() };
			const result = await dmsSourcesApi.mailFolders(tenant, { ...body, ...(mail.password ? { password: mail.password } : {}), ...(source ? { source: source.id } : {}) });
			if (result.ok) server = result;
			else loadError = tx(sourceErrorKey(result.error ?? ''), { code: result.error ?? '' });
		} catch (e) {
			const field = e instanceof ApiError ? e.fieldErrors[0] : undefined;
			if (field?.field === 'password' && field.code === 'required') loadError = tx('dms.sources.problem.passwordRequired');
			else loadError = field ? tx(fieldErrorKey(field.field, field.code), { field: field.field }) : errorMessage(e);
		} finally {
			loading = false;
		}
	}
	// svelte-ignore state_referenced_locally
	if (mail.body_mode === 'rules') void load();

	function choose(mode: BodyMode) {
		mail.body_mode = mode;
		if (mode === 'rules' && !server) void load();
	}
	const firstValue = (type: ConditionType) => (type === 'flag' ? 'any' : type === 'folder' ? (server?.folders?.find((f) => f.name !== 'INBOX')?.name ?? '') : '');
	function setType(index: number, type: ConditionType) {
		rule.conditions[index] = { type, value: firstValue(type) };
	}
	/** What the server offers, plus the stored folder if it is gone. */
	const folderOptions = (value: string) => {
		const known = server?.folders ?? [];
		const gone = value && !known.some((f) => f.name === value) ? [{ value, text: server ? tx('dms.sources.folder.missing', { name: label(value) }) : label(value) }] : [];
		return [...gone, ...known.map((f) => ({ value: f.name, text: label(f.name) }))];
	};
	const flagOptions = (value: string) => ['any', ...flagColors.filter((color) => server?.colors || color === value)];
</script>

<section class="panel" aria-labelledby="mail-body-title" data-testid="source-body">
	<h2 id="mail-body-title" class="text-base font-medium">{tx('dms.sources.body.title')}</h2>
	<p class="text-muted-foreground text-sm">{tx('dms.sources.body.hint')}</p>
	<div class="bg-muted my-3 grid max-w-xl grid-cols-3 gap-1 rounded-xl p-1" role="group" aria-label={tx('dms.sources.body.label')} use:glide={'[aria-pressed="true"]'}>
		{#each bodyModes as mode (mode)}
			<button
				type="button"
				class="text-muted-foreground hover:text-foreground aria-pressed:bg-card aria-pressed:text-ui-accent-ink min-h-11 rounded-lg px-2 text-sm font-medium aria-pressed:shadow-sm"
				aria-pressed={mail.body_mode === mode}
				onclick={() => choose(mode)}
				data-testid={`source-body-${mode}`}>{tx(bodyModeLabel[mode])}</button
			>
		{/each}
	</div>

	{#if mail.body_mode === 'rules'}
		<label class="flex flex-wrap items-center gap-2 text-sm">
			<span>{tx('dms.sources.rule.match')}</span>
			<select bind:value={rule.match} class="border-input bg-background h-11 max-w-full min-w-0 rounded-lg border px-2.5 text-base sm:text-sm" data-testid="rule-match">
				<option value="any">{tx('dms.sources.rule.any')}</option>
				<option value="all">{tx('dms.sources.rule.all')}</option>
			</select>
		</label>

		<ul class="mt-2 space-y-2" data-testid="rule-conditions">
			{#each rule.conditions as condition, index (index)}
				{@const name = tx(conditionLabel[condition.type])}
				<li class="grid grid-cols-[minmax(0,1fr)_2.75rem] gap-2 max-sm:border-t max-sm:pt-2 sm:grid-cols-[9.5rem_minmax(0,1fr)_2.75rem]" data-testid="rule-condition">
					<select class={selectClass} aria-label={tx('dms.sources.rule.type')} value={condition.type} onchange={(e) => setType(index, e.currentTarget.value as ConditionType)} data-testid="rule-type">
						{#each conditionTypes as type (type)}<option value={type}>{tx(conditionLabel[type])}</option>{/each}
					</select>
					<div class="max-sm:col-span-2 max-sm:row-start-2">
						{#if loading && (condition.type === 'folder' || condition.type === 'flag')}
							<div class="bg-muted h-11 animate-pulse rounded-lg" aria-hidden="true" data-testid="rule-value-skeleton"></div>
						{:else if condition.type === 'folder'}
							<select class={selectClass} aria-label={name} aria-invalid={invalid && !condition.value} bind:value={condition.value} data-testid="rule-value">
								{#if !condition.value}<option value="">{tx('dms.sources.folder.choose')}</option>{/if}
								{#each folderOptions(condition.value) as option (option.value)}<option value={option.value}>{option.text}</option>{/each}
							</select>
						{:else if condition.type === 'flag'}
							<select class={selectClass} aria-label={name} bind:value={condition.value} data-testid="rule-value">
								{#each flagOptions(condition.value) as flag (flag)}<option value={flag}>{tx(flagLabel[flag])}</option>{/each}
							</select>
						{:else}
							<Input class="h-11" aria-label={name} aria-invalid={invalid && !condition.value.trim()} placeholder={tx('dms.sources.rule.contains')} maxlength={100} bind:value={condition.value} data-testid="rule-value" />
						{/if}
					</div>
					<button
						type="button"
						class="text-muted-foreground hover:text-foreground hover:bg-muted grid size-11 place-items-center rounded-lg max-sm:col-start-2 max-sm:row-start-1"
						aria-label={tx('dms.sources.rule.remove', { name })}
						onclick={() => rule.conditions.splice(index, 1)}
						data-testid="rule-remove"><X class="size-4" aria-hidden="true" /></button
					>
				</li>
			{/each}
			{#if loading && rule.conditions.length === 0}
				<li class="grid grid-cols-[minmax(0,1fr)_2.75rem] gap-2 sm:grid-cols-[9.5rem_minmax(0,1fr)_2.75rem]" aria-hidden="true" data-testid="rule-skeleton">
					<div class="bg-muted h-11 animate-pulse rounded-lg"></div>
					<div class="bg-muted h-11 animate-pulse rounded-lg max-sm:col-span-2 max-sm:row-start-2"></div>
					<div class="bg-muted size-11 animate-pulse rounded-lg max-sm:col-start-2 max-sm:row-start-1"></div>
				</li>
			{/if}
		</ul>
		{#if rule.conditions.length < 20}
			<Button type="button" variant="outline" class="mt-3 min-h-11" onclick={() => rule.conditions.push({ type: 'sender', value: '' })} data-testid="rule-add">{tx('dms.sources.rule.add')}</Button>
		{/if}

		<div class="mt-3 text-sm" aria-live="polite" data-testid="rule-folders-state">
			{#if loading}
				<p class="text-muted-foreground">{tx('dms.sources.folder.loading')}</p>
			{:else if loadError}
				<p class="text-destructive">{tx('dms.sources.folder.failed')} {loadError}</p>
				<Button type="button" variant="outline" class="mt-2 min-h-11" disabled={!connected} onclick={load} data-testid="rule-folders-load">{tx('dms.sources.folder.retry')}</Button>
			{:else if !server}
				<p class="text-muted-foreground">{tx('dms.sources.folder.needConnection')}</p>
				<Button type="button" variant="outline" class="mt-2 min-h-11" disabled={!connected} onclick={load} data-testid="rule-folders-load">{tx('dms.sources.folder.load')}</Button>
			{:else if hasFlag}
				<p class="text-muted-foreground" data-testid="rule-colors">{tx(server.colors ? 'dms.sources.rule.colors' : 'dms.sources.rule.noColors')}</p>
			{/if}
		</div>
	{/if}

	<div class="bg-ui-accent-soft mt-3 rounded-lg px-3 py-2.5 text-sm break-words" aria-live="polite" data-testid="rule-sentence">{ruleSentence(mail.body_mode, rule, label)}</div>
	{#if mail.body_mode !== 'never'}
		<div class="text-muted-foreground mt-2 space-y-1 text-xs" data-testid="rule-notes">
			{#if mail.body_mode === 'rules' && rule.conditions.length > 0}
				<p>{usesOwnFolders ? tx('dms.sources.rule.scope', { folders: ownFolders.join(', ') }) : tx('dms.sources.rule.scopeFolder')}</p>
			{/if}
			{#if filtered}<p>{tx('dms.sources.rule.filters')}</p>{/if}
			{#if mail.keep_mail !== 'never'}<p>{tx('dms.sources.rule.noDouble')}</p>{/if}
		</div>
	{/if}
	{#if mail.body_mode === 'rules'}
		<label class="mt-3 flex min-h-11 items-start gap-2.5 text-sm">
			<input type="checkbox" class="mt-0.5 size-5 shrink-0" bind:checked={includeExisting} aria-describedby="rule-existing-hint" data-testid="rule-existing" />
			<span>{tx('dms.sources.rule.existing')}<span id="rule-existing-hint" class="text-muted-foreground block text-xs">{tx('dms.sources.rule.existingHint')}</span></span>
		</label>
	{/if}
</section>
