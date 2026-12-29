<script lang="ts">
	import Check from '@lucide/svelte/icons/check';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { invoiceLayoutApi, type InvoiceLayout } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { LAYOUT_FILE, layoutProblem, MAX_LAYOUT_BYTES } from './layouts';

	/** Page "Rechnungslayout": the standard layout and the imported ones; which one new invoices use is chosen on the page of a layout. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let items = $state<InvoiceLayout[] | null>(null);
	let failed = $state(false);
	const canManage = $derived(workspace.can('invoice.master.manage'));
	const deleted = $derived((page.state as { layoutDeleted?: string }).layoutDeleted);

	async function load() {
		failed = false;
		try {
			items = (await invoiceLayoutApi.list(tenantId)).items;
		} catch {
			failed = true;
		}
	}
	void load();

	let input = $state<HTMLInputElement | null>(null);
	let busy = $state(false);
	let error = $state<string | null>(null);
	async function importFile() {
		const file = input?.files?.[0];
		if (!file || busy) return;
		error = null;
		busy = true;
		try {
			if (file.size > MAX_LAYOUT_BYTES) error = tx('invoice.layouts.problem.fileSize');
			else {
				const layout = await invoiceLayoutApi.importFile(tenantId, file);
				await goto(`/invoice/layouts/${layout.id}`, { state: { layoutImported: true } });
			}
		} catch (e) {
			error = layoutProblem(e);
		} finally {
			busy = false;
			// the same file can be chosen again
			if (input) input.value = '';
		}
	}
</script>

{#snippet inUse()}
	<span class="bg-muted inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-xs font-semibold"><Check class="size-3.5" aria-hidden="true" />{tx('invoice.layouts.inUse')}</span>
{/snippet}

<PageHeader title={tx('invoice.layouts.title')} lead={tx('invoice.layouts.lead')} testid="layouts-title" />

{#if deleted}<p class="mb-4 text-sm font-medium" role="status" data-testid="layouts-notice">{tx('invoice.layouts.deleted', { name: deleted })}</p>{/if}
{#if error}<div class="max-w-3xl" data-testid="layouts-import-error"><ErrorBanner message={error} /></div>{/if}

{#if failed}
	<LoadError title={tx('invoice.layouts.loadError')} text={tx('invoice.retryText')} testid="layouts-error" onretry={load} />
{:else if items === null}
	<div class="panel max-w-3xl space-y-4" aria-busy="true" data-testid="layouts-loading">
		<p class="sr-only" role="status">{tx('common.loading')}</p>
		{#each [1, 2] as row (row)}
			<div class="space-y-2" aria-hidden="true"><div class="bg-muted h-5 w-1/3 animate-pulse rounded"></div><div class="bg-muted h-4 w-2/3 animate-pulse rounded"></div></div>
		{/each}
	</div>
{:else}
	<ul class="panel max-w-3xl divide-y !py-1" data-testid="layouts-list">
		<li class="flex min-h-16 flex-wrap items-center gap-x-3 gap-y-1 py-3 text-sm" data-testid="layout-standard">
			<span class="min-w-0 grow basis-60"><strong class="block">{tx('invoice.layouts.standard')}</strong><span class="text-muted-foreground">{tx('invoice.layouts.standardText')}</span></span>
			{#if !items.some((l) => l.is_default)}{@render inUse()}{/if}
		</li>
		{#each items as l (l.id)}
			<li>
				<a class="flex min-h-16 items-center gap-3 py-3 text-sm" href={`/invoice/layouts/${l.id}`} data-testid="layout-row">
					<span class="flex min-w-0 flex-1 flex-wrap items-center gap-x-3 gap-y-1"><strong class="min-w-0 grow basis-40 break-words">{l.name}</strong>{#if l.is_default}{@render inUse()}{/if}</span>
					<ChevronRight class="text-muted-foreground size-4 shrink-0" aria-hidden="true" />
				</a>
			</li>
		{/each}
	</ul>
	{#if items.length === 0}<p class="mt-5 max-w-3xl text-sm" data-testid="layouts-empty">{tx(canManage ? 'invoice.layouts.empty' : 'invoice.layouts.emptyReadonly')}</p>{/if}
	{#if canManage}
		<div class="mt-5 space-y-2">
			<input bind:this={input} type="file" accept={LAYOUT_FILE} class="hidden" onchange={importFile} data-testid="layouts-file" />
			<Button type="button" class="max-sm:w-full" variant={items.length === 0 ? 'default' : 'outline'} working={busy} failed={!!error} disabled={busy} onclick={() => input?.click()} data-testid="layouts-import">{tx('invoice.layouts.import')}</Button>
			<p class="text-muted-foreground text-xs">{tx('invoice.layouts.importHint')}</p>
		</div>
	{/if}
{/if}
