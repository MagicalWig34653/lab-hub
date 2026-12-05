<script lang="ts">
	import { page } from '$app/state';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ModuleGate from '#lib/components/app/ModuleGate.svelte';
	import { Button } from '#lib/components/ui/button';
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
			<PageHeader title={tx('invoice.form.loadTitle')} />
			<div class="panel max-w-2xl space-y-3" data-testid="invoice-forbidden">
				{#if workspace.can('invoice.document.read')}
					<p>{tx('invoice.edit.forbidden')}</p>
					<div class="flex flex-wrap gap-2">
						<Button href={`/invoice/${page.params.id}`}>{tx('invoice.form.toDocument')}</Button>
						<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
					</div>
				{:else}
					<p>{tx('invoice.noPermission')}</p>
					<Button href="/">{tx('invoice.edit.home')}</Button>
				{/if}
			</div>
		{/if}
	{/if}
</ModuleGate>
