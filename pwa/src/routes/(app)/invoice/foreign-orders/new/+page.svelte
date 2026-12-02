<script lang="ts">
	import { page } from '$app/state';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import ForeignOrderForm from '#lib/modules-impl/invoice/ForeignOrderForm.svelte';
	import { workspace } from '#lib/workspace.svelte';
</script>

<svelte:head><title>{tx('invoice.fo.new')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.update')}
			<ForeignOrderForm tenant={workspace.activeId} documentId={page.url.searchParams.get('document_id') ?? ''} />
		{:else}
			<p class="text-muted-foreground" data-testid="fo-forbidden">{tx('invoice.fo.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
