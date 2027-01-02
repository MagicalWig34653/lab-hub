<script lang="ts">
	import { dmsApi, type DmsBulkResult, type DmsSelectionItem } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatNumber } from '#lib/format';
	import { workspace } from '#lib/workspace.svelte';
	import { folders } from './folders.svelte';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import KindSelect from './KindSelect.svelte';
	import type { Masters } from './masters';
	import { BULK_BLOCK, bulkOutcome, bulkPayload, runInBlocks, skippedSummary, type BulkChoice } from './views';

	/**
	 * WP-PA5: bulk edit of the selected documents (type, correspondent, add/remove one tag) and bulk trash. Each document is sent with
	 * its rev; documents changed in the meantime are skipped by the server and stay selected so the user can look at them again.
	 * A selection of any size works: it is sent in blocks, and the progress is visible (card E48E431C).
	 */
	let {
		tenant,
		selected,
		masters = $bindable(),
		canTrash,
		ondone,
		onclear,
		running = $bindable(false)
	}: {
		tenant: string;
		selected: DmsSelectionItem[];
		masters: Masters;
		canTrash: boolean;
		/** Called after a run with the documents that were not changed (they stay selected) and a message for the status line. */
		ondone: (left: string[], message: string, undo?: () => Promise<DmsBulkResult>) => void;
		onclear: () => void;
		/** A run is under way: the selection must not change until it is over. */
		running?: boolean;
	} = $props();

	const unchanged: BulkChoice = { type: 'keep', corr: 'keep', addTag: '', removeTag: '', folder: 'keep' };
	let choice = $state<BulkChoice>({ ...unchanged });
	let downloading = $state(false);
	let busy = $state(false);
	/** Documents already processed and all documents of the current run. */
	let progress = $state<{ done: number; total: number } | null>(null);
	/** The person asked to stop: the block under way is finished, no further one is sent. */
	let stopping = $state(false);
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
		if (status === 'linked') return tx('dms.bulk.reason.linked');
		return tx('dms.bulk.reason.invalid');
	}

	const n = (value: number) => formatNumber(value, i18n.locale);

	function message(r: DmsBulkResult, kind: 'edit' | 'trash', targets: DmsSelectionItem[], error: unknown, stopped: boolean): string {
		const o = bulkOutcome(r);
		if (o.skipped.length === 0 && !error && !stopped) {
			if (kind === 'trash') return tx(o.updated === 1 ? 'dms.bulk.trashedOne' : 'dms.bulk.trashedMany', { count: n(o.updated) });
			return tx(o.updated === 1 ? 'dms.bulk.doneOne' : 'dms.bulk.doneMany', { count: n(o.updated) });
		}
		const parts = [tx(kind === 'trash' ? 'dms.bulk.partialTrash' : 'dms.bulk.partialEdit', { updated: n(o.updated), count: n(targets.length) })];
		if (error) parts.push(tx('dms.bulk.aborted', { reason: errorMessage(error) }));
		else if (stopped) parts.push(tx('dms.bulk.stopped'));
		if (o.skipped.length > 0) {
			const titles = new Map(targets.map((t) => [t.id, t.title]));
			const names = skippedSummary(o.details, (id) => titles.get(id) ?? '', reasonOf, (more) => tx('dms.bulk.andMore', { count: n(more) }));
			parts.push(tx('dms.bulk.skipped', { names }));
		}
		parts.push(tx(targets.length - o.updated === 1 ? 'dms.bulk.keepOne' : 'dms.bulk.keepMany', { count: n(targets.length - o.updated) }));
		return parts.join(' ');
	}

	/** Runs the whole selection. Returns the error text when nothing at all was changed, otherwise reports through `ondone`. */
	async function run(kind: 'edit' | 'trash', send: (block: { id: string; rev: number }[]) => Promise<DmsBulkResult>, complete: () => void): Promise<string | null> {
		const targets = [...selected];
		busy = running = true;
		stopping = false;
		progress = { done: 0, total: targets.length };
		try {
			const { result, rest, error } = await runInBlocks(
				targets,
				(block) => send(block.map(({ id, rev }) => ({ id, rev }))),
				(done) => (progress = { done, total: targets.length }),
				() => stopping
			);
			if (error && result.results.length === 0) return errorMessage(error);
			const left = [...bulkOutcome(result).skipped, ...rest.map((t) => t.id)];
			// after a partial success the inputs stay as they are, so a new attempt needs no re-entering
			if (left.length === 0) complete();
			trashOpen = false;
			ondone(left, message(result, kind, targets, error, !error && rest.length > 0), undoOf(kind, result));
			return null;
		} finally {
			busy = running = false;
			progress = null;
		}
	}

	/** Takes a finished run back: the old values of the edit, or the documents out of the trash. */
	function undoOf(kind: 'edit' | 'trash', result: DmsBulkResult): (() => Promise<DmsBulkResult>) | undefined {
		const changed = result.results.filter((r) => r.status === 'updated' && r.rev !== undefined);
		if (!changed.length) return undefined;
		return async () => {
			const targets = changed.map((r) => ({ id: r.id, rev: r.rev as number, previous: r.previous ?? {} }));
			const { result, error } = await runInBlocks(
				targets,
				(block) => (kind === 'trash' ? dmsApi.bulkRestore(tenant, block.map(({ id, rev }) => ({ id, rev }))) : dmsApi.bulkRevert(tenant, block)),
				() => undefined
			);
			if (error && !result.results.length) throw error;
			return result;
		};
	}

	let asnOpen = $state(false);
	/** One by one: a number, once given, stays; what fails keeps its selection. */
	async function assignNumbers() {
		const targets = [...selected];
		busy = running = true;
		stopping = false;
		progress = { done: 0, total: targets.length };
		const left: string[] = [];
		let failure: unknown = null;
		for (const [i, { id }] of targets.entries()) {
			if (stopping) {
				left.push(...targets.slice(i).map((t) => t.id));
				break;
			}
			try {
				await dmsApi.archive(tenant, id);
			} catch (e) {
				failure = e;
				left.push(id);
			}
			progress = { done: i + 1, total: targets.length };
		}
		busy = running = false;
		progress = null;
		asnOpen = false;
		if (left.length === targets.length && failure) error = errorMessage(failure);
		else ondone(left, tx('dms.bulk.asnDone', { done: n(targets.length - left.length), count: n(targets.length) }));
	}

	async function download() {
		downloading = true;
		error = null;
		try {
			const url = URL.createObjectURL(await dmsApi.zip(tenant, selected.map((s) => s.id)));
			const link = document.createElement('a');
			link.href = url;
			link.download = 'documents.zip';
			link.click();
			setTimeout(() => URL.revokeObjectURL(url), 10_000);
		} catch (e) {
			error = errorMessage(e);
		} finally {
			downloading = false;
		}
	}

	async function apply() {
		const changes = payload;
		if (!changes) return;
		error = null;
		error = await run('edit', (block) => dmsApi.bulkEdit(tenant, block, changes), () => (choice = { ...unchanged }));
	}

	async function trash() {
		const text = reason.trim();
		if (!text) {
			trashError = tx('dms.bulk.reasonRequired');
			reasonInput?.focus();
			return;
		}
		trashError = null;
		trashError = await run('trash', (block) => dmsApi.bulkTrash(tenant, block, text), () => (reason = ''));
	}

	const selectClass = 'border-input bg-background h-9 w-full rounded-lg border px-2 text-sm';
