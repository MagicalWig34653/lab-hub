<script lang="ts">
	import ArrowDownUp from '@lucide/svelte/icons/arrow-down-up';
	import ListFilter from '@lucide/svelte/icons/list-filter';
	import X from '@lucide/svelte/icons/x';
	import type { Snippet } from 'svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatMoney } from '#lib/format';
	import { i18n, tx } from '#lib/i18n/index.svelte';
	import { chips, clearAll, plainAmount, sortChanges, type Category, type Changes, type Chip, type Params, type Sort, type SortChoice } from '#lib/table/list-state';

	/**
	 * Search, "Filter" with the number of hits behind every value, "Sortierung" for screens without column names, and the set
	 * filters underneath. The same on every table of the hub (card 841EB776); the page keeps the state in its address.
	 */
	let {
		params,
		categories,
		sorts,
		sort,
		onchange,
		total,
		search,
		searchHint,
		resultLabel,
		extraChips = [],
		tableCards = false,
		display,
		testid
	}: {
		params: Params;
		categories: Category[];
		sorts: SortChoice[];
		sort: Sort;
		onchange: (changes: Changes) => void;
		total: number;
		search: string;
		searchHint: string;
		/** "12 Belege" for the button that closes the filter panel. */
		resultLabel: string;
		extraChips?: Chip[];
		/** Tables with `table-cards` lose their column names below 761 px, card lists below `sm`. */
		tableCards?: boolean;
		/** More settings under "Anzeige" (columns); with it the button shows at every width. */
		display?: Snippet;
		testid: string;
	} = $props();

	let dialog = $state<HTMLDialogElement | null>(null);
	let opener = $state<HTMLButtonElement | null>(null);
	let open = $state<'filter' | 'sort' | null>(null);
	let picked = $state('');
	let find = $state('');

	const category = $derived(categories.find((c) => c.key === picked) ?? categories[0]);
	const active = $derived([
		...extraChips,
		...chips(params, categories, {
			from: (date) => tx('table.from', { date }),
			to: (date) => tx('table.to', { date }),
			range: (from, to) => tx('table.range', { from, to }),
			date: (iso) => formatDate(iso, i18n.locale),
			amountFrom: (amount) => tx('table.amountFrom', { amount: formatMoney(amount, 'EUR', i18n.locale) }),
			amountTo: (amount) => tx('table.amountTo', { amount: formatMoney(amount, 'EUR', i18n.locale) })
		})
	]);

	let query = $state('');
	let typed = '';
	// The input follows the address (back button, shared link) but is not overwritten while somebody types.
	$effect(() => {
		const q = params.get('q') ?? '';
		if (q !== typed) {
			query = q;
			typed = q;
		}
	});
	let timer: ReturnType<typeof setTimeout> | undefined;
	function searchNow() {
		clearTimeout(timer);
		timer = setTimeout(() => {
			typed = query.trim();
			onchange({ q: typed || null });
		}, 250);
	}

	function show(which: 'filter' | 'sort', button: HTMLButtonElement) {
		opener = button;
		open = which;
		find = '';
		dialog?.showModal();
		place();
	}

	/** Under the button on a large screen; from below on a phone (the classes do that). */
	function place() {
		if (!dialog || !opener) return;
		if (window.matchMedia('(max-width: 640px)').matches) {
			dialog.style.removeProperty('top');
			dialog.style.removeProperty('left');
			return;
		}
		const box = opener.getBoundingClientRect();
		// without the scrollbar: innerWidth would put the panel underneath it
		const { clientWidth, clientHeight } = document.documentElement;
		dialog.style.left = `${Math.max(8, Math.min(box.left, clientWidth - dialog.offsetWidth - 8))}px`;
		dialog.style.top = `${Math.max(8, Math.min(box.bottom + 6, clientHeight - dialog.offsetHeight - 8))}px`;
	}

	// The content is rendered after `showModal` and differs per category: place again whenever the size changes,
	// otherwise the buttons at the bottom end up below the screen when the toolbar sits low on the page.
	$effect(() => {
		if (!dialog) return;
		const sized = new ResizeObserver(place);
		sized.observe(dialog);
		return () => sized.disconnect();
	});

	function close() {
		dialog?.close();
	}

	function toggle(key: string, value: string, on: boolean) {
		const set = params.getAll(key).filter((v) => v !== value);
		const single = categories.some((c) => c.type === 'options' && c.key === key && c.single);
		onchange({ [key]: on ? (single ? [value] : [...set, value]) : set });
	}

	function years(c: Extract<Category, { type: 'dates' }>, year: string, on: boolean) {
		onchange(on ? { [c.from]: `${year}-01-01`, [c.to]: `${year}-12-31` } : { [c.from]: null, [c.to]: null });
	}

	let amountError = $state(false);
	function amount(key: string, text: string) {
		const value = text.trim() ? plainAmount(text) : '';
		amountError = value === null;
		if (value !== null) onchange({ [key]: value || null });
	}
	const selectedIn = (c: Category) => (c.type === 'options' ? params.getAll(c.key).length : c.type === 'dates' ? Number(!!(params.get(c.from) || params.get(c.to))) : Number(!!(params.get(c.min) || params.get(c.max))));
	const filterCount = $derived(categories.reduce((n, c) => n + selectedIn(c), 0) + extraChips.length);
	const row = 'flex min-h-11 items-center gap-3 rounded-md px-2 text-sm hover:bg-muted';
	const fieldClass = 'bg-card border-input h-11 w-full rounded-md border px-3 text-base sm:text-sm';
