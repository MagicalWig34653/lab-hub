<script lang="ts">
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import CustomersPage from '#lib/modules-impl/invoice/CustomersPage.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.customers.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('contact.contact.read')}
			{#key workspace.activeId}
				<CustomersPage tenant={workspace.activeId} />
			{/key}
		{:else}
			<PageHeader title={tx('invoice.customers.title')} />
			<p class="panel max-w-2xl text-sm" data-testid="invoice-no-access">{tx('invoice.noAccess')}</p>
		{/if}
	{/if}
</ModuleGate>
