<script lang="ts">
	import { goto } from '$app/navigation';
	import { ApiError, invoiceItemApi, invoiceMasterApi, type InvoiceItem, type InvoiceItemInput } from '#lib/api/client';
	import { CreateOnce } from '#lib/api/create-once';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { stillWrong, type FieldErrors } from './customers';
	import { checkMessage, focusFirstInvalid, notSaved, serverFieldErrors } from './form-errors';
	import FormSkeleton from './FormSkeleton.svelte';
	import ItemFields from './ItemFields.svelte';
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
	let currency = $state('EUR');
	// the price carries the currency of the company; without the answer the form still works
	void invoiceMasterApi.settings(tenantId).then((found) => (currency = found.currency || currency), () => {});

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
	/** The server refused to delete: documents point at the article. */
	let inUse = $state(false);
	function stopOffering() {
		form.active = false;
		element?.requestSubmit();
	}
	async function remove() {
		deleteBusy = true;
		deleteError = null;
		failure = null;
		try {
			await invoiceItemApi.remove(tenantId, itemId!);
			await toList({ deleted: item!.name });
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) {
				deleting = false;
				gone = true;
			} else if (e instanceof ApiError && e.status === 409) {
				deleting = false;
				inUse = true;
				element?.scrollIntoView({ block: 'start' });
			} else deleteError = errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}

</script>

<PageHeader
	title={item?.name ?? tx(itemId ? 'invoice.items.title' : 'invoice.items.new')}
	lead={tx(canEdit ? 'invoice.items.formLead' : 'invoice.items.readonly')}
	testid="item-title"
>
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
	<LoadError title={tx('invoice.items.loadOneError')} text={tx('invoice.retryText')} testid="item-error" onretry={load} />
{:else if itemId && !item}
	<FormSkeleton testid="item-loading" />
{:else}
	<form bind:this={element} class="panel max-w-3xl scroll-mt-24" onsubmit={save} oninput={() => (errors = stillWrong(errors, itemProblems(form)))} novalidate data-testid="item-form">
		<ErrorBanner {message} />
		{#if inUse}
			<div class="bg-muted mb-4 space-y-2 rounded-lg p-3 text-sm" role="alert" data-testid="item-inuse">
				<p>{tx('invoice.items.delete.inUse')}</p>
				<Button type="button" variant="outline" disabled={busy} onclick={stopOffering}>{tx('invoice.items.delete.stopOffering')}</Button>
			</div>
		{/if}
		<ItemFields bind:form {errors} readonly={!canEdit} {currency} />

		{#if canEdit}
			<div class="mt-6 flex gap-2 max-sm:flex-col">
				<Button type="submit" working={busy} failed={!!message} disabled={busy} data-testid="item-save">{tx('invoice.items.save')}</Button>
				<Button href="/invoice/items" variant="outline" data-testid="item-cancel">{tx('common.cancel')}</Button>
			</div>
		{/if}
	</form>
	{#if canEdit && item}
		<div class="mt-4">
			<Button type="button" variant="outline" class="text-destructive max-sm:w-full" disabled={busy} onclick={() => ((deleteError = null), (deleting = true))} data-testid="item-delete">
				{tx('invoice.items.delete')}
			</Button>
		</div>
	{/if}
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
	<p class="font-semibold">{tx('invoice.items.delete.permanent')}</p>
	<p>{tx('invoice.items.delete.text')}</p>
</ConfirmDialog>
