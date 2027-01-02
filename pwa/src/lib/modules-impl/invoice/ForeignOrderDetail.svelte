<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { ApiError, foreignOrderApi, type InvoiceForeignOrder, type InvoiceForeignOrderEvent, type InvoiceForeignOrderStatus } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatDateTime, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { LIGHT_CLASS, dueText, moveRule, movableTargets, normalizeCost } from './foreign-orders';

	/** Detail of a foreign order (WP-FA1): data, due state, status menu and the history (append-only timeline, oldest first). */
	let { tenant, id }: { tenant: string; id: string } = $props();

	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	let order = $state<InvoiceForeignOrder | null>(null);
	let error = $state<string | null>(null);
	let busy = $state(false);
	/** which of the two forms is being sent; only its button shows the work */
	let action = $state<'move' | 'edit'>('move');
	let editing = $state(false);
	let edit = $state({ what: '', promisedOn: '', orderedOn: '', cost: '' });
	let target = $state<InvoiceForeignOrderStatus | ''>('');
	let note = $state('');

	const canWrite = $derived(workspace.can('invoice.document.update'));
	const rule = $derived(order && target ? moveRule(order.status, target) : 'free');
	const statusName = (status: InvoiceForeignOrderStatus | null) => (status ? tx(`invoice.fo.status.${status}`) : '');

	async function load() {
		try {
			order = await foreignOrderApi.get(tenant, id);
			error = null;
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();

	function fail(e: unknown) {
		error = e instanceof ApiError && e.status === 412 ? tx('invoice.fo.conflict') : errorMessage(e);
		void load();
	}

	async function move(event: SubmitEvent) {
		event.preventDefault();
		if (!order || !target || (rule === 'note' && !note.trim())) return;
		action = 'move';
		busy = true;
		error = null;
		try {
			order = await foreignOrderApi.move(tenant, id, target, note.trim() || undefined, order.rev);
			target = '';
			note = '';
		} catch (e) {
			fail(e);
		} finally {
			busy = false;
		}
	}

	function startEdit() {
		if (!order) return;
		edit = { what: order.what, promisedOn: order.promised_on ?? '', orderedOn: order.ordered_on ?? '', cost: order.cost ?? '' };
		editing = true;
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!order) return;
		if (!edit.what.trim() || (edit.cost.trim() && normalizeCost(edit.cost) === null)) {
			error = tx('invoice.fo.form.problem.cost');
			return;
		}
		action = 'edit';
		busy = true;
		error = null;
		try {
			order = await foreignOrderApi.update(
				tenant,
				id,
				{ what: edit.what.trim(), promised_on: edit.promisedOn || null, ordered_on: edit.orderedOn || null, cost: edit.cost.trim() ? normalizeCost(edit.cost) : null },
				order.rev
			);
			editing = false;
		} catch (e) {
			fail(e);
		} finally {
			busy = false;
		}
	}

	function describe(e: InvoiceForeignOrderEvent): string {
		if (e.kind === 'created') return tx('invoice.fo.detail.created', { status: statusName(e.to_status) });
		if (e.kind === 'status') return tx('invoice.fo.detail.moved', { from: statusName(e.from_status), to: statusName(e.to_status) });
		return tx('invoice.fo.detail.updated', { fields: (e.fields ?? []).map((f) => tx(`invoice.fo.detail.field.${f}`)).join(', ') });
	}
</script>

<ErrorBanner message={error} />

{#if order}
	{@const due = dueText(order)}
	<PageHeader title={`${order.supplier_name}: ${order.what}`} testid="fo-detail-title">
		{#snippet actions()}
			<Button href="/invoice/foreign-orders" variant="outline">{tx('invoice.fo.detail.back')}</Button>
		{/snippet}
	</PageHeader>

	<div class="mb-4 flex flex-wrap items-center gap-2 text-sm" data-testid="fo-detail-meta">
		<span class="bg-secondary text-secondary-foreground rounded-md px-1.5 py-0.5 text-xs font-medium" data-testid="fo-detail-status">{statusName(order.status)}</span>
		{#if due}<span class="rounded-md px-1.5 py-0.5 text-xs font-medium {LIGHT_CLASS[order.due_light]}" data-testid="fo-detail-due">{tx(due.key, due.params)}</span>{/if}
		<span class="text-muted-foreground">{tx('invoice.fo.order')}: <a class="underline-offset-2 hover:underline" href={`/invoice/${order.document_id}`}>{order.document_number}</a></span>
		{#if order.ordered_on}<span class="text-muted-foreground">{tx('invoice.fo.orderedOn')}: {formatDate(order.ordered_on, i18n.locale)}</span>{/if}
		{#if order.promised_on}<span class="text-muted-foreground">{tx('invoice.fo.promisedOn')}: {formatDate(order.promised_on, i18n.locale)}</span>{/if}
		{#if order.cost}<span class="text-muted-foreground">{tx('invoice.fo.cost')}: {formatMoney(order.cost, order.currency, i18n.locale)}</span>{/if}
	</div>

	{#if canWrite}
		<div class="mb-6 grid max-w-3xl gap-4">
			<form class="space-y-2" onsubmit={move} data-testid="fo-move-form">
				<label class="block text-sm">
					<span class="mb-1 block">{tx('invoice.fo.move.label')}</span>
					<select class={selectClass} bind:value={target} data-testid="fo-detail-move">
						<option value="">{tx('invoice.fo.move.choose')}</option>
						{#each movableTargets(order.status) as s (s)}<option value={s}>{statusName(s)}</option>{/each}
					</select>
				</label>
				{#if target}
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.fo.move.noteLabel')}{rule === 'note' ? ' *' : ''}</span>
						<Input bind:value={note} maxlength={2000} required={rule === 'note'} data-testid="fo-detail-note" />
					</label>
					<Button working={busy && action === 'move'} failed={!!error} type="submit" disabled={busy || (rule === 'note' && !note.trim())} data-testid="fo-detail-move-confirm">{tx('invoice.fo.move.confirm')}</Button>
				{/if}
			</form>

			{#if editing}
				<form class="space-y-3" onsubmit={save} data-testid="fo-edit-form">
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.fo.what')}</span>
						<Input bind:value={edit.what} maxlength={1000} data-testid="fo-edit-what" />
					</label>
					<div class="grid gap-3 sm:grid-cols-3">
						<label class="block text-sm"><span class="mb-1 block">{tx('invoice.fo.orderedOn')}</span><Input type="date" bind:value={edit.orderedOn} /></label>
						<label class="block text-sm"><span class="mb-1 block">{tx('invoice.fo.promisedOn')}</span><Input type="date" bind:value={edit.promisedOn} data-testid="fo-edit-promised" /></label>
						<label class="block text-sm"><span class="mb-1 block">{tx('invoice.fo.cost')}</span><Input inputmode="decimal" bind:value={edit.cost} /></label>
					</div>
					<div class="flex gap-2">
						<Button working={busy && action === 'edit'} failed={!!error} type="submit" disabled={busy} data-testid="fo-edit-save">{tx('invoice.fo.detail.save')}</Button>
						<Button type="button" variant="outline" onclick={() => (editing = false)}>{tx('invoice.fo.move.cancel')}</Button>
					</div>
				</form>
			{:else}
				<div><Button type="button" variant="outline" onclick={startEdit} data-testid="fo-edit">{tx('invoice.fo.detail.edit')}</Button></div>
			{/if}
		</div>
	{/if}

	<h2 class="mb-2 font-medium">{tx('invoice.fo.detail.history')}</h2>
	<ol class="max-w-3xl space-y-2 border-l pl-4" data-testid="fo-history">
		{#each order.events ?? [] as e (e.id)}
			<li class="text-sm" data-testid="fo-event" data-kind={e.kind}>
				<span class="text-muted-foreground text-xs">{formatDateTime(e.at, i18n.locale)}</span>
				<p>{describe(e)}</p>
				{#if e.note}<p class="text-muted-foreground">{e.note}</p>{/if}
			</li>
		{/each}
	</ol>
{:else if !error}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{/if}
