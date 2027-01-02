<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { dmsSourcesApi, type DmsSource } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { P } from './permissions';
	import ServerPath from './ServerPath.svelte';
	import SourceEditor from './SourceEditor.svelte';
	import MailboxEditor from './MailboxEditor.svelte';
	import { folderLabel, folderSummary, mailboxFromSource } from './mailbox';
	import { serverPath, sourceErrorKey, statKeys, type SourceKind } from './sources';

	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const canManage = $derived(workspace.can(P.sourceManage));

	let sources = $state<DmsSource[]>([]);
	let loading = $state(true);
	let error = $state<string | null>(null);
	/** `undefined`: list; otherwise the editor (new: `source` null). */
	let editing = $state<{ kind: SourceKind; source: DmsSource | null } | undefined>(undefined);
	let saved = $state<string | null>(null);
	let busyId = $state<string | null>(null);
	/** What came in last, per mailbox; only for those who manage sources. */
	let logs = $state<Record<string, Awaited<ReturnType<typeof dmsSourcesApi.mailLog>>['entries']>>({});
	let notes = $state<Record<string, string>>({});
	let deleting = $state<DmsSource | null>(null);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);

	async function load() {
		loading = sources.length === 0;
		try {
			sources = (await dmsSourcesApi.list(tenantId)).items;
			error = null;
			if (canManage) for (const source of sources) if (source.kind === 'mail') void loadLog(source.id);
		} catch (e) {
			error = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	void load();

	let logFailed = $state<Record<string, boolean>>({});

	async function loadLog(id: string) {
		try {
			logs[id] = (await dmsSourcesApi.mailLog(tenantId, id)).entries;
			delete logFailed[id];
		} catch {
			delete logs[id];
			logFailed[id] = true;
		}
	}
	type Entry = NonNullable<(typeof logs)[string]>[number];
	function imported(entry: Entry): string {
		const parts: string[] = [];
		if (entry.mail_pdf) parts.push(tx('dms.mailbox.preview.mailPdf'));
		if (entry.pdfs) parts.push(tx(entry.pdfs === 1 ? 'dms.mailbox.preview.onePdf' : 'dms.mailbox.preview.pdfs', { count: entry.pdfs }));
		if (entry.images) parts.push(tx(entry.images === 1 ? 'dms.mailbox.preview.oneImage' : 'dms.mailbox.preview.images', { count: entry.images }));
		return parts.join(' + ') || tx('dms.mailbox.log.known');
	}

	function replace(next: DmsSource) {
		sources = sources.map((s) => (s.id === next.id ? next : s));
	}

	async function onSaved(next: DmsSource) {
		saved = next.name;
		editing = undefined;
		await load();
	}

	async function runNow(source: DmsSource) {
		busyId = source.id;
		error = null;
		try {
			replace(await dmsSourcesApi.run(tenantId, source.id));
			notes[source.id] = tx('dms.sources.runRequested');
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busyId = null;
		}
	}

	async function toggle(source: DmsSource) {
		busyId = source.id;
		error = null;
		try {
			replace(await dmsSourcesApi.update(tenantId, source.id, { enabled: !source.enabled }));
			delete notes[source.id];
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busyId = null;
		}
	}

	async function confirmDelete() {
		if (!deleting) return;
		deleteBusy = true;
		deleteError = null;
		try {
			await dmsSourcesApi.remove(tenantId, deleting.id);
			deleting = null;
			await load();
		} catch (e) {
			deleteError = errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}

	const folderPath = (source: DmsSource) => serverPath(tenantId, String((source.config as Record<string, unknown>).path ?? ''));
</script>

{#if editing?.kind === 'mail'}
	<MailboxEditor tenant={tenantId} source={editing.source} onsaved={onSaved} oncancel={() => (editing = undefined)} ondeleted={() => ((editing = undefined), void load())} />
{:else if editing !== undefined}
	<SourceEditor tenant={tenantId} source={editing.source} onsaved={onSaved} oncancel={() => (editing = undefined)} />
{:else}
	<PageHeader title={tx('dms.sources.title')} lead={tx('dms.sources.intro')} testid="sources-title">
		{#snippet actions()}
			<Button type="button" variant="outline" onclick={() => void load()} data-testid="source-refresh">{tx('dms.sources.refresh')}</Button>
			{#if canManage}
				<Button type="button" onclick={() => ((editing = { kind: 'mail', source: null }), (saved = null))} data-testid="source-new-mail">{tx('dms.sources.newMail')}</Button>
				<Button type="button" variant="outline" onclick={() => ((editing = { kind: 'folder', source: null }), (saved = null))} data-testid="source-new-folder">{tx('dms.sources.newFolder')}</Button>
			{/if}
		{/snippet}
	</PageHeader>
	<ErrorBanner message={error} />
	{#if saved}<p role="status" class="mb-3 text-sm" data-testid="source-saved">{tx('dms.sources.saved', { name: saved })}</p>{/if}

	{#if loading}
		<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
	{:else if sources.length === 0 && !error}
		<p class="panel text-muted-foreground text-center text-sm" data-testid="sources-empty">{tx('dms.sources.empty')}</p>
	{:else}
		<ul class="space-y-3" data-testid="sources-list">
			{#each sources as source (source.id)}
				<li class="bg-card rounded-[10px] border p-4" data-testid="source-row" data-enabled={source.enabled} data-kind={source.kind} data-status={source.last_status ?? 'none'}>
					<div class="flex flex-wrap items-start justify-between gap-3">
						<div>
							<h2 class="text-base font-medium">
								<span data-testid="source-row-name">{source.name}</span>
								<span class="text-muted-foreground ml-2 text-xs font-normal">{tx(source.kind === 'mail' ? 'dms.sources.kind.mail' : 'dms.sources.kind.folder')}</span>
							</h2>
							{#if source.kind === 'folder'}
								<ServerPath label={tx('dms.serverPath.consume')} path={folderPath(source)} />
							{:else}
								<p class="text-muted-foreground text-xs break-all" data-testid="source-summary">{tx('dms.mailbox.userOn', { user: mailboxFromSource(source).username, host: mailboxFromSource(source).host })}</p>
								{#if source.rule_waiting}<p class="mt-1 text-sm" data-testid="source-rule-waiting">{tx('dms.sources.rule.waiting')}</p>{/if}
							{/if}
							<p class="mt-1 text-sm" data-testid="source-enabled-state">{tx(source.enabled ? 'dms.sources.enabled' : 'dms.sources.disabled')}</p>
						</div>
						{#if canManage}
							<div class="flex flex-wrap gap-2">
								<Button type="button" size="sm" variant="outline" disabled={busyId === source.id || !source.enabled} onclick={() => runNow(source)} data-testid="source-run">{tx('dms.sources.run')}</Button>
								{#if source.kind === 'folder'}
								<Button type="button" size="sm" variant="outline" disabled={busyId === source.id} onclick={() => toggle(source)} data-testid="source-toggle">
									{tx(source.enabled ? 'dms.sources.disable' : 'dms.sources.enable')}
								</Button>
								{/if}
								<Button type="button" size="sm" variant="outline" onclick={() => ((editing = { kind: source.kind, source }), (saved = null))} data-testid="source-edit">{tx('dms.sources.edit')}</Button>
								{#if source.kind === 'folder'}
									<Button type="button" size="sm" variant="outline" onclick={() => ((deleting = source), (deleteError = null))} data-testid="source-delete">{tx('dms.sources.delete')}</Button>
								{/if}
							</div>
						{/if}
					</div>

					{#if source.kind === 'mail'}
						<ul class="mt-2 space-y-1" data-testid="source-folders">
							{#each mailboxFromSource(source).folders as folder (folder.path)}
								<li class="text-sm"><span class="font-medium break-words">{folderLabel(folder.path)}</span> <span class="text-muted-foreground block text-xs">{folderSummary(folder, i18n.locale)}</span></li>
							{/each}
						</ul>
					{/if}

					<dl class="mt-2 grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
						<dt class="text-muted-foreground">{tx('dms.sources.lastRun')}</dt>
						<dd data-testid="source-last-run">
							{#if source.last_run_at}
								{formatDateTime(source.last_run_at, i18n.locale)}
								·
								<span data-testid="source-last-status">{tx(source.last_status === 'ok' ? 'dms.sources.status.ok' : 'dms.sources.status.error')}</span>
							{:else}
								{tx('dms.sources.neverRun')}
							{/if}
						</dd>
						<dt class="text-muted-foreground">{tx('dms.sources.runs')}</dt>
						<dd>{source.runs}</dd>
						{#if source.last_stats}
							<dt class="text-muted-foreground">{tx('dms.sources.lastStats')}</dt>
							<dd data-testid="source-stats">
								{#each statKeys[source.kind] as stat (stat.key)}
									{#if stat.key in source.last_stats}<span class="mr-3 inline-block">{tx(stat.label, { count: source.last_stats[stat.key] })}</span>{/if}
								{/each}
							</dd>
						{/if}
					</dl>

					{#if source.last_error}
						<p role="alert" class="text-destructive mt-2 text-sm" data-testid="source-error" data-code={source.last_error}>{tx(sourceErrorKey(source.last_error), { code: source.last_error, path: folderPath(source) ?? '' })}</p>
					{/if}
					{#if notes[source.id]}<p role="status" class="mt-2 text-sm" data-testid="source-note">{notes[source.id]}</p>{/if}
					{#if logFailed[source.id]}
						<p role="alert" class="text-destructive mt-3 text-sm" data-testid="source-log-error">
							{tx('dms.mailbox.log.loadFailed')}
							<Button type="button" size="sm" variant="outline" class="min-h-11" onclick={() => loadLog(source.id)}>{tx('dms.mailbox.log.retry')}</Button>
						</p>
					{/if}
					{#if source.kind === 'mail' && logs[source.id]?.length}
						<h3 class="mt-3 text-sm font-semibold">{tx('dms.mailbox.log.title')}</h3>
						<ul class="divide-border divide-y" data-testid="source-log">
							{#each logs[source.id] ?? [] as entry, i (i)}
								<li class="grid grid-cols-[1fr_auto] items-center gap-x-3 py-2 text-sm" data-testid="source-log-entry" data-failed={!!entry.error}>
									<span class="font-medium break-words">{entry.subject || tx('dms.mailbox.noSubject')}</span>
									<span class="text-right">
										{#if entry.error}
											<Button type="button" size="sm" variant="outline" class="min-h-11" disabled={busyId === source.id || !source.enabled} onclick={() => runNow(source)} data-testid="source-retry">{tx('dms.mailbox.log.retry')}</Button>
										{:else}
											{imported(entry)}
										{/if}
									</span>
									<span class="text-muted-foreground col-span-2 text-xs break-words">{[entry.sender, tx('dms.mailbox.log.from', { folder: folderLabel(entry.folder) }), formatDateTime(entry.at, i18n.locale)].filter(Boolean).join(', ')}</span>
									{#if entry.error}<span class="text-destructive col-span-2 text-xs">{tx('dms.mailbox.log.failed')} {tx(sourceErrorKey(entry.error), { code: entry.error, path: '' })}</span>{/if}
								</li>
							{/each}
						</ul>
					{/if}
					{#if source.kind === 'folder'}
						<p class="text-muted-foreground mt-2 text-xs">{tx('dms.sources.folderTestNote')}</p>
					{/if}
				</li>
			{/each}
		</ul>
	{/if}
{/if}

<ConfirmDialog
	open={deleting !== null}
	title={tx('dms.sources.delete')}
	confirmLabel={tx('dms.sources.delete')}
	destructive
	busy={deleteBusy}
	error={deleteError}
	testid="source-delete-dialog"
	onconfirm={confirmDelete}
	oncancel={() => (deleting = null)}
>
	<p>{tx('dms.sources.deleteText', { name: deleting?.name ?? '' })}</p>
</ConfirmDialog>
