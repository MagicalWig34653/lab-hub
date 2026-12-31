<script lang="ts">
	import { tick } from 'svelte';
	import Check from '@lucide/svelte/icons/check';
	import Plus from '@lucide/svelte/icons/plus';
	import { ApiError, invoiceItemApi, type InvoiceItem, type InvoiceItemInput } from '#lib/api/client';
	import { CreateOnce } from '#lib/api/create-once';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { stillWrong, type FieldErrors } from './customers';
	import type { LineDraft } from './documents';
	import { checkMessage, focusFirstInvalid, notSaved, serverFieldErrors } from './form-errors';
	import ItemFields from './ItemFields.svelte';
	import { countInLines, emptyItem, ITEM_FIELDS, itemInput, itemPrice, itemProblems } from './items';

	/**
	 * Choosing articles for a document, in a sheet over the form: one after the other, only articles that are offered. A missing one
	 * is created right here. `view`, `dirty` and `busy` tell the sheet what it shows and whether closing it would lose input.
	 */
	let {
		tenant,
		currency,
		gross,
		lines,
		oninsert,
		onwrite,
		view = $bindable('list'),
		dirty = $bindable(false),
		busy = $bindable(false)
	}: {
		tenant: string;
		currency: string;
		gross: boolean;
		lines: readonly LineDraft[];
		oninsert: (item: InvoiceItem) => void;
		onwrite: () => void;
		view?: 'list' | 'new';
		dirty?: boolean;
		busy?: boolean;
	} = $props();

	const canManage = $derived(workspace.can('invoice.master.manage'));
	let items = $state<InvoiceItem[] | null>(null);
	let hasMore = $state(false);
	let failed = $state(false);
	let query = $state('');
	let shown = $state('');
	/** Nothing is offered, but the company has articles. */
	let allHidden = $state(false);
	let inserted = $state<InvoiceItem | null>(null);
	let run = 0;

	async function load(q: string) {
		const mine = ++run;
		failed = false;
		try {
			const found = await invoiceItemApi.list(tenant, { q, active: true });
			const hidden = !q && found.items.length === 0 && (await invoiceItemApi.list(tenant)).items.length > 0;
			if (mine !== run) return;
			items = found.items;
			hasMore = found.has_more;
			shown = q;
			allHidden = hidden;
		} catch {
			if (mine === run) failed = true;
		}
	}
	view = 'list';
	dirty = busy = false;
	void load('');
	let timer: ReturnType<typeof setTimeout> | undefined;
	function search() {
		clearTimeout(timer);
		timer = setTimeout(() => void load(query.trim()), 250);
	}
	const none = $derived(items?.length === 0 && !shown && !query.trim());
	const count = (item: InvoiceItem) => countInLines(lines, item, gross);

	function insert(item: InvoiceItem) {
		oninsert(item);
		inserted = item;
	}

	/** "23,80 € brutto, im Beleg 20,00 € netto · Stk.": what is stored, and what the document gets if that differs. */
	function priceLine(item: InvoiceItem) {
		const money = (amount: string) => itemPrice(amount, currency, i18n.locale);
		const kind = (withTax: boolean) => tx(withTax ? 'invoice.items.gross' : 'invoice.items.net');
		const own = `${money(item.unit_price)} ${kind(item.price_includes_tax)}`;
		const converted =
			item.price_includes_tax === gross ? own : tx('invoice.items.picker.converted', { own, document: `${money(gross ? item.gross_unit_price : item.net_unit_price)} ${kind(gross)}` });
		return [converted, item.unit].filter(Boolean).join(' · ');
	}

	// a new article, without leaving the document
	let form = $state(emptyItem());
	let errors = $state<FieldErrors>({});
	let failure = $state<string | null>(null);
	let element = $state<HTMLFormElement | null>(null);
	let discarding = $state(false);
	const message = $derived(failure ?? checkMessage(errors));
	$effect(() => {
		dirty = view === 'new' && JSON.stringify(form) !== JSON.stringify(emptyItem());
	});
	const creator = () =>
		new CreateOnce<InvoiceItemInput, InvoiceItem>(
			(input, key) => invoiceItemApi.create(tenant, input, key),
			(created, input) => invoiceItemApi.update(tenant, created.id, input)
		);
	let creation = creator();

	/** The control that was pressed goes away with the change of view: the keyboard moves on to what takes its place. */
	let listView = $state<HTMLDivElement | null>(null);
	async function startNew() {
		form = emptyItem();
		errors = {};
		failure = null;
		inserted = null;
		creation = creator();
		view = 'new';
		await tick();
		element?.querySelector<HTMLElement>('input')?.focus();
	}
	async function back() {
		discarding = false;
		view = 'list';
		await tick();
		listView?.querySelector<HTMLElement>('[data-testid="item-picker-new"]')?.focus();
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		failure = null;
		errors = itemProblems(form);
		if (Object.keys(errors).length > 0) return void focusFirstInvalid(element);
		busy = true;
		try {
			const created = await creation.run(itemInput($state.snapshot(form)));
			void back();
			insert(created);
			query = '';
			void load('');
		} catch (e) {
			if (e instanceof ApiError && e.status === 409) errors = { sku: 'invoice.items.problem.skuTaken' };
			else errors = serverFieldErrors(e, ITEM_FIELDS) ?? {};
			if (Object.keys(errors).length > 0) void focusFirstInvalid(element);
			else failure = notSaved(e);
		} finally {
			busy = false;
		}
	}
