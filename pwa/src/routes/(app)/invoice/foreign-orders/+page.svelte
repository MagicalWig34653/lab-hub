<script lang="ts">
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import ForeignOrderBoard from '#lib/modules-impl/invoice/ForeignOrderBoard.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.fo.title')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.read')}
			{#key workspace.activeId}<ForeignOrderBoard tenant={workspace.activeId} />{/key}
		{:else}
			<p class="text-muted-foreground" data-testid="fo-forbidden">{tx('invoice.fo.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
