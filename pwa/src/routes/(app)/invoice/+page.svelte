<script lang="ts">
	import { page } from '$app/state';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import InvoiceOverview from '#lib/modules-impl/invoice/InvoiceOverview.svelte';
	import { workspace } from '#lib/workspace.svelte';

	const filter = $derived.by(() => {
		const value = page.url.searchParams.get('open');
		return (value === 'open' || value === 'overdue' || value === 'due_soon') && workspace.can('invoice.payment.read') ? value : null;
	});
</script>

<svelte:head><title>{tx('nav.invoice')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.read')}
			{#key workspace.activeId}<InvoiceOverview tenant={workspace.activeId} {filter} />{/key}
		{:else}
			<p class="text-muted-foreground" data-testid="invoice-forbidden">{tx('invoice.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
