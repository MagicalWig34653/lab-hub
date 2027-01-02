<script lang="ts">
	import Maximize from '@lucide/svelte/icons/maximize-2';
	import X from '@lucide/svelte/icons/x';
	import { untrack } from 'svelte';
	import { dmsApi, type DmsDocument, type DmsTableItem } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { formatDate, formatDateTime, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import DocumentViewer from './DocumentViewer.svelte';
	import { originLines } from './origin';

	/** The chosen document beside the list (card 62A39513): picture, what is known about it and where it came from. */
	let {
		tenant,
		item,
		kind,
		folder,
		tags,
		onopen,
		onclose
	}: { tenant: string; item: DmsTableItem; kind: string; folder: string; tags: string[]; onopen: () => void; onclose: () => void } = $props();

	let doc = $state<DmsDocument | null>(null);
	let failed = $state<string | null>(null);
	let run = 0;
	// holding an arrow key must not load every document on the way
	let timer: ReturnType<typeof setTimeout> | undefined;
	const key = $derived(`${item.id}:${item.rev}`);
	$effect(() => {
		void key;
		untrack(() => {
			const mine = ++run;
			const id = item.id;
			failed = null;
			if (doc?.id !== id) doc = null;
			clearTimeout(timer);
			timer = setTimeout(async () => {
				try {
					const d = await dmsApi.document(tenant, id);
					if (mine === run) doc = d;
				} catch (e) {
					if (mine === run) failed = errorMessage(e);
				}
			}, 120);
		});
		return () => clearTimeout(timer);
	});

	const rows = $derived(
		[
			['dms.all.col.folder', folder],
			['dms.all.col.kind', kind],
			['dms.all.col.sender', item.correspondent ?? ''],
			['dms.all.col.date', item.date ? formatDate(item.date, i18n.locale) : ''],
			['dms.all.col.amount', item.amount ? formatMoney(item.amount, item.currency, i18n.locale) : ''],
			['dms.all.col.due', item.due_date ? formatDate(item.due_date, i18n.locale) : ''],
			['dms.all.col.reference', item.reference ?? ''],
			['dms.all.col.tags', tags.join(', ')],
			['dms.all.col.asn', item.asn ? String(item.asn) : ''],
			['dms.all.col.received', formatDateTime(item.received_at, i18n.locale)]
		].filter(([, value]) => value)
	);
</script>

<aside class="panel flex max-h-[calc(100dvh-6rem)] flex-col gap-3 overflow-y-auto" aria-label={tx('dms.all.preview')} data-testid="dms-side-preview">
	<div class="flex items-center justify-between gap-2">
		<Button type="button" variant="outline" size="sm" onclick={onopen} data-testid="dms-side-open"><Maximize class="size-4" aria-hidden="true" />{tx('dms.all.open')}</Button>
		<Button type="button" variant="ghost" size="icon" aria-label={tx('dms.all.close')} onclick={onclose} data-testid="dms-side-close"><X class="size-4" aria-hidden="true" /></Button>
	</div>
	{#if doc}
		{#key doc.id}<DocumentViewer {tenant} {doc} class="min-h-72 shrink-0" height="h-[22rem]" />{/key}
	{:else if failed}
		<p role="alert" class="text-destructive text-sm">{failed}</p>
	{:else}
		<div class="bg-muted/40 min-h-72 shrink-0 animate-pulse rounded-md border" aria-hidden="true"></div>
		<p role="status" class="sr-only">{tx('dms.preview.loading')}</p>
	{/if}
	<h2 class="panel-title break-words" data-testid="dms-side-title">{item.title}</h2>
	<dl class="grid grid-cols-[7rem_1fr] gap-x-3 gap-y-2 text-sm">
		{#each rows as [label, value] (label)}
			<dt class="text-muted-foreground">{tx(label)}</dt>
			<dd class="min-w-0 break-words">{value}</dd>
		{/each}
	</dl>
	{#if doc?.origin}
		<div class="border-t pt-3 text-sm">
			<h3 class="mb-1 font-semibold">{tx('dms.all.originTitle')}</h3>
			{#each originLines(doc.origin, i18n.locale) as line (line.key)}
				<p class="wrap-anywhere">{tx(line.key, line.params)}</p>
			{/each}
		</div>
	{/if}
</aside>
