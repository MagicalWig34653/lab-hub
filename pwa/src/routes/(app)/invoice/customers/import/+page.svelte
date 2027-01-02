<script lang="ts">
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import { canTakeOver } from '#lib/modules-impl/invoice/takeover';
	import TakeoverPage from '#lib/modules-impl/invoice/TakeoverPage.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.takeover.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if canTakeOver((p) => workspace.can(p))}
			{#key workspace.activeId}
				<TakeoverPage tenant={workspace.activeId} />
			{/key}
		{:else}
			<PageHeader title={tx('invoice.takeover.title')} />
			<p class="panel max-w-2xl text-sm" data-testid="invoice-no-access">{tx('invoice.noAccess')}</p>
		{/if}
	{/if}
</ModuleGate>
