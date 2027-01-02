<script lang="ts">
	import { goto } from '$app/navigation';
	import { ApiError, contactApi, type Contact } from '#lib/api/client';
	import { isUnclear } from '#lib/api/create-once';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import CustomerForm from './CustomerForm.svelte';
	import { sameVat, staysAsContact, type CustomerNotice } from './customers';
	import FormSkeleton from './FormSkeleton.svelte';

	/** Create a customer (no `id`), or edit, view and delete one. */
	let { tenant, id }: { tenant: string; id?: string } = $props();
	// svelte-ignore state_referenced_locally
	const [tenantId, customerId] = [tenant, id];

	let contact = $state<Contact | null>(null);
	let failed = $state(false);
	let gone = $state(false);
	let dirty = $state(false);
	let busy = $state(false);
	const leave = new Leave();
	const canEdit = $derived(workspace.can(customerId ? 'contact.contact.update' : 'contact.contact.create'));

	async function load() {
		failed = false;
		try {
			const found = await contactApi.get(tenantId, customerId!);
			if (found.merged_into) gone = true;
			else contact = found;
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) gone = true;
			else failed = true;
		}
	}
	if (customerId) void load();

	async function toList(customerNotice: CustomerNotice) {
		leave.free = true;
		await goto('/invoice/customers', { state: { customerNotice } });
	}

	const keeps = $derived(contact ? staysAsContact(contact) : false);
	let deleting = $state(false);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);
	/** The answer to an earlier try got lost: the customer may be gone already. */
	let deleteUnclear = false;
	async function remove() {
		deleteBusy = true;
		deleteError = null;
		const name = contact!.display_name;
		try {
			if (keeps) await contactApi.update(tenantId, customerId!, { is_customer: false });
			else await contactApi.remove(tenantId, customerId!);
			await toList({ kind: keeps ? 'removed' : 'deleted', name });
		} catch (e) {
			if (e instanceof ApiError && e.status === 404 && deleteUnclear && !keeps) await toList({ kind: 'deleted', name });
			else if (e instanceof ApiError && (e.status === 404 || e.code === 'contact_merged')) {
				deleting = false;
				gone = true;
			} else if (isUnclear(e)) {
				deleteUnclear = true;
				deleteError = tx(keeps ? 'invoice.customers.remove.unclear' : 'invoice.customers.delete.unclear', { name });
			} else deleteError = errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}
</script>

<PageHeader title={contact?.display_name ?? tx(customerId ? 'invoice.customers.title' : 'invoice.customers.new')} lead={gone || failed ? undefined : tx('invoice.customers.formLead')} testid="customer-title">
	{#snippet actions()}
		{#if customerId && !gone}<Button href="/invoice/customers" variant="outline" data-testid="customer-back">{tx('invoice.customers.toList')}</Button>{/if}
	{/snippet}
</PageHeader>

{#if gone}
	<div class="panel max-w-2xl space-y-3" role="alert" data-testid="customer-gone">
		<p>{tx('invoice.customers.gone')}{#if dirty}{` ${tx('invoice.customers.goneInput')}`}{/if}</p>
		<Button href="/invoice/customers" onclick={() => (leave.free = true)}>{tx('invoice.customers.toList')}</Button>
	</div>
{/if}
{#if failed}
	<LoadError title={tx('invoice.customers.loadError')} text={tx('invoice.retryText')} testid="customer-error" onretry={load} />
{:else if customerId && !contact && !gone}
	<FormSkeleton testid="customer-loading" />
{:else if !gone || dirty}
	<!-- gone while typing: the input stays on screen to copy it -->
	<div class={gone ? 'mt-4' : ''}>
		<CustomerForm
			tenant={tenantId}
			{contact}
			readonly={!canEdit}
			{gone}
			bind:dirty
			bind:busy
			cancelHref="/invoice/customers"
			ongone={() => (gone = true)}
			onsaved={(saved) => toList({ kind: 'saved', name: saved.display_name, others: sameVat(saved) })}
		>
			{#snippet footer()}
				{#if contact?.is_customer && !gone && workspace.can('contact.contact.delete')}
					<div class="mt-8 border-t pt-5">
						<Button type="button" variant="outline" class="text-destructive max-sm:w-full" disabled={busy} onclick={() => ((deleteError = null), (deleting = true))} data-testid="customer-delete">
							{tx(keeps ? 'invoice.customers.remove' : 'invoice.customers.delete')}
						</Button>
					</div>
				{/if}
			{/snippet}
		</CustomerForm>
	</div>
{/if}

<LeaveGuard {dirty} {leave} />
<ConfirmDialog
	open={deleting}
	title={tx(keeps ? 'invoice.customers.remove.title' : 'invoice.customers.delete.title', { name: contact?.display_name ?? '' })}
	confirmLabel={tx(keeps ? 'invoice.customers.remove' : 'invoice.customers.delete.confirm')}
	destructive
	emphasis="cancel"
	busy={deleteBusy}
	error={deleteError}
	testid="customer-delete-dialog"
	onconfirm={remove}
	oncancel={() => (deleting = false)}
>
	{#if keeps}
		<p>{tx('invoice.customers.remove.text')}</p>
	{:else}
		<p class="font-semibold">{tx('invoice.customers.delete.warning')}</p>
		<p>{tx('invoice.customers.delete.text')}</p>
	{/if}
</ConfirmDialog>
