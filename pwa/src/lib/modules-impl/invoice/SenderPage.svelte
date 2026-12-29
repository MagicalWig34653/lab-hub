<script lang="ts">
	import { invoiceMasterApi, type InvoiceSettings } from '#lib/api/client';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import FormSkeleton from './FormSkeleton.svelte';
	import SenderForm from './SenderForm.svelte';

	/** Page "Absenderdaten": the own company as printed on offers and invoices. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let settings = $state<InvoiceSettings | null>(null);
	let failed = $state(false);
	let status = $state<'saved' | 'dutyOff' | null>(null);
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

	let dutyBusy = $state(false);
	let dutyError = $state<string | null>(null);
	async function dutyOff() {
		dutyBusy = true;
		dutyError = null;
		try {
			const saved = await invoiceMasterApi.updateSettings(tenantId, { require_einvoice: false });
			// only the switch: what is typed in the form below stays
			settings = { ...settings!, require_einvoice: saved.require_einvoice, rev: saved.rev };
			status = 'dutyOff';
		} catch (e) {
			dutyError = errorMessage(e);
		} finally {
			dutyBusy = false;
		}
	}
</script>

<PageHeader title={tx('invoice.sender.title')} lead={settings && !settings.configured ? tx('invoice.sender.empty') : tx('invoice.sender.lead')} testid="sender-title" />

{#if failed}
	<LoadError title={tx('invoice.sender.loadError')} text={tx('invoice.retryText')} testid="sender-error" onretry={load} />
{:else if !settings}
	<FormSkeleton cards={3} testid="sender-loading" />
{:else}
	{#if status}
		<div class="mb-4 text-sm" role="status" data-testid="sender-status">
			{#if status === 'saved'}
				<strong class="font-medium">{tx('invoice.saved')}</strong> {tx('invoice.sender.savedHint')}
				<a class="text-ui-accent-ink underline underline-offset-2" href="/invoice" data-testid="sender-to-documents">{tx('invoice.sender.toDocuments')}</a>
			{:else}
				{tx('invoice.sender.dutyDone')}
			{/if}
		</div>
	{/if}
	{#if settings.require_einvoice}
		<div class="bg-warning text-warning-foreground mb-5 flex flex-wrap items-center justify-between gap-3 rounded-lg px-3 py-3 text-sm" data-testid="sender-duty">
			<p class="max-w-2xl">{tx('invoice.sender.duty')}</p>
			{#if canManage}<Button type="button" class="bg-warning-foreground text-warning hover:bg-warning-foreground/90" disabled={dutyBusy} onclick={dutyOff} data-testid="sender-duty-off">{tx('invoice.sender.dutyOff')}</Button>{/if}
			{#if dutyError}<p role="alert" class="w-full font-medium">{dutyError}</p>{/if}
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
