<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { ApiError, dmsSourcesApi, type DmsSource } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import ServerPath from './ServerPath.svelte';
	import { createInput, emptyFolder, fieldErrorKey, folderConfig, folderFromSource, serverPath, validateFolder, type FolderDraft } from './sources';

	/** Create (`source` null) or edit a consume folder; mailboxes have `MailboxEditor`. */
	let {
		tenant,
		source,
		onsaved,
		oncancel
	}: { tenant: string; source: DmsSource | null; onsaved: (saved: DmsSource) => void; oncancel: () => void } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;
	// svelte-ignore state_referenced_locally
	const editing = source !== null;

	// svelte-ignore state_referenced_locally
	let name = $state(source?.name ?? '');
	// svelte-ignore state_referenced_locally
	let folder = $state<FolderDraft>(source ? folderFromSource(source) : emptyFolder());
	let busy = $state(false);
	let error = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let submitted = $state(false);

	const problems = $derived(validateFolder(folder, name));
	const has = (key: string) => submitted && problems.includes(key);
	const hasField = (field: string) => fieldErrors.some((f) => f.field === field);

	const problemText: Record<string, string> = {
		nameRequired: 'dms.sources.problem.nameRequired',
		pathRequired: 'dms.sources.problem.pathRequired',
		pathInvalid: 'dms.sources.problem.pathInvalid',
		folderIntervalInvalid: 'dms.sources.problem.folderIntervalInvalid',
		stableInvalid: 'dms.sources.problem.stableInvalid'
	};

	async function save(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		error = null;
		fieldErrors = [];
		if (problems.length > 0) return;
		busy = true;
		try {
			const saved = source
				? await dmsSourcesApi.update(tenantId, source.id, { name: name.trim(), config: folderConfig(folder) })
				: await dmsSourcesApi.create(tenantId, createInput(name, folder));
			onsaved(saved);
		} catch (e) {
			if (e instanceof ApiError && e.code === 'validation_failed' && e.fieldErrors.length > 0) fieldErrors = e.fieldErrors;
			else if (e instanceof ApiError && e.fieldErrors[0]?.code === 'source_limit') error = tx('dms.sources.limit', { max: e.fieldErrors[0].max ?? 50 });
			else if (e instanceof ApiError && e.code === 'conflict' && e.status === 409) error = tx('dms.sources.nameTaken');
			else error = errorMessage(e);
		} finally {
			busy = false;
		}
	}
</script>

<PageHeader title={tx(editing ? 'dms.sources.editFolder' : 'dms.sources.newFolder')} lead={tx('dms.sources.folderIntro')} testid="source-editor-title" />
<ErrorBanner message={error} />
{#if fieldErrors.length > 0}
	<div role="alert" data-testid="source-field-errors">
		<ul class="text-destructive mb-3 list-disc pl-5 text-sm">
			{#each fieldErrors as fe (fe.field + fe.code)}
				<li data-field={fe.field}>{tx(fieldErrorKey(fe.field, fe.code), { field: fe.field })}</li>
			{/each}
		</ul>
	</div>
{/if}
{#if submitted && problems.length > 0}
	<div role="alert" data-testid="source-problems">
		<ul class="text-destructive mb-3 list-disc pl-5 text-sm">
			{#each problems as p (p)}<li>{tx(problemText[p])}</li>{/each}
		</ul>
	</div>
{/if}

<form onsubmit={save} class="space-y-5" novalidate data-testid="source-form">
	<fieldset class="grid gap-3 sm:grid-cols-2">
		<legend class="mb-2 text-base font-medium">{tx('dms.sources.section.general')}</legend>
		<label class="block text-sm sm:col-span-2">
			<span class="mb-1 block">{tx('dms.sources.name')}</span>
			<Input bind:value={name} maxlength={100} aria-invalid={has('nameRequired')} data-testid="source-name" />
		</label>
	</fieldset>

		<fieldset class="grid gap-3 sm:grid-cols-2">
			<legend class="mb-2 text-base font-medium">{tx('dms.sources.section.folder')}</legend>
			<div class="text-sm sm:col-span-2">
				<label class="block">
					<span class="mb-1 block">{tx('dms.sources.path')}</span>
					<Input bind:value={folder.path} maxlength={200} autocapitalize="none" autocomplete="off" spellcheck={false} aria-invalid={has('pathRequired') || has('pathInvalid') || hasField('config.path')} data-testid="source-path" />
					<span class="text-muted-foreground mt-1 block text-xs">{tx('dms.sources.pathHint')}</span>
				</label>
				<ServerPath label={tx('dms.serverPath.consume')} path={serverPath(tenantId, folder.path)} />
			</div>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('dms.sources.intervalSeconds')}</span>
				<Input type="number" min="10" max="86400" bind:value={folder.interval_seconds} aria-invalid={has('folderIntervalInvalid')} data-testid="source-interval" />
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('dms.sources.stableSeconds')}</span>
				<Input type="number" min="0" max="3600" bind:value={folder.stable_seconds} aria-invalid={has('stableInvalid')} data-testid="source-stable" />
				<span class="text-muted-foreground mt-1 block text-xs">{tx('dms.sources.stableHint')}</span>
			</label>
		</fieldset>

	<div class="flex gap-2">
		<Button working={busy} failed={!!error || fieldErrors.length > 0} type="submit" disabled={busy} data-testid="source-save">{tx('dms.sources.save')}</Button>
		<Button type="button" variant="outline" onclick={oncancel} data-testid="source-cancel">{tx('common.cancel')}</Button>
	</div>
</form>
