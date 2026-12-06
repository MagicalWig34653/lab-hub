<script lang="ts">
	import { dmsApi, type DmsBulkResult, type DmsBulkTarget } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import type { Masters } from './masters';
	import { bulkOutcome, bulkPayload, type BulkChoice } from './views';

	/**
	 * WP-PA5: bulk edit of the selected documents (type, correspondent, add/remove one tag) and bulk trash. Each document is sent with
	 * its rev; documents changed in the meantime are skipped by the server and stay selected so the user can look at them again.
	 */
	let {
		tenant,
		selected,
		masters,
		canTrash,
		ondone,
		onclear
	}: {
		tenant: string;
		selected: DmsBulkTarget[];
		masters: Masters;
		canTrash: boolean;
		/** Called after a request with the IDs that were skipped (they stay selected) and a message for the status line. */
		ondone: (skipped: string[], message: string) => void;
		onclear: () => void;
	} = $props();

	let choice = $state<BulkChoice>({ type: 'keep', corr: 'keep', addTag: '', removeTag: '' });
	let busy = $state(false);
	let error = $state<string | null>(null);
	let trashOpen = $state(false);
	let reason = $state('');
	let trashError = $state<string | null>(null);

	const payload = $derived(bulkPayload(choice));
	const count = $derived(selected.length);

	function message(r: DmsBulkResult, kind: 'edit' | 'trash'): string {
		const o = bulkOutcome(r);
		if (o.skipped.length > 0) return tx('dms.bulk.partial', { updated: o.updated, count: o.total, skipped: o.skipped.length });
		if (kind === 'trash') return tx(o.updated === 1 ? 'dms.bulk.trashedOne' : 'dms.bulk.trashedMany', { count: o.updated });
		return tx(o.updated === 1 ? 'dms.bulk.doneOne' : 'dms.bulk.doneMany', { count: o.updated });
	}

	async function apply() {
		if (!payload) return;
		busy = true;
		error = null;
		try {
			const r = await dmsApi.bulkEdit(tenant, selected, payload);
			choice = { type: 'keep', corr: 'keep', addTag: '', removeTag: '' };
			ondone(bulkOutcome(r).skipped, message(r, 'edit'));
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	async function trash() {
		if (!reason.trim()) return;
		busy = true;
		trashError = null;
		try {
			const r = await dmsApi.bulkTrash(tenant, selected, reason.trim());
			trashOpen = false;
			reason = '';
			ondone(bulkOutcome(r).skipped, message(r, 'trash'));
		} catch (e) {
			trashError = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	const selectClass = 'border-input bg-background h-9 w-full rounded-lg border px-2 text-sm';
</script>

<section aria-labelledby="dms-bulk-title" class="border-ui-accent bg-background space-y-3 rounded-lg border p-3 shadow-sm" data-testid="dms-bulk">
	<div class="flex flex-wrap items-center gap-2">
		<h3 id="dms-bulk-title" class="text-sm font-semibold" data-testid="dms-bulk-count">{tx('dms.bulk.selected', { count })}</h3>
		<Button type="button" variant="ghost" size="sm" class="ml-auto" onclick={onclear} data-testid="dms-bulk-clear">{tx('dms.bulk.deselect')}</Button>
	</div>
	<div class="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.bulk.type')}</span>
			<select class={selectClass} bind:value={choice.type} data-testid="dms-bulk-type">
				<option value="keep">{tx('dms.bulk.keep')}</option>
				<option value="clear">{tx('dms.bulk.clear')}</option>
				{#each masters.types as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
			</select>
		</label>
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.bulk.correspondent')}</span>
			<select class={selectClass} bind:value={choice.corr} data-testid="dms-bulk-corr">
				<option value="keep">{tx('dms.bulk.keep')}</option>
				<option value="clear">{tx('dms.bulk.clear')}</option>
				{#each masters.contacts as c (c.id)}<option value={c.id}>{c.name}</option>{/each}
			</select>
		</label>
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.bulk.addTag')}</span>
			<select class={selectClass} bind:value={choice.addTag} data-testid="dms-bulk-add-tag">
				<option value="">{tx('dms.bulk.keep')}</option>
				{#each masters.tags.filter((t) => t.id !== choice.removeTag) as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
			</select>
		</label>
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.bulk.removeTag')}</span>
			<select class={selectClass} bind:value={choice.removeTag} data-testid="dms-bulk-remove-tag">
				<option value="">{tx('dms.bulk.keep')}</option>
				{#each masters.tags.filter((t) => t.id !== choice.addTag) as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
			</select>
		</label>
	</div>
	<div class="flex flex-wrap items-center gap-2">
		<Button type="button" disabled={busy || !payload} onclick={apply} data-testid="dms-bulk-apply">{tx('dms.bulk.apply')}</Button>
		{#if canTrash}
			<Button type="button" variant="outline" class="text-destructive" disabled={busy} onclick={() => ((trashOpen = true), (trashError = null))} data-testid="dms-bulk-trash">
				{tx('dms.bulk.trash')}
			</Button>
		{/if}
		{#if !payload}<span class="text-muted-foreground text-xs">{tx('dms.bulk.hint')}</span>{/if}
	</div>
	<ErrorBanner message={error} />
</section>

<ConfirmDialog
	open={trashOpen}
	title={tx('dms.bulk.trashTitle')}
	confirmLabel={tx('dms.bulk.trashConfirm')}
	{busy}
	error={trashError}
	destructive
	testid="dms-bulk-trash-dialog"
	onconfirm={trash}
	oncancel={() => (trashOpen = false)}
>
	<p class="text-muted-foreground text-sm">{tx('dms.bulk.trashBody', { count })}</p>
	<label class="mt-3 block text-sm">
		<span class="mb-1 block">{tx('dms.bulk.trashReason')}</span>
		<Input bind:value={reason} maxlength={500} data-testid="dms-bulk-trash-reason" />
	</label>
</ConfirmDialog>
