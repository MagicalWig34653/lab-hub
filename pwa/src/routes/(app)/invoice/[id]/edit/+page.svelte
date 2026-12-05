<script lang="ts">
	import { page } from '$app/state';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import DraftEditor from '#lib/modules-impl/invoice/DraftEditor.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('nav.invoice')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.update')}
			{#key page.params.id}
				<DraftEditor tenant={workspace.activeId} id={page.params.id ?? ''} />
			{/key}
		{:else}
			<p class="text-muted-foreground" data-testid="invoice-forbidden">{tx('invoice.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