</script>

<!-- a turned phone or a resized window: the open panel moves with its button -->
<svelte:window onresize={() => open && place()} />

<div class="mb-3 flex flex-wrap items-center gap-2" data-testid={`${testid}-toolbar`}>
	<Input type="search" class="bg-card min-h-11 min-w-48 flex-1 max-sm:basis-full sm:max-w-md" bind:value={query} oninput={searchNow} placeholder={searchHint} aria-label={search} data-testid={`${testid}-search`} />
	{#if categories.length}
		<Button type="button" variant="outline" class="min-h-11" aria-haspopup="dialog" onclick={(e: MouseEvent) => show('filter', e.currentTarget as HTMLButtonElement)} data-testid={`${testid}-filter`}>
			<ListFilter class="size-4" aria-hidden="true" />
			{tx('table.filter')}
			{#if filterCount}<span class="bg-ui-accent-soft text-ui-accent-ink rounded-full px-2 text-xs font-semibold" aria-label={tx('table.filterActive', { count: filterCount })}>{filterCount}</span>{/if}
		</Button>
	{/if}
	<Button type="button" variant="outline" class="min-h-11 {display ? '' : tableCards ? 'min-[761px]:hidden' : 'sm:hidden'}" aria-haspopup="dialog" onclick={(e: MouseEvent) => show('sort', e.currentTarget as HTMLButtonElement)} data-testid={`${testid}-sort`}>
		<ArrowDownUp class="size-4" aria-hidden="true" />
		{tx('table.display')}
	</Button>
</div>

{#if active.length}
	<ul class="mb-3 flex flex-wrap items-center gap-2" aria-label={tx('table.activeFilters')} data-testid={`${testid}-chips`}>
		{#each active as chip (chip.id)}
			<li class="bg-ui-accent-soft flex min-h-11 items-center rounded-full border pl-3 text-sm sm:min-h-8">
				<span class="py-1 break-all">{chip.text}</span>
				<button
					type="button"
					class="focus-visible:ring-ring/50 inline-flex size-11 shrink-0 items-center justify-center rounded-full focus-visible:ring-3 focus-visible:outline-none sm:size-8"
					aria-label={tx('table.remove', { filter: chip.text })}
					onclick={() => onchange(chip.clear)}
				>
					<X class="size-4" aria-hidden="true" />
				</button>
			</li>
		{/each}
		<li><Button type="button" variant="ghost" class="min-h-11 sm:min-h-8" onclick={() => onchange({ ...clearAll(categories), ...Object.assign({}, ...extraChips.map((c) => c.clear)) })} data-testid={`${testid}-clear`}>{tx('table.clearAll')}</Button></li>
	</ul>
{/if}

<dialog
	bind:this={dialog}
	class="bg-card text-foreground fixed m-0 max-h-[85dvh] w-full max-w-[36rem] overflow-hidden rounded-xl border p-0 shadow-lg backdrop:bg-black/40 max-sm:top-auto max-sm:bottom-0 max-sm:max-w-none max-sm:rounded-b-none"
	aria-label={tx(open === 'sort' ? 'table.display' : 'table.filter')}
	data-testid={`${testid}-panel`}
	onclose={() => (open = null)}
	onclick={(e) => e.target === dialog && close()}
>
	{#if open === 'sort'}
		<div class="max-h-[85dvh] overflow-y-auto p-3">
			<h2 class="panel-title px-2 pb-2">{tx('table.display')}</h2>
			<p class="text-muted-foreground px-2 pb-1 text-sm">{tx('table.sortBy')}</p>
			<fieldset>
				<legend class="sr-only">{tx('table.sortBy')}</legend>
				{#each sorts as choice (choice.key)}
					<label class={row}>
						<input type="radio" name={`${testid}-sort`} class="accent-ui-accent size-5" checked={sort.key === choice.key} onchange={() => onchange(sortChanges({ key: choice.key, desc: choice.desc === true }))} />
						{choice.label}
					</label>
				{/each}
			</fieldset>
			<div class="mt-2 border-t pt-2">
				<label class={row}>
					<input type="checkbox" class="accent-ui-accent size-5" checked={sort.desc} onchange={(e) => onchange(sortChanges({ key: sort.key, desc: e.currentTarget.checked }))} data-testid={`${testid}-descending`} />
					{tx('table.descending')}
				</label>
			</div>
			{#if display}<div class="mt-2 border-t pt-2">{@render display()}</div>{/if}
			<div class="flex justify-end px-2 pt-2"><Button type="button" class="min-h-11" onclick={close}>{tx('table.done')}</Button></div>
		</div>
	{:else if open === 'filter' && category}
		<div class="flex max-h-[85dvh] flex-col">
			<div class="flex min-h-0 flex-1 flex-col sm:flex-row">
				<ul class="flex shrink-0 gap-1 overflow-x-auto border-b p-2 sm:w-56 sm:flex-col sm:overflow-y-auto sm:border-r sm:border-b-0" role="list">
					{#each categories as c (c.key)}
						<li>
							<button
								type="button"
								class="focus-visible:ring-ring/50 flex min-h-11 w-full items-center gap-2 rounded-md px-3 text-sm whitespace-nowrap focus-visible:ring-3 focus-visible:outline-none {c.key === category.key ? 'bg-ui-accent-soft font-semibold' : 'hover:bg-muted'}"
								aria-current={c.key === category.key ? 'true' : undefined}
								onclick={() => ((picked = c.key), (find = ''))}
								data-testid={`${testid}-category-${c.key}`}
							>
								{c.label}
								{#if selectedIn(c)}<span class="text-ui-accent-ink text-xs">{selectedIn(c)}</span>{/if}
							</button>
						</li>
					{/each}
				</ul>
				<div class="min-h-0 flex-1 overflow-y-auto p-2 sm:min-h-72" data-testid={`${testid}-values`}>
					{#if category.type === 'options'}
						{@const c = category}
						{#if c.options.length > 8}
							<Input type="search" class="mb-2 min-h-11" bind:value={find} placeholder={tx('table.findValue')} aria-label={tx('table.findValue')} />
						{/if}
						<fieldset>
							<legend class="sr-only">{c.label}</legend>
							{#each c.options.filter((o) => !find || o.label.toLocaleLowerCase().includes(find.toLocaleLowerCase())) as option (option.value)}
								<label class={row}>
									<input type="checkbox" class="accent-ui-accent size-5 shrink-0" checked={params.getAll(c.key).includes(option.value)} onchange={(e) => toggle(c.key, option.value, e.currentTarget.checked)} />
									<span class="min-w-0 flex-1 break-words">{option.label}</span>
									<span class="text-muted-foreground tabular-nums">{option.count}</span>
								</label>
							{:else}
								<p class="text-muted-foreground px-2 py-3 text-sm">{tx('table.nothingToChoose')}</p>
							{/each}
						</fieldset>
					{:else if category.type === 'dates'}
						{@const c = category}
						<div class="grid gap-3 px-2 py-1 sm:grid-cols-2">
							<label class="text-sm">{tx('table.dateFrom')}<input type="date" class={fieldClass} value={params.get(c.from) ?? ''} onchange={(e) => onchange({ [c.from]: e.currentTarget.value || null })} data-testid={`${testid}-from`} /></label>
							<label class="text-sm">{tx('table.dateTo')}<input type="date" class={fieldClass} value={params.get(c.to) ?? ''} onchange={(e) => onchange({ [c.to]: e.currentTarget.value || null })} data-testid={`${testid}-to`} /></label>
						</div>
						<fieldset class="mt-2">
							<legend class="sr-only">{c.label}</legend>
							{#each c.presets ?? [] as preset (preset.label)}
								<label class={row}>
									<input type="checkbox" class="accent-ui-accent size-5" checked={params.get(c.from) === preset.from && params.get(c.to) === preset.to} onchange={(e) => onchange(e.currentTarget.checked ? { [c.from]: preset.from, [c.to]: preset.to } : { [c.from]: null, [c.to]: null })} />
									<span class="flex-1">{preset.label}</span>
								</label>
							{/each}
							{#each c.years as option (option.value)}
								<label class={row}>
									<input type="checkbox" class="accent-ui-accent size-5" checked={params.get(c.from) === `${option.value}-01-01` && params.get(c.to) === `${option.value}-12-31`} onchange={(e) => years(c, option.value, e.currentTarget.checked)} />
									<span class="flex-1">{option.label}</span>
									<span class="text-muted-foreground tabular-nums">{option.count}</span>
								</label>
							{/each}
						</fieldset>
					{:else}
						{@const c = category}
						<div class="grid gap-3 px-2 py-1 sm:grid-cols-2">
							<label class="text-sm">{tx('table.amountMin')}<input type="text" inputmode="decimal" class={fieldClass} value={params.get(c.min)?.replace('.', i18n.locale === 'de' ? ',' : '.') ?? ''} onchange={(e) => amount(c.min, e.currentTarget.value)} data-testid={`${testid}-min`} /></label>
							<label class="text-sm">{tx('table.amountMax')}<input type="text" inputmode="decimal" class={fieldClass} value={params.get(c.max)?.replace('.', i18n.locale === 'de' ? ',' : '.') ?? ''} onchange={(e) => amount(c.max, e.currentTarget.value)} data-testid={`${testid}-max`} /></label>
						</div>
						{#if amountError}<p role="alert" class="text-destructive px-2 text-sm">{tx('table.amountInvalid')}</p>{/if}
					{/if}
				</div>
			</div>
			<div class="flex justify-between gap-2 border-t p-3">
				<Button type="button" variant="ghost" class="min-h-11" disabled={!filterCount} onclick={() => onchange(clearAll(categories))}>{tx('table.clearAll')}</Button>
				<Button type="button" class="min-h-11" onclick={close} data-testid={`${testid}-show`}>{resultLabel}</Button>
			</div>
		</div>
	{/if}
</dialog>
<p class="sr-only" role="status">{tx('table.results', { count: total })}</p>
