<script lang="ts">
	import { goto } from '$app/navigation';
	import { ApiError, invoiceItemApi, type InvoiceItem, type InvoiceItemInput } from '#lib/api/client';
	import { CreateOnce } from '#lib/api/create-once';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Textarea } from '#lib/components/ui/textarea';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { stillWrong, type FieldErrors } from './customers';
	import { UNITS } from './documents';
	import { checkMessage, focusFirstInvalid, notSaved, serverFieldErrors } from './form-errors';
	import FormSkeleton from './FormSkeleton.svelte';
	import { emptyItem, ITEM_FIELDS, itemForm, itemInput, itemProblems } from './items';

	/** Create an article (no `id`), or edit, view and delete one. */
	let { tenant, id }: { tenant: string; id?: string } = $props();
	// svelte-ignore state_referenced_locally
	const [tenantId, itemId] = [tenant, id];
	const canEdit = $derived(workspace.can('invoice.master.manage'));

	let item = $state<InvoiceItem | null>(null);
	let failed = $state(false);
	let gone = $state(false);
	let form = $state(emptyItem());
	let initial = $state(JSON.stringify(emptyItem()));
	const dirty = $derived(canEdit && JSON.stringify(form) !== initial);
	const leave = new Leave();
	let busy = $state(false);
	let errors = $state<FieldErrors>({});
	let failure = $state<string | null>(null);
	let element = $state<HTMLFormElement | null>(null);
	const text = (field: string) => (errors[field] ? tx(errors[field]) : undefined);
	const message = $derived(failure ?? checkMessage(errors));

	async function load() {
		failed = false;
		try {
			const found = await invoiceItemApi.get(tenantId, itemId!);
			form = itemForm(found);
			initial = JSON.stringify(form);
			item = found;
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) gone = true;
			else failed = true;
		}
	}
	if (itemId) void load();

	async function toList(itemNotice: { deleted?: string }) {
		leave.free = true;
		await goto('/invoice/items', { state: { itemNotice } });
	}

	const creation = new CreateOnce<InvoiceItemInput, InvoiceItem>(
		(input, key) => invoiceItemApi.create(tenantId, input, key),
		(created, input) => invoiceItemApi.update(tenantId, created.id, input)
	);
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!canEdit || gone || busy) return;
		failure = null;
		errors = itemProblems(form);
		if (Object.keys(errors).length > 0) return void focusFirstInvalid(element);
		busy = true;
		try {
			const input = itemInput($state.snapshot(form));
			if (itemId) await invoiceItemApi.update(tenantId, itemId, input);
			else await creation.run(input);
			await toList({});
		} catch (e) {
			// the only thing that can clash is the article number
			if (e instanceof ApiError && e.status === 409) errors = { sku: 'invoice.items.problem.skuTaken' };
			else if (itemId && e instanceof ApiError && e.status === 404) gone = true;
			else errors = serverFieldErrors(e, ITEM_FIELDS) ?? {};
			if (Object.keys(errors).length > 0) void focusFirstInvalid(element);
			else if (!gone) failure = notSaved(e);
		} finally {
			busy = false;
		}
	}

	let deleting = $state(false);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);
	async function remove() {
		deleteBusy = true;
		deleteError = null;
		try {
			await invoiceItemApi.remove(tenantId, itemId!);
			await toList({ deleted: item!.name });
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) {
				deleting = false;
				gone = true;
			} else deleteError = e instanceof ApiError && e.status === 409 ? tx('invoice.items.delete.inUse') : errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}

	const uid = $props.id();
	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm disabled:opacity-60';
</script>

