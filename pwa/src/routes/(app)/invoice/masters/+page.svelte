<script lang="ts">
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import InvoiceMasters from '#lib/modules-impl/invoice/InvoiceMasters.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.masters.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.master.read')}
			{#key workspace.activeId}
				<InvoiceMasters tenant={workspace.activeId} />
			{/key}
		{:else}
			<PageHeader title={tx('invoice.masters.title')} />
			<p class="panel max-w-2xl text-sm" data-testid="invoice-masters-forbidden">{tx('invoice.masters.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
