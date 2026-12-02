<script lang="ts">
	import { page } from '$app/state';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import ForeignOrderDetail from '#lib/modules-impl/invoice/ForeignOrderDetail.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.fo.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.read')}
			{#key page.params.id}
				<ForeignOrderDetail tenant={workspace.activeId} id={page.params.id ?? ''} />
			{/key}
		{:else}
			<p class="text-muted-foreground" data-testid="fo-forbidden">{tx('invoice.fo.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
