<script lang="ts">
	import { page } from '$app/state';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import CustomerPage from '#lib/modules-impl/invoice/CustomerPage.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.customers.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('contact.contact.read')}
			{#key `${workspace.activeId}/${page.params.id}`}
				<CustomerPage tenant={workspace.activeId} id={page.params.id} />
			{/key}
		{:else}
			<PageHeader title={tx('invoice.customers.title')} />
			<p class="panel max-w-2xl text-sm" data-testid="invoice-no-access">{tx('invoice.noAccess')}</p>
		{/if}
	{/if}
</ModuleGate>
