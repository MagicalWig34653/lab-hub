<script lang="ts">
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import ItemPage from '#lib/modules-impl/invoice/ItemPage.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.items.new')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.master.manage')}
			{#key workspace.activeId}
				<ItemPage tenant={workspace.activeId} />
			{/key}
		{:else}
			<PageHeader title={tx('invoice.items.new')} />
			<p class="panel max-w-2xl text-sm" data-testid="invoice-no-access">{tx('invoice.noAccess')}</p>
		{/if}
	{/if}
</ModuleGate>
