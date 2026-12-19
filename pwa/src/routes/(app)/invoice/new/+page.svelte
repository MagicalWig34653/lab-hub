<script lang="ts">
	import { page } from '$app/state';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { t, tx } from '#lib/i18n/index.svelte';
	import DocumentForm from '#lib/modules-impl/invoice/DocumentForm.svelte';
	import { ENTRY_KINDS, isEntryKind } from '#lib/modules-impl/invoice/documents';
	import { workspace } from '#lib/workspace.svelte';

	const kind = $derived(page.url.searchParams.get('kind'));
</script>

<svelte:head><title>{tx('nav.invoice')} · {t('app.name')}</title></svelte:head>

<ModuleGate moduleKey="invoice">
	{#if workspace.activeId}
		{#if workspace.can('invoice.document.create') && isEntryKind(kind)}
			{#key kind}
				<DocumentForm tenant={workspace.activeId} {kind} />
			{/key}
		{:else if workspace.can('invoice.document.create') && !kind}
			<!-- "New document" from the start page: choose what to create. -->
			<PageHeader title={tx('invoice.new.choose')} lead={tx('invoice.new.chooseLead')} testid="invoice-new-choose" />
			<div class="flex flex-wrap gap-3 max-sm:flex-col">
				{#each ENTRY_KINDS as entry (entry)}
					<Button href={`/invoice/new?kind=${entry}`} variant={entry === 'order_confirmation' ? 'default' : 'outline'} data-testid={`invoice-new-${entry}`}>{tx(`invoice.new.${entry}`)}</Button>
				{/each}
			</div>
		{:else}
			<p class="text-muted-foreground" data-testid="invoice-forbidden">{tx('invoice.noPermission')}</p>
		{/if}
	{/if}
</ModuleGate>