</script>

{#snippet progressLine()}
	{#if progress && progress.total > 1}
		<div class="space-y-1" data-testid="dms-bulk-progress">
			<div class="flex flex-wrap items-center justify-between gap-2">
				<p class="text-sm">{tx('dms.bulk.progress', { done: n(progress.done), count: n(progress.total) })}</p>
				{#if progress.total > BULK_BLOCK}
					<Button type="button" variant="outline" size="sm" disabled={stopping} onclick={() => (stopping = true)} data-testid="dms-bulk-stop">{tx(stopping ? 'dms.bulk.stopping' : 'dms.bulk.stop')}</Button>
				{/if}
			</div>
			<progress class="h-2 w-full" value={progress.done} max={progress.total} aria-label={tx('dms.bulk.progressLabel')}></progress>
		</div>
	{/if}
{/snippet}

<section aria-labelledby="dms-bulk-title" class="bg-card space-y-3 rounded-lg border p-3 shadow-sm max-sm:space-y-2" data-testid="dms-bulk">
	<div class="flex flex-wrap items-center gap-2">
		<h3 id="dms-bulk-title" class="text-sm font-semibold" data-testid="dms-bulk-count">{#key count}<span class="count-in">{tx('dms.bulk.selected', { count: n(count) })}</span>{/key}</h3>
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
		<Button type="button" variant="ghost" size="sm" class="ml-auto" disabled={busy} onclick={onclear} data-testid="dms-bulk-clear">{tx('dms.bulk.deselect')}</Button>
	</div>
	<div id="dms-bulk-fields" class="grid gap-2 sm:grid-cols-2 lg:grid-cols-5 {fieldsOpen ? '' : 'max-sm:hidden'}">
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.all.bulkFolder')}</span>
			<select class={selectClass} bind:value={choice.folder} data-testid="dms-bulk-folder">
				<option value="keep">{tx('dms.bulk.keep')}</option>
				<option value="clear">{tx('dms.all.bulkInbox')}</option>
				{#each folders.flat() as { folder, depth } (folder.id)}<option value={folder.id}>{'\u00a0\u00a0'.repeat(depth)}{folder.name}</option>{/each}
			</select>
		</label>
		<label class="text-xs">
			<span class="mb-1 block font-medium">{tx('dms.bulk.type')}</span>
			<KindSelect {tenant} bind:rows={masters.types} bind:value={choice.type} class={selectClass} testid="dms-bulk-type"
				fixed={[{ value: 'keep', label: tx('dms.bulk.keep') }, { value: 'clear', label: tx('dms.bulk.clear') }]} />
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
		{#if workspace.can('dms.document.update')}
			<Button type="button" variant="outline" disabled={busy} onclick={() => (asnOpen = true)} data-testid="dms-bulk-asn">{tx('dms.bulk.asn')}</Button>
		{/if}
		{#if workspace.can('dms.document.download_original')}
			<Button type="button" variant="outline" working={downloading} disabled={busy || downloading} onclick={download} data-testid="dms-bulk-download">{tx('dms.all.download')}</Button>
		{/if}
		{#if !payload}<span class="text-muted-foreground text-xs">{tx('dms.bulk.hint')}</span>{/if}
	</div>
	{#if !trashOpen && !asnOpen}{@render progressLine()}{/if}
	<ErrorBanner message={error} />
</section>

<ConfirmDialog open={asnOpen} title={tx('dms.bulk.asnTitle')} confirmLabel={tx('dms.bulk.asn')} {busy} testid="dms-bulk-asn-dialog" onconfirm={assignNumbers} oncancel={() => (asnOpen = false)}>
	<p class="text-sm">{tx('dms.bulk.asnText')}</p>
	{#if asnOpen}{@render progressLine()}{/if}
</ConfirmDialog>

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
	<p class="text-muted-foreground text-sm">{tx('dms.bulk.trashBody', { count: n(count) })}</p>
	<label class="mt-3 block text-sm">
		<span class="mb-1 block">{tx('dms.bulk.trashReason')}</span>
		<Input
				bind:ref={reasonInput}
				bind:value={reason}
				maxlength={500}
				disabled={busy}
				aria-invalid={trashError === tx('dms.bulk.reasonRequired') ? 'true' : undefined}
				oninput={() => {
					if (trashError === tx('dms.bulk.reasonRequired')) trashError = null;
				}}
				data-testid="dms-bulk-trash-reason"
			/>
	</label>
	{#if trashOpen}{@render progressLine()}{/if}
</ConfirmDialog>