</script>

{#if view === 'new'}
	<form bind:this={element} onsubmit={save} oninput={() => (errors = stillWrong(errors, itemProblems(form)))} novalidate class="space-y-4" data-testid="item-picker-form">
		<ErrorBanner {message} />
		<ItemFields bind:form {errors} {currency} />
		<div class="flex gap-2 max-sm:flex-col">
			<Button type="submit" working={busy} failed={!!message} disabled={busy} data-testid="item-save">{tx('invoice.items.picker.save')}</Button>
			<Button type="button" variant="outline" disabled={busy} onclick={() => (dirty ? (discarding = true) : back())} data-testid="item-picker-back">{tx('invoice.items.picker.back')}</Button>
		</div>
	</form>
{:else}
	<div bind:this={listView} class="space-y-3 text-sm">
		{#if !none}
			<Input
				type="search"
				bind:value={query}
				oninput={search}
				onkeydown={(event) => event.key === 'Enter' && event.preventDefault()}
				placeholder={tx('invoice.items.searchHint')}
				aria-label={tx('invoice.items.search')}
				data-testid="item-picker-search"
			/>
		{/if}
		<!-- the live region stays in place, so that screen readers hear every insertion -->
		<p role="status" class={inserted ? '' : 'sr-only'} data-testid="item-inserted">{inserted ? tx('invoice.items.picker.inserted', { name: inserted.name, n: count(inserted) }) : ''}</p>
		{#if failed}
			<LoadError title={tx('invoice.items.loadError')} text={tx('invoice.retryText')} testid="item-picker-error" onretry={() => void load(query.trim())} />
		{:else if !items}
			<p class="sr-only" role="status">{tx('invoice.items.loading')}</p>
			{#each [1, 2, 3] as row (row)}<div class="bg-muted h-10 animate-pulse rounded" aria-hidden="true"></div>{/each}
		{:else if none}
			<div class="space-y-3" data-testid="item-picker-empty">
				<p>{tx(allHidden ? 'invoice.items.picker.allHidden' : 'invoice.items.picker.none')}</p>
				{#if !canManage}
					<p class="text-muted-foreground">{tx(allHidden ? 'invoice.items.picker.allHiddenReadonly' : 'invoice.items.picker.noneReadonly')}</p>
					<Button type="button" variant="outline" onclick={onwrite} data-testid="item-picker-write">{tx('invoice.items.picker.write')}</Button>
				{/if}
			</div>
		{:else if items.length === 0}
			<p role="status">{tx('invoice.items.noHit', { q: shown })}</p>
		{:else}
			<ul class="divide-y">
				{#each items as item (item.id)}
					{@const n = count(item)}
					<li class="flex min-h-14 items-center gap-3 py-2" data-testid="item-option">
						<span class="min-w-0 flex-1 break-words">
							<strong class="block">{item.name}</strong>
							<span class="text-muted-foreground block">{priceLine(item)}{item.sku ? ` · ${item.sku}` : ''}</span>
							{#if n > 0}<span class="text-ui-accent-ink flex items-center gap-1 font-semibold"><Check class="size-4" aria-hidden="true" />{tx('invoice.items.picker.count', { n })}</span>{/if}
						</span>
						<Button type="button" variant="outline" aria-label={tx('invoice.items.picker.insertLabel', { name: item.name })} onclick={() => insert(item)}>{tx('invoice.items.picker.insert')}</Button>
					</li>
				{/each}
			</ul>
			{#if hasMore}<p class="text-muted-foreground">{tx('invoice.items.hasMore')}</p>{/if}
		{/if}
		{#if canManage && items && !failed}
			<Button type="button" variant="outline" class="w-full" onclick={startNew} data-testid="item-picker-new"><Plus aria-hidden="true" />{tx('invoice.items.new')}</Button>
		{/if}
	</div>
{/if}

<ConfirmDialog
	open={discarding}
	title={tx('leave.title')}
	confirmLabel={tx('leave.confirm')}
	cancelLabel={tx('leave.cancel')}
	destructive
	testid="item-picker-back-dialog"
	onconfirm={back}
	oncancel={() => (discarding = false)}
>
	<p>{tx('leave.text')}</p>
</ConfirmDialog>
