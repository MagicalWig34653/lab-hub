<script lang="ts">
	import { ApiError, dmsSourcesApi, type DmsSource } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import MailFolderSettings from './MailFolderSettings.svelte';
	import Switch from './Switch.svelte';
	import { emptyMailbox, everyKeys, folderLabel, folderSummary, hasFolders, intervals, mailboxConfig, mailboxFromSource, mailboxProblems, maxFolders, newFolder, serverConfig } from './mailbox';
	import { fieldErrorKey, sourceErrorKey } from './sources';

	/** Connect a mailbox once, then say per folder what comes in. The password is write only: an empty field keeps the stored one. */
	let {
		tenant,
		source,
		onsaved,
		oncancel,
		ondeleted
	}: { tenant: string; source: DmsSource | null; onsaved: (saved: DmsSource) => void; oncancel: () => void; ondeleted: () => void } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;
	// svelte-ignore state_referenced_locally
	const editing = source !== null;
	// svelte-ignore state_referenced_locally
	const oldForm = source !== null && !hasFolders(source);

	// svelte-ignore state_referenced_locally
	const box = $state(source ? mailboxFromSource(source) : emptyMailbox());
	let folders = $state<string[]>([]);
	let keywords = $state(false);
	let connected = $state(editing);
	let changing = $state(!editing);
	let connecting = $state(false);
	let connectError = $state<string | null>(null);
	// svelte-ignore state_referenced_locally
	let open = $state(source ? 0 : -1);
	let busy = $state(false);
	let error = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let submitted = $state(false);
	let asking = $state(false);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);

	/** What the server needs to look into the mailbox: as typed, or the stored password of this source. */
	function loginNow() {
		return { ...serverConfig(box), ...(source ? { source: source.id } : {}), ...(box.password ? { password: box.password } : {}) };
	}
	// only what "Connect" checked goes to the preview, not every keystroke in the fields above
	// svelte-ignore state_referenced_locally
	let login = $state(loginNow());

	const problems = $derived(mailboxProblems(box, editing));
	const free = $derived(folders.filter((name) => !box.folders.some((f) => f.path === name)));

	async function connect() {
		connecting = true;
		connectError = null;
		const next = loginNow();
		try {
			const result = await dmsSourcesApi.mailFolders(tenantId, next);
			if (!result.ok) {
				connectError = tx(sourceErrorKey(result.error ?? ''), { code: result.error ?? '' });
				return;
			}
			folders = (result.folders ?? []).map((f) => f.name);
			keywords = !!result.colors;
			login = next;
			connected = true;
			changing = false;
			if (!box.name.trim()) box.name = box.username;
			if (!box.folders.length && folders.length) {
				box.folders.push(newFolder(folders[0]));
				open = 0;
			}
		} catch (e) {
			if (e instanceof ApiError && e.code === 'validation_failed') connectError = e.fieldErrors.map((f) => tx(fieldErrorKey(f.field === 'password' || f.field.includes('.') ? f.field : `config.${f.field}`, f.code), { field: f.field })).join(' ');
			else connectError = errorMessage(e);
		} finally {
			connecting = false;
		}
	}
	// svelte-ignore state_referenced_locally
	if (editing) void connect();

	/** Enter in a login field connects; it must not save a mailbox that was not tried. */
	function connectOnEnter(event: KeyboardEvent) {
		if (event.key !== 'Enter') return;
		event.preventDefault();
		if (box.host.trim() && box.username.trim() && (editing || box.password)) void connect();
	}

	function addFolder(select: HTMLSelectElement) {
		if (!select.value) return;
		box.folders.push(newFolder(select.value));
		open = box.folders.length - 1;
		select.value = '';
	}
	function removeFolder(i: number) {
		box.folders.splice(i, 1);
		open = -1;
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		error = null;
		fieldErrors = [];
		if (problems.length > 0) {
			const first = box.folders.findIndex((f) => problems.some((p) => p.folder === f.path));
			if (first >= 0) open = first;
			return;
		}
		busy = true;
		try {
			const common = { name: box.name.trim(), config: mailboxConfig(box), enabled: box.enabled };
			const saved = source
				? await dmsSourcesApi.update(tenantId, source.id, { ...common, ...(box.password ? { password: box.password } : {}) })
				: await dmsSourcesApi.create(tenantId, { kind: 'mail', ...common, password: box.password });
			box.password = '';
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

	async function remove() {
		if (!source) return;
		deleteBusy = true;
		deleteError = null;
		try {
			await dmsSourcesApi.remove(tenantId, source.id);
			asking = false;
			ondeleted();
		} catch (e) {
			deleteError = errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}

	const select = 'border-input bg-background min-h-11 rounded-md border px-2 text-sm';
	const card = 'bg-card rounded-[10px] border p-4';
</script>

<Button type="button" variant="link" class="h-auto min-h-11 px-0" onclick={oncancel} data-testid="source-back">‹ {tx('dms.sources.title')}</Button>
<PageHeader title={source ? source.name : tx('dms.mailbox.connectTitle')} lead={tx(connected ? 'dms.mailbox.lead' : 'dms.mailbox.leadConnect')} />
<ErrorBanner message={error} />

<form onsubmit={save} class="space-y-4" novalidate data-testid="source-form">
	{#if oldForm}<p class="bg-muted rounded-md p-3 text-sm" data-testid="source-old-form">{tx('dms.mailbox.oldForm')}</p>{/if}

	<section class={card} aria-labelledby="mailbox-title">
		<div class="flex flex-wrap items-center justify-between gap-2">
			<div class="min-w-0">
				<h2 id="mailbox-title" class="text-base font-medium">{tx('dms.mailbox.mailbox')}</h2>
				{#if !changing}
					<p class="text-muted-foreground text-sm break-all" data-testid="source-connection">
						{tx('dms.mailbox.userOn', { user: box.username, host: box.host })}{#if connected && !connecting && !connectError}{' · '}{tx('dms.mailbox.connected')}{/if}
					</p>
				{/if}
			</div>
			{#if !changing}<Button type="button" variant="outline" class="min-h-11" onclick={() => (changing = true)} data-testid="source-change">{tx('dms.mailbox.change')}</Button>{/if}
		</div>
		{#if changing}
			<!-- svelte-ignore a11y_no_static_element_interactions -->
			<div class="mt-3 grid gap-3 sm:grid-cols-2" onkeydown={connectOnEnter}>
				<label class="block text-sm"><span class="mb-1 block">{tx('dms.sources.name')}</span><Input class="min-h-11" bind:value={box.name} maxlength={100} data-testid="source-name" /></label>
				<label class="block text-sm"><span class="mb-1 block">{tx('dms.mailbox.user')}</span><Input class="min-h-11" bind:value={box.username} maxlength={256} autocomplete="off" autocapitalize="none" spellcheck="false" inputmode="email" placeholder="name@example.org" data-testid="source-username" /></label>
				<label class="block text-sm">
					<span class="mb-1 block">{tx('dms.sources.password')}</span>
					<Input type="password" class="min-h-11" bind:value={box.password} maxlength={512} autocomplete="new-password" placeholder={editing ? tx('dms.mailbox.passwordKept') : ''} data-testid="source-password" />
				</label>
				<label class="block text-sm"><span class="mb-1 block">{tx('dms.mailbox.server')}</span><Input class="min-h-11" bind:value={box.host} maxlength={253} autocomplete="off" autocapitalize="none" spellcheck="false" inputmode="url" placeholder="imap.example.org" data-testid="source-host" /></label>
				<label class="block text-sm"><span class="mb-1 block">{tx('dms.sources.port')}</span><Input class="min-h-11" inputmode="numeric" bind:value={box.port} data-testid="source-port" /></label>
			</div>
			<p class="text-muted-foreground mt-2 mb-3 text-xs">{tx('dms.mailbox.passwordHint')}</p>
			<Button type="button" variant={connected ? 'outline' : 'default'} class="min-h-11" disabled={connecting || !box.host.trim() || !box.username.trim() || (!editing && !box.password)} onclick={connect} data-testid="source-connect">
				{tx(connecting ? 'dms.mailbox.connecting' : 'dms.mailbox.connect')}
			</Button>
		{/if}
		{#if connecting && !changing}<p role="status" class="text-muted-foreground mt-2 text-sm">{tx('dms.mailbox.connecting')}</p>{/if}
		{#if connectError}<p role="alert" class="text-destructive mt-2 text-sm" data-testid="source-connect-error">{connectError}</p>{/if}
	</section>

	{#if connected}
		<section class={card} aria-labelledby="folders-title">
			<h2 id="folders-title" class="text-base font-medium">{tx('dms.mailbox.folders')}</h2>
			<p class="text-muted-foreground mb-2 text-sm">{tx('dms.mailbox.foldersHint')}</p>
			{#each box.folders as folder, i (folder.path)}
				<div class="border-border border-t" data-testid="source-folder" data-folder={folder.path}>
					<button type="button" class="focus-visible:ring-ring flex min-h-14 w-full items-center gap-3 rounded-md py-2 text-left outline-none focus-visible:ring-2" aria-expanded={open === i} onclick={() => (open = open === i ? -1 : i)} data-testid="folder-toggle">
						<span class="min-w-0 flex-1">
							<span class="block text-sm font-semibold break-words">{folderLabel(folder.path)}</span>
							<span class="text-muted-foreground block text-xs">{folderSummary(folder, i18n.locale)}</span>
						</span>
						<span aria-hidden="true" class="text-muted-foreground transition-transform motion-reduce:transition-none {open === i ? 'rotate-180' : ''}">⌄</span>
					</button>
					{#if open === i}
						<MailFolderSettings tenant={tenantId} bind:folder={box.folders[i]} targets={folders.filter((name) => name !== folder.path)} {keywords} {login} onremove={() => removeFolder(i)} />
					{/if}
				</div>
			{/each}
			{#if free.length && box.folders.length < maxFolders}
				<select class="{select} mt-3 w-full max-w-72" aria-label={tx('dms.mailbox.addFolder')} onchange={(e) => addFolder(e.currentTarget)} data-testid="source-add-folder">
					<option value="">{tx('dms.mailbox.addFolder')} …</option>
					{#each free as name (name)}<option value={name}>{folderLabel(name)}</option>{/each}
				</select>
			{/if}
		</section>

		<section class={card} aria-labelledby="fetch-title">
			<h2 id="fetch-title" class="text-base font-medium">{tx('dms.mailbox.fetch')}</h2>
			<div class="flex min-h-12 items-center justify-between gap-3 text-sm"><span>{tx('dms.mailbox.automatic')}</span><Switch bind:checked={box.enabled} label={tx('dms.mailbox.automatic')} testid="source-automatic" /></div>
			{#if box.enabled}
				<label class="flex min-h-12 flex-wrap items-center justify-between gap-3 text-sm">
					<span>{tx('dms.mailbox.howOften')}</span>
					<select class={select} bind:value={box.interval} data-testid="source-interval">
						{#if !intervals.includes(box.interval)}<option value={box.interval}>{tx('dms.mailbox.everySeconds', { count: box.interval })}</option>{/if}
						{#each intervals as seconds (seconds)}<option value={seconds}>{tx(everyKeys[seconds])}</option>{/each}
					</select>
				</label>
			{/if}
		</section>
	{/if}

	{#if submitted && problems.length}
		<div role="alert"><ul class="text-destructive list-disc pl-5 text-sm" data-testid="source-problems">
			{#each problems as p (p.key + (p.folder ?? ''))}<li>{p.folder ? `${folderLabel(p.folder)}: ` : ''}{tx(p.key)}</li>{/each}
		</ul></div>
	{/if}
	{#if fieldErrors.length}
		<div role="alert"><ul class="text-destructive list-disc pl-5 text-sm" data-testid="source-field-errors">
			{#each fieldErrors as fe (fe.field + fe.code)}<li data-field={fe.field}>{tx(fieldErrorKey(fe.field, fe.code), { field: fe.field })}</li>{/each}
		</ul></div>
	{/if}

	<div class="flex flex-wrap items-center gap-2">
		{#if connected}<Button type="submit" class="min-h-11" disabled={busy} data-testid="source-save">{tx(busy ? 'dms.mailbox.saving' : 'dms.mailbox.save')}</Button>{/if}
		<Button type="button" variant="outline" class="min-h-11" onclick={oncancel} data-testid="source-cancel">{tx('common.cancel')}</Button>
		{#if source}<Button type="button" variant="ghost" class="text-destructive ml-auto min-h-11" onclick={() => ((asking = true), (deleteError = null))} data-testid="source-delete">{tx('dms.sources.delete')}</Button>{/if}
	</div>
</form>

<ConfirmDialog open={asking} title={tx('dms.sources.delete')} confirmLabel={tx('dms.sources.delete')} destructive busy={deleteBusy} error={deleteError} testid="mailbox-delete-dialog" onconfirm={remove} oncancel={() => (asking = false)}>
	<p>{tx('dms.sources.deleteText', { name: source?.name ?? '' })}</p>
</ConfirmDialog>
