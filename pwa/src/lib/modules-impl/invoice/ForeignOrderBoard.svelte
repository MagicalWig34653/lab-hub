<script lang="ts">
	import { crossfade } from 'svelte/transition';
	import { motionMs } from '#lib/motion/duration';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import Skeleton from '#lib/components/app/Skeleton.svelte';
	import { ApiError, foreignOrderApi, type InvoiceForeignOrder, type InvoiceForeignOrderStatus } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { FLOW, LIGHT_CLASS, dueText, moveRule, movableTargets } from './foreign-orders';

	/**
	 * Kanban board of the foreign orders (WP-FA1). Every card can be moved three ways: drag and drop, the "Move to" menu (keyboard and touch)
	 * and, through the menu, the note form for moves that need a note. The server decides; the rules here only ask for the note first.
	 */
	let { tenant }: { tenant: string } = $props();

	const selectClass = 'border-input bg-background h-9 w-full rounded-lg border px-2 text-sm';
	let items = $state<InvoiceForeignOrder[]>([]);
	let loading = $state(true);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	let notice = $state('');
	let onlyOverdue = $state(false);
	let supplierFilter = $state('');
	let dragging = $state<string | null>(null);
	let overColumn = $state<InvoiceForeignOrderStatus | null>(null);
	let pending = $state<{ order: InvoiceForeignOrder; target: InvoiceForeignOrderStatus } | null>(null);
	let note = $state('');
	let noteInput = $state<HTMLTextAreaElement | null>(null);
	let busy = $state(false);

	const canWrite = $derived(workspace.can('invoice.document.update'));
	const suppliers = $derived([...new Map(items.map((o) => [o.supplier_id, o.supplier_name])).entries()].sort((a, b) => a[1].localeCompare(b[1])));
	const visible = $derived(items.filter((o) => (!onlyOverdue || o.due_light === 'red') && (!supplierFilter || o.supplier_id === supplierFilter)));
	const columnItems = (status: InvoiceForeignOrderStatus) => visible.filter((o) => o.status === status);
	const cancelled = $derived(visible.filter((o) => o.status === 'cancelled'));
	const statusName = (status: InvoiceForeignOrderStatus) => tx(`invoice.fo.status.${status}`);

	async function load() {
		try {
			items = (await foreignOrderApi.list(tenant)).items;
			loadError = null;
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	void load();

	function requestMove(order: InvoiceForeignOrder, target: InvoiceForeignOrderStatus) {
		const rule = moveRule(order.status, target);
		if (rule === 'same' || rule === 'invalid') return;
		if (rule === 'note') {
			pending = { order, target };
			note = '';
			queueMicrotask(() => noteInput?.focus());
			return;
		}
		void commit(order, target);
	}

	async function commit(order: InvoiceForeignOrder, target: InvoiceForeignOrderStatus, text?: string) {
		busy = true;
		error = null;
		try {
			const updated = await foreignOrderApi.move(tenant, order.id, target, text, order.rev);
			items = items.map((o) => (o.id === order.id ? { ...updated, events: undefined } : o));
			notice = tx('invoice.fo.move.done', { status: statusName(target) });
			pending = null;
		} catch (e) {
			error = e instanceof ApiError && e.status === 412 ? tx('invoice.fo.conflict') : errorMessage(e);
			pending = null;
			await load();
		} finally {
			busy = false;
		}
	}

	function onDrop(event: DragEvent, status: InvoiceForeignOrderStatus) {
		event.preventDefault();
		overColumn = null;
		const order = items.find((o) => o.id === (event.dataTransfer?.getData('text/plain') || dragging));
		dragging = null;
		if (order && canWrite) requestMove(order, status);
	}

	// a moved card travels to its new column (catalogue motion "Karte wandert")
	const [send, receive] = crossfade({ duration: () => motionMs(380) });
</script>

<PageHeader title={tx('invoice.fo.title')} lead={tx('invoice.fo.lead')} testid="fo-title">
	{#snippet actions()}
		<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		{#if canWrite}<Button href="/invoice/foreign-orders/new" data-testid="fo-new">{tx('invoice.fo.new')}</Button>{/if}
	{/snippet}
</PageHeader>

<ErrorBanner message={loadError} onRetry={load} />
<ErrorBanner message={error} />
<p class="sr-only" role="status" aria-live="polite" data-testid="fo-notice">{notice}</p>

{#if pending}
	<form
		class="bg-card mb-4 max-w-2xl space-y-3 rounded-lg border p-4"
		data-testid="fo-note-form"
		aria-labelledby="fo-note-title"
		onsubmit={(e) => {
			e.preventDefault();
			if (pending && note.trim()) void commit(pending.order, pending.target, note.trim());
		}}
	>
		<h2 id="fo-note-title" class="font-medium">{tx('invoice.fo.move.noteTitle')}</h2>
		<p class="text-muted-foreground text-sm">
			{tx('invoice.fo.move.noteHint', { what: pending.order.what, from: statusName(pending.order.status), to: statusName(pending.target) })}
		</p>
		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.fo.move.noteLabel')}</span>
			<textarea bind:this={noteInput} bind:value={note} rows="2" maxlength="2000" required class="border-input bg-background w-full rounded-lg border px-2.5 py-2 text-sm" data-testid="fo-note"></textarea>
		</label>
		<div class="flex flex-wrap gap-2">
			<Button type="submit" disabled={busy || !note.trim()} data-testid="fo-note-confirm">{tx('invoice.fo.move.confirm')}</Button>
			<Button type="button" variant="outline" onclick={() => (pending = null)} data-testid="fo-note-cancel">{tx('invoice.fo.move.cancel')}</Button>
		</div>
	</form>
{/if}

{#if loading}
	<Skeleton />
{:else if loadError && items.length === 0}
{:else if items.length === 0}
	<p class="text-muted-foreground" data-testid="fo-empty">{tx('invoice.fo.empty')}</p>
{:else}
	<div class="mb-4 flex flex-wrap items-end gap-4 text-sm" data-testid="fo-filters">
		<label class="flex min-h-7 items-center gap-2">
			<input type="checkbox" bind:checked={onlyOverdue} data-testid="fo-filter-overdue" />
			<span>{tx('invoice.fo.filter.overdue')}</span>
		</label>
		<label class="block">
			<span class="mb-1 block">{tx('invoice.fo.filter.supplier')}</span>
			<select class={selectClass} bind:value={supplierFilter} data-testid="fo-filter-supplier">
				<option value="">{tx('invoice.fo.filter.all')}</option>
				{#each suppliers as [id, name] (id)}<option value={id}>{name}</option>{/each}
			</select>
		</label>
	</div>

	<div class="grid auto-cols-[minmax(15rem,1fr)] grid-flow-col gap-3 overflow-x-auto pb-2" role="group" aria-label={tx('invoice.fo.board')} data-testid="fo-board">
		{#each FLOW as status (status)}
			{@const cards = columnItems(status)}
			<section
				class="bg-muted/40 min-h-40 rounded-lg border p-2 {overColumn === status ? 'ring-primary ring-2' : ''}"
				aria-labelledby={`fo-col-${status}`}
				data-testid={`fo-col-${status}`}
				ondragover={(e) => {
					if (canWrite && dragging) {
						e.preventDefault();
						overColumn = status;
					}
				}}
				ondragleave={() => (overColumn = null)}
				ondrop={(e) => onDrop(e, status)}
			>
				<h2 id={`fo-col-${status}`} class="mb-2 px-1 text-sm font-semibold">{tx('invoice.fo.column', { status: statusName(status), count: cards.length })}</h2>
				{#if cards.length === 0}<p class="text-muted-foreground px-1 py-2 text-xs">{tx('invoice.fo.columnEmpty')}</p>{/if}
				<ul class="space-y-2">
					{#each cards as order (order.id)}
						{@render card(order)}
					{/each}
				</ul>
			</section>
		{/each}
	</div>

	{#if cancelled.length > 0}
		<details class="mt-4" data-testid="fo-cancelled">
			<summary class="cursor-pointer text-sm font-medium">{tx('invoice.fo.cancelledTitle', { count: cancelled.length })}</summary>
			<ul class="mt-2 grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
				{#each cancelled as order (order.id)}
					{@render card(order)}
				{/each}
			</ul>
		</details>
	{/if}
{/if}

{#snippet card(order: InvoiceForeignOrder)}
	{@const due = dueText(order)}
	<li
		in:receive={{ key: order.id }}
		out:send={{ key: order.id }}
		class="bg-card rounded-lg border p-3 text-sm shadow-(--shadow-card) {dragging === order.id ? 'opacity-50' : ''}"
		draggable={canWrite}
		ondragstart={(e) => {
			dragging = order.id;
			e.dataTransfer?.setData('text/plain', order.id);
		}}
		ondragend={() => {
			dragging = null;
			overColumn = null;
		}}
		data-testid="fo-card"
		data-status={order.status}
		data-light={order.due_light}
	>
		<a class="font-medium underline-offset-2 hover:underline" href={`/invoice/foreign-orders/${order.id}`} data-testid="fo-open">{order.supplier_name}</a>
		<p class="mt-0.5 break-words">{order.what}</p>
		<p class="text-muted-foreground mt-1 text-xs">
			{tx('invoice.fo.order')}
			<a class="underline-offset-2 hover:underline" href={`/invoice/${order.document_id}`}>{order.document_number}</a>
		</p>
		{#if due}
			<p class="mt-2">
				<span class="rounded-md px-1.5 py-0.5 text-xs font-medium {LIGHT_CLASS[order.due_light]}" data-testid="fo-due">{tx(due.key, due.params)}</span>
			</p>
		{/if}
		{#if canWrite}
			<label class="mt-2 block text-xs">
				<span class="sr-only">{tx('invoice.fo.move.label')}: {order.supplier_name}, {order.what}</span>
				<select
					class={selectClass}
					data-testid="fo-move"
					value=""
					disabled={busy}
					onchange={(e) => {
						const target = e.currentTarget.value as InvoiceForeignOrderStatus;
						e.currentTarget.value = '';
						if (target) requestMove(order, target);
					}}
				>
					<option value="">{tx('invoice.fo.move.choose')}</option>
					{#each movableTargets(order.status) as target (target)}<option value={target}>{statusName(target)}</option>{/each}
				</select>
			</label>
		{/if}
	</li>
{/snippet}
