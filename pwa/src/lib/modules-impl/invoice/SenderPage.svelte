<script lang="ts">
	import { invoiceMasterApi, type InvoiceSettings } from '#lib/api/client';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import FormSkeleton from './FormSkeleton.svelte';
	import SenderForm from './SenderForm.svelte';

	/** Page "Absenderdaten": the own company as printed on offers and invoices. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let settings = $state<InvoiceSettings | null>(null);
	let failed = $state(false);
	let status = $state<'saved' | null>(null);
	let dirty = $state(false);
	const leave = new Leave();
	const canManage = $derived(workspace.can('invoice.master.manage'));

	async function load() {
		failed = false;
		try {
			settings = await invoiceMasterApi.settings(tenantId);
		} catch {
			failed = true;
		}
	}
	void load();

	// saved: the confirmation stays until something is changed again
	$effect(() => {
		if (dirty && status === 'saved') status = null;
	});
</script>

<PageHeader title={tx('invoice.sender.title')} lead={settings && !settings.configured ? tx('invoice.sender.empty') : tx('invoice.sender.lead')} testid="sender-title" />

{#if failed}
	<LoadError title={tx('invoice.sender.loadError')} text={tx('invoice.retryText')} testid="sender-error" onretry={load} />
{:else if !settings}
	<FormSkeleton cards={3} testid="sender-loading" />
{:else}
	{#if status}
		<div class="mb-4 text-sm" role="status" data-testid="sender-status">
			<strong class="font-medium">{tx('invoice.saved')}</strong> {tx('invoice.sender.savedHint')}
			<a class="text-ui-accent-ink underline underline-offset-2" href="/invoice" data-testid="sender-to-documents">{tx('invoice.sender.toDocuments')}</a>
		</div>
	{/if}
	<SenderForm
		tenant={tenantId}
		{settings}
		readonly={!canManage}
		bind:dirty
		onsaved={(saved) => {
			settings = saved;
			status = 'saved';
			window.scrollTo({ top: 0 });
		}}
	/>
{/if}

<LeaveGuard {dirty} {leave} />
