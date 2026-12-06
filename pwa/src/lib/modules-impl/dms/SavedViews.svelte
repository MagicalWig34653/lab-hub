<script lang="ts">
	import Bookmark from '@lucide/svelte/icons/bookmark';
	import { dmsApi, type DmsSavedView, type DmsSavedViewFilter } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { sameFilter, viewHref } from './views';

	/** WP-PA5: the user's saved views as a row of chips above the filters; saving stores the current URL filters under a name. */
	let { tenant, current, canSave }: { tenant: string; current: DmsSavedViewFilter; canSave: boolean } = $props();

	let views = $state<DmsSavedView[]>([]);
	let loaded = $state(false);
	let error = $state<string | null>(null);
	let notice = $state<string | null>(null);
	let saving = $state(false);
	let formOpen = $state(false);
	let name = $state('');
	let nameInput = $state<HTMLInputElement | null>(null);
	let toDelete = $state<DmsSavedView | null>(null);
	let deleting = $state(false);
	let deleteError = $state<string | null>(null);

	const active = $derived(views.find((v) => sameFilter(v.filter, current)) ?? null);

	async function load() {
		try {
			views = (await dmsApi.views(tenant)).items;
			error = null;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			loaded = true;
		}
	}
	void load();

	function openForm() {
		formOpen = true;
		notice = null;
		name = '';
		queueMicrotask(() => nameInput?.focus());
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!name.trim()) return;
		saving = true;
		error = null;
		try {
			const view = await dmsApi.createView(tenant, name.trim(), current);
			formOpen = false;
			notice = tx('dms.views.saved', { name: view.name });
			await load();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	async function remove() {
		if (!toDelete) return;
		deleting = true;
		deleteError = null;
		try {
			await dmsApi.deleteView(tenant, toDelete.id);
			notice = tx('dms.views.deleted', { name: toDelete.name });
			toDelete = null;
			await load();
		} catch (e) {
			deleteError = errorMessage(e);
		} finally {
			deleting = false;
		}
	}

	const chipClass =
		'hover:bg-muted aria-[current=page]:bg-ui-accent-soft aria-[current=page]:text-ui-accent-ink aria-[current=page]:border-ui-accent focus-visible:ring-ring/50 inline-flex min-h-8 shrink-0 items-center gap-1.5 rounded-full border px-3 py-1 text-[13px] font-medium whitespace-nowrap focus-visible:ring-3 focus-visible:outline-none';
</script>

<div class="space-y-2" data-testid="dms-views">
	<div class="flex flex-wrap items-center gap-2">
		<span class="text-muted-foreground inline-flex items-center gap-1.5 text-xs font-medium" id="dms-views-label">
			<Bookmark class="size-3.5" aria-hidden="true" />{tx('dms.views.label')}
		</span>
		<nav aria-labelledby="dms-views-label" class="flex max-w-full gap-2 overflow-x-auto py-0.5">
			{#each views as view (view.id)}
				<a href={viewHref(view.filter)} class={chipClass} aria-current={active?.id === view.id ? 'page' : undefined} data-testid="dms-view">{view.name}</a>
			{/each}
		</nav>
		{#if active}
			<Button
				type="button"
				variant="ghost"
				size="sm"
				class="text-muted-foreground"
				onclick={() => ((toDelete = active), (deleteError = null))}
				data-testid="dms-view-delete"
			>
				{tx('dms.views.delete', { name: active.name })}
			</Button>
		{/if}
		{#if loaded && views.length === 0 && !error}
			<span class="text-muted-foreground text-xs" data-testid="dms-views-empty">{tx('dms.views.empty')}</span>
		{/if}
		{#if canSave && !active && !formOpen}
			<Button type="button" variant="outline" size="sm" onclick={openForm} data-testid="dms-view-save">{tx('dms.views.save')}</Button>
		{/if}
	</div>
	{#if formOpen}
		<form class="flex flex-wrap items-end gap-2" onsubmit={save} data-testid="dms-view-form">
			<label class="min-w-48 flex-1 text-sm">
				<span class="mb-1 block">{tx('dms.views.name')}</span>
				<Input bind:ref={nameInput} bind:value={name} maxlength={100} required data-testid="dms-view-name" />
			</label>
			<Button type="submit" disabled={saving || !name.trim()} data-testid="dms-view-submit">{tx('dms.views.submit')}</Button>
			<Button type="button" variant="ghost" onclick={() => (formOpen = false)}>{tx('common.cancel')}</Button>
		</form>
	{/if}
	<ErrorBanner message={error} />
	{#if notice}<p role="status" class="text-muted-foreground text-xs" data-testid="dms-views-notice">{notice}</p>{/if}
</div>

<ConfirmDialog
	open={toDelete !== null}
	title={toDelete ? tx('dms.views.deleteTitle', { name: toDelete.name }) : ''}
	confirmLabel={tx('dms.views.deleteConfirm')}
	busy={deleting}
	error={deleteError}
	destructive
	testid="dms-view-delete-dialog"
	onconfirm={remove}
	oncancel={() => (toDelete = null)}
>
	<p class="text-muted-foreground text-sm">{tx('dms.views.deleteBody')}</p>
</ConfirmDialog>
