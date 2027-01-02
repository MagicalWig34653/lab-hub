<script lang="ts">
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import FolderIcon from '@lucide/svelte/icons/folder';
	import FolderSearch from '@lucide/svelte/icons/folder-search';
	import Plus from '@lucide/svelte/icons/plus';
	import { untrack } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { dmsApi, type DmsAutoFolder, type DmsFolder } from '#lib/api/client';
	import ActionMenu, { type MenuAction } from '#lib/components/app/ActionMenu.svelte';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatNumber } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { folders } from './folders.svelte';
	import { addressOf } from './list-model';

	/** The folders in the sidebar (card 62A39513): the company's tree and the person's own automatic folders. */
	/** `onready`: the folders are there and have pushed down what follows them in the sidebar. */
	let { onready }: { onready?: () => void } = $props();
	$effect(() => {
		const tenant = workspace.activeId;
		if (tenant && workspace.can('dms.document.read')) untrack(() => void folders.load(tenant).then(() => onready?.()));
	});

	const manage = $derived(workspace.can('dms.folder.manage'));
	let opened = $state<Record<string, boolean>>({});
	const here = $derived(page.url.pathname === '/dms' ? page.url.searchParams : new URLSearchParams());
	const groupLabel = (id: string, by: string | null | undefined, group: { key: string; name?: string | null }) => {
		if (group.key === 'none') return tx('dms.all.noDate');
		if (by === 'month') return new Intl.DateTimeFormat(i18n.locale, { month: 'long', year: 'numeric' }).format(new Date(`${group.key}-01T12:00:00`));
		return group.name ?? group.key;
	};

	const childrenOf = (id: string | null) => folders.tree.filter((f) => (f.parent_id ?? null) === id).sort((a, b) => a.name.localeCompare(b.name));
	/** Rows of the tree that are visible with the current open folders. */
	const rows = $derived.by(() => {
		const out: { folder: DmsFolder; depth: number; children: boolean }[] = [];
		const walk = (parent: string | null, depth: number) => {
			for (const folder of childrenOf(parent)) {
				const children = folders.tree.some((f) => f.parent_id === folder.id);
				out.push({ folder, depth, children });
				if (opened[folder.id]) walk(folder.id, depth + 1);
			}
		};
		walk(null, 0);
		return out;
	});

	function toggleAuto(auto: DmsAutoFolder) {
		opened[auto.id] = !opened[auto.id];
		if (opened[auto.id]) void folders.loadGroups(auto.id).catch(() => (opened[auto.id] = false));
	}

	type Edit = { kind: 'new'; parent: DmsFolder | null } | { kind: 'rename'; folder: DmsFolder } | { kind: 'renameAuto'; auto: DmsAutoFolder };
	let editing = $state<Edit | null>(null);
	let name = $state('');
	let removing = $state<{ folder?: DmsFolder; auto?: DmsAutoFolder } | null>(null);
	let busy = $state(false);
	let error = $state<string | null>(null);

	function edit(next: Edit) {
		editing = next;
		error = null;
		name = next.kind === 'rename' ? next.folder.name : next.kind === 'renameAuto' ? next.auto.name : '';
	}

	async function run(action: () => Promise<unknown>, done: () => void) {
		busy = true;
		error = null;
		try {
			await action();
			done();
			await folders.refresh();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	function save() {
		const current = editing;
		const tenant = folders.tenant;
		const text = name.trim();
		if (!current || !tenant || !text) return;
		void run(
			() =>
				current.kind === 'new'
					? dmsApi.createFolder(tenant, text, current.parent?.id ?? null)
					: current.kind === 'rename'
						? dmsApi.renameFolder(tenant, current.folder.id, text)
						: dmsApi.updateAutoFolder(tenant, current.auto.id, { name: text }),
			() => {
				if (current.kind === 'new' && current.parent) opened[current.parent.id] = true;
				editing = null;
			}
		);
	}

	function remove() {
		const target = removing;
		const tenant = folders.tenant;
		if (!target || !tenant) return;
		void run(
			() => (target.folder ? dmsApi.deleteFolder(tenant, target.folder.id, target.folder.documents_total) : dmsApi.deleteAutoFolder(tenant, target.auto!.id)),
			() => {
				removing = null;
				const open = target.folder ? here.get('folder') === target.folder.id : here.get('auto') === target.auto!.id;
				if (open) void goto('/dms');
			}
		);
	}

	const folderActions = (folder: DmsFolder): MenuAction[] => [
		{ id: 'sub', label: tx('dms.folders.sub'), run: () => edit({ kind: 'new', parent: folder }) },
		{ id: 'rename', label: tx('dms.folders.rename'), run: () => edit({ kind: 'rename', folder }) },
		{ id: 'delete', label: tx('dms.folders.delete'), destructive: true, run: () => ((removing = { folder }), (error = null)) }
	];
	const autoActions = (auto: DmsAutoFolder): MenuAction[] => [
		{
			id: 'filter',
			label: tx('dms.folders.editFilter'),
			run: () => {
				const address = addressOf(auto.filter);
				address.set('edit', auto.id);
				void goto(`/dms?${address}`);
			}
		},
		{ id: 'rename', label: tx('dms.folders.rename'), run: () => edit({ kind: 'renameAuto', auto }) },
		{ id: 'delete', label: tx('dms.folders.delete'), destructive: true, run: () => ((removing = { auto }), (error = null)) }
	];

	function dropOn(event: DragEvent, folder: string) {
		const files = Array.from(event.dataTransfer?.files ?? []);
		if (!files.length || !workspace.can('dms.document.create')) return;
		event.preventDefault();
		event.stopPropagation();
		folders.dropped = { files, folder };
		void goto(`/dms?folder=${folder}`);
	}

	const linkClass = (active: boolean) =>
		`flex min-h-[38px] min-w-0 flex-1 items-center gap-2 rounded-lg px-2 py-1.5 text-sm font-medium max-lg:min-h-11 ${active ? 'nav-active font-semibold' : 'text-muted-foreground hover:bg-muted hover:text-foreground'}`;
	// With a mouse the menu takes the place of the count while the row is pointed at or focused; on touch it stands beside it.
	const overlay = 'shrink-0 lg:absolute lg:right-0 lg:opacity-0 lg:group-focus-within/row:opacity-100 lg:group-hover/row:opacity-100';
	const head = 'text-muted-foreground mt-3 flex items-center justify-between px-3 text-xs font-semibold';
	const chevron = 'text-muted-foreground hover:bg-muted flex size-6 shrink-0 items-center justify-center rounded-md max-lg:size-11';
</script>

{#snippet form()}
	<form
		class="flex flex-wrap gap-1 px-2 py-1"
		onsubmit={(e) => {
			e.preventDefault();
			save();
		}}
		data-testid="dms-folder-form"
	>
		<!-- svelte-ignore a11y_autofocus -->
		<Input class="min-w-0 flex-1" bind:value={name} maxlength={100} autofocus aria-label={tx('dms.folders.name')} onkeydown={(e: KeyboardEvent) => e.key === 'Escape' && (editing = null)} data-testid="dms-folder-name" />
		<Button type="submit" size="sm" disabled={busy || !name.trim()} data-testid="dms-folder-save">{tx('dms.folders.save')}</Button>
		<Button type="button" size="sm" variant="ghost" onclick={() => (editing = null)}>{tx('common.cancel')}</Button>
		{#if error}<p role="alert" class="text-destructive w-full text-xs">{error}</p>{/if}
	</form>
{/snippet}

{#if workspace.can('dms.document.read')}
	<div data-testid="dms-folders">
		<div class={head}>
			<span>{tx('dms.folders.title')}</span>
			{#if manage}
				<button type="button" class={chevron} aria-label={tx('dms.folders.new')} onclick={() => edit({ kind: 'new', parent: null })} data-testid="dms-folder-new"><Plus class="size-4" aria-hidden="true" /></button>
			{/if}
		</div>
		{#if editing?.kind === 'new' && !editing.parent}{@render form()}{/if}
		<ul class="space-y-0.5">
			{#each rows as { folder, depth, children } (folder.id)}
				<li style={`padding-left: ${depth * 0.75}rem`}>
					<div class="group/row relative flex items-center gap-0.5">
						{#if children}
							<button type="button" class={chevron} aria-expanded={!!opened[folder.id]} aria-label={tx(opened[folder.id] ? 'dms.folders.collapse' : 'dms.folders.expand', { name: folder.name })} onclick={() => (opened[folder.id] = !opened[folder.id])}>
								<ChevronRight class="size-3.5 {opened[folder.id] ? 'rotate-90' : ''}" aria-hidden="true" />
							</button>
						{:else}
							<span class="size-6 shrink-0 max-lg:size-11" aria-hidden="true"></span>
						{/if}
						<a href={`/dms?folder=${folder.id}`} class={linkClass(here.get('folder') === folder.id)} aria-current={here.get('folder') === folder.id ? 'page' : undefined} data-testid="dms-folder" ondragover={(e) => e.dataTransfer?.types.includes('Files') && e.preventDefault()} ondrop={(e) => dropOn(e, folder.id)}>
							<FolderIcon class="size-4 shrink-0" aria-hidden="true" />
							<span class="min-w-0 flex-1 truncate" title={folder.name}>{folder.name}</span>
							<span class="text-xs tabular-nums {manage ? 'lg:group-focus-within/row:invisible lg:group-hover/row:invisible' : ''}">{formatNumber(folder.documents_total, i18n.locale)}</span>
						</a>
						{#if manage}<div class={overlay}><ActionMenu label={tx('dms.folders.actions', { name: folder.name })} actions={folderActions(folder)} testid="dms-folder-actions" /></div>{/if}
					</div>
					{#if editing && ((editing.kind === 'new' && editing.parent?.id === folder.id) || (editing.kind === 'rename' && editing.folder.id === folder.id))}{@render form()}{/if}
				</li>
			{/each}
		</ul>
		{#if folders.loaded && !rows.length}<p class="text-muted-foreground px-3 py-1 text-xs">{tx('dms.folders.empty')}</p>{/if}

		<div class={head}><span>{tx('dms.folders.auto')}</span></div>
		<ul class="space-y-0.5">
			{#each folders.auto as auto (auto.id)}
				<li>
					<div class="group/row relative flex items-center gap-0.5">
						{#if auto.group_by}
							<button type="button" class={chevron} aria-expanded={!!opened[auto.id]} aria-label={tx(opened[auto.id] ? 'dms.folders.collapse' : 'dms.folders.expand', { name: auto.name })} onclick={() => toggleAuto(auto)}>
								<ChevronRight class="size-3.5 {opened[auto.id] ? 'rotate-90' : ''}" aria-hidden="true" />
							</button>
						{:else}
							<span class="size-6 shrink-0 max-lg:size-11" aria-hidden="true"></span>
						{/if}
						<a href={`/dms?auto=${auto.id}`} class={linkClass(here.get('auto') === auto.id && !here.get('group'))} aria-current={here.get('auto') === auto.id && !here.get('group') ? 'page' : undefined} data-testid="dms-view">
							<FolderSearch class="size-4 shrink-0" aria-hidden="true" />
							<span class="min-w-0 flex-1 truncate" title={auto.name}>{auto.name}</span>
						</a>
						<div class={overlay}><ActionMenu label={tx('dms.folders.actions', { name: auto.name })} actions={autoActions(auto)} testid="dms-view-actions" /></div>
					</div>
					{#if editing?.kind === 'renameAuto' && editing.auto.id === auto.id}{@render form()}{/if}
					{#if opened[auto.id]}
						<ul class="space-y-0.5 pl-9">
							{#each folders.groups[auto.id] ?? [] as group (group.key)}
								<li>
									<a href={`/dms?auto=${auto.id}&group=${group.key}`} class={linkClass(here.get('auto') === auto.id && here.get('group') === group.key)} data-testid="dms-view-group">
										<span class="min-w-0 flex-1 truncate">{groupLabel(auto.id, auto.group_by, group)}</span>
										<span class="text-xs tabular-nums">{formatNumber(group.documents, i18n.locale)}</span>
									</a>
								</li>
							{/each}
						</ul>
					{/if}
				</li>
			{/each}
		</ul>
		{#if folders.loaded && !folders.auto.length}<p class="text-muted-foreground px-3 py-1 text-xs" data-testid="dms-views-empty">{tx('dms.folders.autoEmpty')}</p>{/if}
	</div>

	<ConfirmDialog
		open={removing !== null}
		title={tx('dms.folders.deleteTitle', { name: removing?.folder?.name ?? removing?.auto?.name ?? '' })}
		confirmLabel={tx('dms.folders.delete')}
		{busy}
		{error}
		destructive
		testid="dms-folder-delete-dialog"
		onconfirm={remove}
		oncancel={() => (removing = null)}
	>
		<p class="text-muted-foreground text-sm">
			{removing?.folder ? tx('dms.folders.deleteBody', { count: formatNumber(removing.folder.documents_total, i18n.locale) }) : tx('dms.folders.deleteAutoBody')}
		</p>
	</ConfirmDialog>
{/if}
