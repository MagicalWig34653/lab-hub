<script lang="ts">
	import { dmsApi, type DmsBulkResult, type DmsBulkTarget } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import type { Masters } from './masters';
	import { bulkOutcome, bulkPayload, skippedSummary, type BulkChoice } from './views';

	/**
	 * WP-PA5: bulk edit of the selected documents (type, correspondent, add/remove one tag) and bulk trash. Each document is sent with
	 * its rev; documents changed in the meantime are skipped by the server and stay selected so the user can look at them again.
	 */
	let {
		tenant,
		selected,
		masters,
		canTrash,
		titleOf,
		ondone,
		onclear
	}: {
		tenant: string;
		selected: DmsBulkTarget[];
		masters: Masters;
		canTrash: boolean;
		/** Title of a document as the list showed it (to name skipped ones). */
		titleOf: (id: string) => string;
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
	let reasonInput = $state<HTMLInputElement | null>(null);
	let fieldsOpen = $state(false);

	const payload = $derived(bulkPayload(choice));
	const count = $derived(selected.length);

	function reasonOf(status: string): string {
		if (status === 'conflict') return tx('dms.bulk.reason.conflict');
		if (status === 'not_found') return tx('dms.bulk.reason.not_found');
		if (status === 'trashed') return tx('dms.bulk.reason.trashed');
		return tx('dms.bulk.reason.invalid');
	}

	function message(r: DmsBulkResult, kind: 'edit' | 'trash'): string {
		const o = bulkOutcome(r);
		if (o.skipped.length === 0) {
			if (kind === 'trash') return tx(o.updated === 1 ? 'dms.bulk.trashedOne' : 'dms.bulk.trashedMany', { count: o.updated });
			return tx(o.updated === 1 ? 'dms.bulk.doneOne' : 'dms.bulk.doneMany', { count: o.updated });
		}
		const names = skippedSummary(o.details, titleOf, reasonOf);
		const head = tx(kind === 'trash' ? 'dms.bulk.partialTrash' : 'dms.bulk.partialEdit', { updated: o.updated, count: o.total, names });
		return `${head} ${tx(o.skipped.length === 1 ? 'dms.bulk.keepOne' : 'dms.bulk.keepMany')}`;
	}

	async function apply() {
		if (!payload) return;
		busy = true;
		error = null;
		try {
			const r = await dmsApi.bulkEdit(tenant, selected, payload);
			const o = bulkOutcome(r);
			// after a partial success the fields stay as they are, so a new attempt needs no re-entering
			if (o.skipped.length === 0) choice = { type: 'keep', corr: 'keep', addTag: '', removeTag: '' };
			ondone(o.skipped, message(r, 'edit'));
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	async function trash() {
		if (!reason.trim()) {
			trashError = tx('dms.bulk.reasonRequired');
			reasonInput?.focus();
			return;
		}
		busy = true;
		trashError = null;
		try {
			const r = await dmsApi.bulkTrash(tenant, selected, reason.trim());
			trashOpen = false;
			const o = bulkOutcome(r);
			// after a partial success the reason stays for the new attempt
			if (o.skipped.length === 0) reason = '';
			ondone(o.skipped, message(r, 'trash'));
		} catch (e) {
			trashError = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	const selectClass = 'border-input bg-background h-9 w-full rounded-lg border px-2 text-sm';
</script>

<section aria-labelledby="dms-bulk-title" class="bg-card space-y-3 rounded-lg border p-3 shadow-sm max-sm:space-y-2" data-testid="dms-bulk">
	<div class="flex flex-wrap items-center gap-2">
		<h3 id="dms-bulk-title" class="text-sm font-semibold" data-testid="dms-bulk-count">{#key count}<span class="count-in">{tx('dms.bulk.selected', { count })}</span>{/key}</h3>
		<Button
			type="button"
			variant="outline"
			size="sm"
			class="sm:hidden"
			aria-expanded={fieldsOpen}
			aria-controls="dms-bulk-fields"
			onclick={() => (fieldsOpen = !fieldsOpen)}
			data-testid="dms-bulk-fields-toggle"
		>
			{tx(fieldsOpen ? 'dms.bulk.fieldsHide' : 'dms.bulk.fieldsShow')}
		</Button>
		<Button type="button" variant="ghost" size="sm" class="ml-auto" onclick={onclear} data-testid="dms-bulk-clear">{tx('dms.bulk.deselect')}</Button>
	</div>
	<div id="dms-bulk-fields" class="grid gap-2 sm:grid-cols-2 lg:grid-cols-4 {fieldsOpen ? '' : 'max-sm:hidden'}">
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
		<Button working={busy && !trashOpen} failed={!!error} type="button" disabled={busy || !payload} onclick={apply} data-testid="dms-bulk-apply">{tx('dms.bulk.apply')}</Button>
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
		<Input
				bind:ref={reasonInput}
				bind:value={reason}
				maxlength={500}
				aria-invalid={trashError === tx('dms.bulk.reasonRequired') ? 'true' : undefined}
				oninput={() => {
					if (trashError === tx('dms.bulk.reasonRequired')) trashError = null;
				}}
				data-testid="dms-bulk-trash-reason"
			/>
	</label>
</ConfirmDialog>