<PageHeader title={item?.name ?? tx(itemId ? 'invoice.items.title' : 'invoice.items.new')} testid="item-title">
	{#snippet actions()}
		{#if itemId && !gone}<Button href="/invoice/items" variant="outline" data-testid="item-back">{tx('invoice.items.toList')}</Button>{/if}
	{/snippet}
</PageHeader>

{#if gone}
	<div class="panel max-w-2xl space-y-3" role="alert" data-testid="item-gone">
		<p>{tx('invoice.items.gone')}</p>
		<Button href="/invoice/items" onclick={() => (leave.free = true)}>{tx('invoice.items.toList')}</Button>
	</div>
{:else if failed}
	<LoadError title={tx('invoice.items.loadError')} text={tx('invoice.retryText')} testid="item-error" onretry={load} />
{:else if itemId && !item}
	<FormSkeleton testid="item-loading" />
{:else}
	<form bind:this={element} class="panel max-w-3xl scroll-mt-24" onsubmit={save} oninput={() => (errors = stillWrong(errors, itemProblems(form)))} novalidate data-testid="item-form">
		<ErrorBanner {message} />
		{#if !canEdit}<p class="text-muted-foreground mb-4 text-sm" data-testid="item-readonly">{tx('invoice.items.readonly')}</p>{/if}
		<div class="grid gap-4 sm:grid-cols-2">
			<div class="sm:col-span-2">
				<FormField id={`${uid}-name`} label={tx('invoice.items.name')} bind:value={form.name} error={text('name')} required readonly={!canEdit} autocomplete="off" maxlength={200} testid="item-name" />
			</div>
			<div class="text-sm sm:col-span-2">
				<label class="mb-1 block font-medium" for={`${uid}-description`}>{tx('invoice.items.description')}</label>
				<Textarea id={`${uid}-description`} bind:value={form.description} lines={2} maxlength={2000} readonly={!canEdit} aria-invalid={!!errors.description} aria-describedby={`${uid}-description-hint`} data-testid="item-description" />
				<p id={`${uid}-description-hint`} class="text-muted-foreground mt-1 text-xs">{text('description') ?? tx('invoice.items.descriptionHint')}</p>
			</div>
			<FormField id={`${uid}-sku`} label={tx('invoice.items.sku')} bind:value={form.sku} error={text('sku')} readonly={!canEdit} autocomplete="off" maxlength={60} testid="item-sku" />
			<FormField id={`${uid}-unit`} label={tx('invoice.items.unit')} error={text('unit')}>
				{#snippet children({ id, invalid, describedby })}
					<select {id} class={selectClass} bind:value={form.unit} disabled={!canEdit} aria-invalid={invalid} aria-describedby={describedby} data-testid="item-unit">
						<option value="">{tx('invoice.form.line.noUnit')}</option>
						<!-- a unit stored from elsewhere stays on offer -->
						{#each [...new Set([...UNITS, form.unit])].filter(Boolean) as unit (unit)}<option value={unit}>{unit}</option>{/each}
					</select>
				{/snippet}
			</FormField>
			<FormField id={`${uid}-price`} label={tx('invoice.items.price')} bind:value={form.price} error={text('price')} required readonly={!canEdit} inputmode="decimal" autocomplete="off" testid="item-price" />
			<FormField id={`${uid}-tax`} label={tx('invoice.items.taxRate')} bind:value={form.taxRate} error={text('taxRate')} required readonly={!canEdit} inputmode="decimal" autocomplete="off" testid="item-tax" />
			<label class="flex min-h-10 items-center gap-2 text-sm sm:col-span-2">
				<input type="checkbox" class="size-4" bind:checked={form.priceIncludesTax} disabled={!canEdit} data-testid="item-includes-tax" />
				{tx('invoice.items.includesTax')}
			</label>
			<label class="flex min-h-10 items-center gap-2 text-sm sm:col-span-2">
				<input type="checkbox" class="size-4" bind:checked={form.active} disabled={!canEdit} data-testid="item-active" />
				{tx('invoice.items.active')}
			</label>
		</div>

		{#if canEdit}
			<div class="mt-6 flex gap-2 max-sm:flex-col">
				<Button type="submit" working={busy} failed={!!message} disabled={busy} data-testid="item-save">{tx('invoice.items.save')}</Button>
				<Button href="/invoice/items" variant="outline" data-testid="item-cancel">{tx('common.cancel')}</Button>
			</div>
			{#if item}
				<div class="mt-8 border-t pt-5">
					<Button type="button" variant="outline" class="text-destructive max-sm:w-full" disabled={busy} onclick={() => ((deleteError = null), (deleting = true))} data-testid="item-delete">
						{tx('invoice.items.delete')}
					</Button>
				</div>
			{/if}
		{/if}
	</form>
{/if}

<LeaveGuard {dirty} {leave} />
<ConfirmDialog
	open={deleting}
	title={tx('invoice.items.delete.title', { name: item?.name ?? '' })}
	confirmLabel={tx('invoice.items.delete.confirm')}
	destructive
	emphasis="cancel"
	busy={deleteBusy}
	error={deleteError}
	testid="item-delete-dialog"
	onconfirm={remove}
	oncancel={() => (deleting = false)}
>
	<p>{tx('invoice.items.delete.text')}</p>
</ConfirmDialog>
