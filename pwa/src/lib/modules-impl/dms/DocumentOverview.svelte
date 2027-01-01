<script lang="ts">
	import type { DmsDocumentKind } from '#lib/api/client';
	import SlidersHorizontal from '@lucide/svelte/icons/sliders-horizontal';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { untrack } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import ArrowDown from '@lucide/svelte/icons/arrow-down';
	import ArrowUp from '@lucide/svelte/icons/arrow-up';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { dmsApi, type DmsCurrencyTotal, type DmsDocument, type DmsDocumentSource, type DmsExtraction, type DmsFacets, type DmsProcessing, type DmsSearchHit, type DmsSelectionItem } from '#lib/api/client';
	import { flip } from 'svelte/animate';
	import { cubicIn } from 'svelte/easing';
	import { fly } from 'svelte/transition';
	import { glide } from '#lib/motion/glide';
	import { motionMs } from '#lib/motion/duration';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatNumber } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import KindBadge from './KindBadge.svelte';
	import { builtInRow, ownKinds } from './kinds';
	import { loadMasters, nameOf, type Masters } from './masters';
	import {
		KIND_LABEL,
		KINDS,
		SOURCES,
		SOURCE_LABEL,
		activePreset,
		defaultOrder,
		formatMoney,
		hasAnyFilter,
		isOverdue,
		localToday,
		normalizeAmount,
		parseFilters,
		presetRange,
		toListQuery,
		toSearchQuery,
		toTotalsQuery,
		usesListRoute,
		type DatePreset,
		type SortKey
	} from './overview';
	import { P } from './permissions';
	import { parseSnippet } from './snippet';
	import { isProcessingOver, isQuarantined } from './upload.svelte';
	import UploadPanel from './UploadPanel.svelte';
	import DocumentThumb from './DocumentThumb.svelte';
	import SavedViews from './SavedViews.svelte';
	import BulkBar from './BulkBar.svelte';
	import { viewFilter } from './views';

	/**
	 * Central document table (WP-F4c, WP-F4d): one calm overview for all document kinds. Filters, sorting and the search term live in the URL.
	 * Everything runs on `GET …/search` (snippets, facets, several tags, extraction filters, source, open suggestions, sorting; WP-D9); only the
	 * trash runs on `GET …/documents`. The sum per currency of the whole filtered set comes from `GET …/documents?totals=true`.
	 */
	let { tenant }: { tenant: string } = $props();
	// The page is re-keyed on tenant switch, so the tenant is fixed for the lifetime of this component.
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	interface Row {
		id: string;
		title: string;
		doc_date?: string | null;
		document_type_id?: string | null;
		kind_conflict?: string | null;
		kind?: string | null;
		correspondent_id?: string | null;
		asn?: number | null;
		status: DmsDocument['status'];
		snippet?: string | null;
		created_at: string;
		extraction?: DmsExtraction | null;
		source?: DmsDocumentSource;
		/** Open suggestions of the document (server count). */
		open_suggestions?: number;
		/** A thumbnail (role `thumbnail`) exists (WP-PA4). */
		has_thumbnail?: boolean;
		/** Revision for the bulk edit (WP-PA5). */
		rev?: number;
	}

	const fromDoc = (d: DmsDocument): Row => ({ ...d, extraction: d.extraction ?? null });
	const fromHit = (h: DmsSearchHit): Row => ({ ...h, extraction: h.extraction ?? null });

	// --- filter state lives in the URL (reload, back button, shareable) ---
	const f = $derived(parseFilters(new URLSearchParams(page.url.searchParams.toString())));
	const listRoute = $derived(usesListRoute(f));
	const searching = $derived(f.q !== '' && !listRoute);
	const filterKey = $derived(JSON.stringify(f));
	const today = $derived(localToday());
	const preset = $derived(activePreset(f, today));

	// Two quick changes must both survive: the second starts from the URL the first one is navigating to.
	let pending: URLSearchParams | null = null;
	$effect(() => {
		void page.url.search;
		pending = null;
	});

	function setParams(update: Record<string, string | null>) {
		const next = new URLSearchParams((pending ?? page.url.searchParams).toString());
		for (const [key, value] of Object.entries(update)) {
			if (value === null || value === '') next.delete(key);
			else next.set(key, value);
		}
		pending = next;
		const text = next.toString();
		void goto(text ? `?${text}` : page.url.pathname, { replace: true, reset: false });
	}

	let masters = $state<Masters>({ types: [], tags: [], fields: [], paths: [], contacts: [] });
	let rows = $state<Row[]>([]);
	let nextCursor = $state<string | null>(null);
	/** All matches on the server; the list shows them page by page. */
	let total = $state<number | null>(null);
	let facets = $state<DmsFacets | null>(null);
	let loading = $state(true);
	let error = $state<string | null>(null);
	let seq = 0;
	let qInput = $state('');
	let searchInput = $state<HTMLInputElement | null>(null);
	let tableEl = $state<HTMLTableElement | null>(null);
	let active = $state(0);
	let minInvalid = $state(false);
	let maxInvalid = $state(false);

	// A primitive: the input is only overwritten when the term in the URL really changes (not on every filter change).
	const urlTerm = $derived(f.q);
	$effect(() => {
		qInput = urlTerm;
	});

	void loadMasters(tenantId).then((m) => (masters = m));

	const canSuggestions = $derived(workspace.can(P.suggestionRead));

	// --- sum per currency of the whole filtered set (never of the loaded rows only) ---
	let totals = $state<DmsCurrencyTotal[]>([]);
	let totalsSeq = 0;
	async function loadTotals() {
		const mine = ++totalsSeq;
		if (f.q && !f.trash) {
			totals = [];
			return;
		}
		try {
			const result = await dmsApi.documents(tenantId, toTotalsQuery(f, today));
			if (mine === totalsSeq) totals = result.totals ?? [];
		} catch {
			if (mine === totalsSeq) totals = []; // the sum is a convenience; the table works without it
		}
	}
	const showTotals = $derived(!(f.q && !f.trash) && totals.length > 0);

	async function load(reset: boolean) {
		const mine = ++seq;
		loading = true;
		error = null;
		const cursor = reset ? null : nextCursor;
		if (reset) void loadTotals();
		try {
			let items: Row[];
			let next: string | null | undefined;
			let all: number | null | undefined;
			if (listRoute) {
				const result = await dmsApi.documents(tenantId, { ...toListQuery(f, today, cursor), count: reset });
				items = result.items.map(fromDoc);
				next = result.next_cursor;
				all = result.total;
				if (mine === seq) facets = null;
			} else {
				const result = await dmsApi.search(tenantId, { ...toSearchQuery(f, cursor, 25, today), count: reset });
				items = result.items.map(fromHit);
				next = result.next_cursor;
				all = result.total;
				if (mine === seq) facets = result.facets ?? null;
			}
			if (mine !== seq) return;
			const list = reset ? items : [...rows, ...items];
			still = Math.max(rows.length, list.length) > MAX_ANIMATED_ROWS;
			rows = list;
			if (reset) total = all ?? null;
			nextCursor = next ?? null;
			void loadProcessing(items);
			if (reset) active = 0;
		} catch (e) {
			if (mine === seq) error = errorMessage(e);
		} finally {
			if (mine === seq) loading = false;
		}
	}

	// --- processing / quarantine marker: the table rows carry no ingest state, so recent unarchived rows are asked ---
	let processing = $state<Record<string, DmsProcessing>>({});
	const RECENT_MS = 3 * 24 * 3600 * 1000;

	async function parallel<T>(items: T[], run: (item: T) => Promise<void>, workers: number) {
		let index = 0;
		const worker = async () => {
			while (index < items.length) {
				const item = items[index++];
				try {
					await run(item);
				} catch {
					// convenience data; the table works without it
				}
			}
		};
		await Promise.all(Array.from({ length: workers }, worker));
	}

	async function loadProcessing(items: Row[]) {
		const wanted = items.filter((r) => r.status !== 'archived' && Date.now() - Date.parse(r.created_at) < RECENT_MS);
		await parallel(wanted, async (row) => void (processing[row.id] = await dmsApi.processing(tenantId, row.id)), 3);
	}

	const extractionOf = (row: Row): DmsExtraction | null => row.extraction ?? null;

	$effect(() => {
		void filterKey;
		untrack(() => {
			// A running bulk edit keeps its documents; it reports when it is over.
			if (!bulkRunning) {
				selected = new Map();
				bulkNotice = null;
			}
			void load(true);
		});
	});

	// --- WP-PA5: multi-select and bulk edit (not in the trash) ---
	/** Selected documents by id. "Select all" means every match, so the selection also holds documents the list has not loaded. */
	let selected = $state.raw<Map<string, DmsSelectionItem>>(new Map());
	let selecting = $state(false);
	let bulkRunning = $state(false);
	let bulkNotice = $state<{ text: string; partial: boolean } | null>(null);
	const canBulk = $derived(workspace.can(P.documentUpdate) && !f.trash);
	const selectedItems = $derived([...selected.values()]);
	const matches = $derived(Math.max(total ?? 0, rows.length));
	const allSelected = $derived(rows.length > 0 && selected.size >= matches && rows.every((r) => selected.has(r.id)));
	const targetOf = (r: Row): DmsSelectionItem => ({ id: r.id, rev: r.rev ?? 0, title: r.title });

	function toggleRow(row: Row) {
		const next = new Map(selected);
		if (!next.delete(row.id)) next.set(row.id, targetOf(row));
		selected = next;
		bulkNotice = null;
	}
	async function loadSelection(): Promise<DmsSelectionItem[]> {
		const query = toSearchQuery(f, null, 25, today);
		return (await dmsApi.searchSelection(tenantId, { ...query, cursor: undefined, limit: undefined, facets: undefined })).items;
	}
	async function toggleAll() {
		bulkNotice = null;
		if (allSelected) return void (selected = new Map());
		if (!nextCursor) return void (selected = new Map(rows.map((r) => [r.id, targetOf(r)])));
		const key = filterKey;
		selecting = true;
		error = null;
		try {
			const items = await loadSelection();
			if (key !== filterKey) return;
			selected = new Map(items.map((x) => [x.id, x]));
			total = items.length;
		} catch (e) {
			if (key === filterKey) error = errorMessage(e);
		} finally {
			selecting = false;
		}
	}
	async function bulkDone(left: string[], message: string) {
		selected = new Map(left.flatMap((id) => (selected.has(id) ? [[id, selected.get(id)!]] : [])));
		bulkNotice = { text: message, partial: left.length > 0 };
		void load(true);
		if (left.length === 0) return;
		// What was left over may have been changed meanwhile: take the current revisions, so that a new attempt works.
		try {
			const current = new Map((await loadSelection()).map((x) => [x.id, x]));
			selected = new Map([...selected].map(([id, item]) => [id, current.get(id) ?? item]));
		} catch {
			// the next attempt names the reason
		}
	}

	/**
	 * One animation per row (tick of the checkbox, rows that move or leave) is too much for a long list: hundreds at once cost the
	 * browser tab hundreds of megabytes. Above this number of rows the list changes without motion (`many-rows` in layout.css).
	 */
	const MAX_ANIMATED_ROWS = 50;
	let still = $state(false);
	const rowMs = (ms: number) => (still ? 0 : motionMs(ms));
	const count = (value: number) => formatNumber(value, i18n.locale);

	/** Documents uploaded in this session appear (and processing results update) without a manual reload. */
	function refreshAfterUpload() {
		if (!f.trash) void load(true);
	}

	// --- keyboard: arrows/j/k/Home/End move between rows, Enter opens, "/" focuses the search ---
	function links(): HTMLAnchorElement[] {
		return tableEl ? Array.from(tableEl.querySelectorAll<HTMLAnchorElement>('a[data-row-link]')) : [];
	}

	function focusRow(index: number) {
		const all = links();
		if (all.length === 0) return;
		const clamped = Math.max(0, Math.min(all.length - 1, index));
		active = clamped;
		all[clamped].focus();
	}

	function onTableKey(event: KeyboardEvent) {
		const all = links();
		const current = all.indexOf(document.activeElement as HTMLAnchorElement);
		if (current < 0 || event.altKey || event.ctrlKey || event.metaKey) return;
		const move: Record<string, number> = { ArrowDown: current + 1, j: current + 1, ArrowUp: current - 1, k: current - 1, Home: 0, End: all.length - 1 };
		if (event.key in move) {
			event.preventDefault();
			focusRow(move[event.key]);
		}
	}

	function onWindowKey(event: KeyboardEvent) {
		const target = event.target as HTMLElement | null;
		if (event.key !== '/' || event.ctrlKey || event.metaKey || event.altKey) return;
		if (target && ['INPUT', 'TEXTAREA', 'SELECT'].includes(target.tagName)) return;
		event.preventDefault();
		searchInput?.focus();
	}

	// --- filter actions ---
	function toggleTag(id: string) {
		setParams({ tags: (f.tags.includes(id) ? f.tags.filter((x) => x !== id) : [...f.tags, id]).join(',') });
	}

	function applyPreset(p: DatePreset | null) {
		if (p === null || p === preset) return setParams({ from: null, to: null });
		const range = presetRange(p, today);
		setParams({ from: range.from, to: range.to });
	}

	function commitAmount(which: 'min' | 'max', text: string) {
		const value = text.trim() === '' ? '' : normalizeAmount(text);
		if (value === null) {
			if (which === 'min') minInvalid = true;
			else maxInvalid = true;
			return;
		}
		if (which === 'min') minInvalid = false;
		else maxInvalid = false;
		setParams({ [which]: value });
	}

	/** Sort and direction are one select; the default (newest received first) leaves the URL clean. */
	const sortValue = $derived(`${f.sort}:${f.order}`);
	function applySort(sort: SortKey, order: 'asc' | 'desc') {
		const isDefault = sort === 'received' && order === 'desc';
		setParams({ sort: isDefault ? null : sort, order: isDefault ? null : order });
	}
	function onSortSelect(value: string) {
		const [sort, order] = value.split(':') as [SortKey, 'asc' | 'desc'];
		applySort(sort, order);
	}
	/** Column header: first click = default direction, second = reversed, third = back to the default order. */
	function cycleSort(key: Exclude<SortKey, 'received'>) {
		if (f.sort !== key) return applySort(key, defaultOrder(key));
		if (f.order === defaultOrder(key)) return applySort(key, f.order === 'asc' ? 'desc' : 'asc');
		applySort('received', 'desc');
	}
	const ariaSort = (key: SortKey) => (f.sort === key ? (f.order === 'asc' ? 'ascending' : 'descending') : 'none');

	const SORT_OPTIONS = [
		['received:desc', 'dms.sort.received.desc'],
		['received:asc', 'dms.sort.received.asc'],
		['date:desc', 'dms.sort.date.desc'],
		['date:asc', 'dms.sort.date.asc'],
		['amount:desc', 'dms.sort.amount.desc'],
		['amount:asc', 'dms.sort.amount.asc'],
		['due:asc', 'dms.sort.due.asc'],
		['due:desc', 'dms.sort.due.desc']
	] as const;

	/** One filter "Art": a built-in kind (with the own kinds counting as it) or one own kind. */
	function chooseKindFilter(value: string) {
		const builtIn = value.startsWith('kind:');
		setParams({ kind: builtIn ? value.slice(5) : null, type: builtIn || !value ? null : value });
	}

	let conflicts = $state(0);
	$effect(() => {
		const tenant = tenantId;
		dmsApi.kindConflicts(tenant).then(
			(r) => (conflicts = r.count),
			() => (conflicts = 0)
		);
	});
	async function acknowledgeConflicts() {
		await dmsApi.acknowledgeKindConflicts(tenantId);
		conflicts = 0;
		setParams({ conflict: null });
	}

	const facetName = (kind: 'document_type' | 'tag' | 'correspondent' | 'year', value: string) =>
		kind === 'document_type' ? nameOf(masters.types, value) || value : kind === 'tag' ? nameOf(masters.tags, value) || value : kind === 'correspondent' ? nameOf(masters.contacts, value) || value : value;

	const facetPressed = (kind: string, value: string) =>
		kind === 'document_type'
			? f.type === value
			: kind === 'correspondent'
				? f.corr === value
				: kind === 'tag'
					? f.tags.includes(value)
					: f.from === `${value}-01-01` && f.to === `${value}-12-31`;

	function facetToggle(kind: string, value: string) {
		if (kind === 'document_type') setParams({ type: f.type === value ? null : value });
		else if (kind === 'correspondent') setParams({ corr: f.corr === value ? null : value });
		else if (kind === 'tag') toggleTag(value);
		else if (facetPressed(kind, value)) setParams({ from: null, to: null });
		else setParams({ from: `${value}-01-01`, to: `${value}-12-31` });
	}

	const facetGroups = $derived(
		facets
			? ([
					['document_type', 'dms.facet.type', facets.document_type],
					['correspondent', 'dms.facet.correspondent', facets.correspondent],
					['tag', 'dms.facet.tag', facets.tag],
					['year', 'dms.facet.year', facets.year]
				] as const).filter(([, , entries]) => entries && entries.length > 0)
			: []
	);

	const statusText = {
		processing: 'dms.status.processing',
		needs_review: 'dms.status.needsReview',
		archived: 'dms.status.archived'
	} as const;

	const detailsOpen = $derived(Boolean(f.type || f.corr || f.tags.length || f.from || f.to || f.trash || f.open || f.cur || f.source));
	/** Phone: the filters are folded behind one button, so the list starts on the first screen. */
	let filtersOpen = $state(false);
	const activeFilters = $derived([f.kind, f.min, f.max, f.due, f.type, f.corr, f.tags.length, f.from || f.to, f.trash, f.open, f.cur, f.source].filter(Boolean).length);
	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	// time range: one segmented control (a scroll row on a phone, never a second line)
	const presetClass = 'text-muted-foreground hover:text-foreground aria-pressed:bg-card aria-pressed:text-ui-accent-ink aria-pressed:shadow-sm h-8 shrink-0 rounded-md px-3 max-sm:px-2.5 text-[13px] font-medium whitespace-nowrap';
	const thClass = 'px-3 py-2 text-left font-medium';
</script>

<svelte:window onkeydown={onWindowKey} onbeforeunload={(e) => bulkRunning && e.preventDefault()} />

<PageHeader title={tx('dms.title')} lead={tx('dms.overview.lead')} />

{#if workspace.can('dms.document.create')}
	<UploadPanel tenant={tenantId} onSettled={refreshAfterUpload} />
{/if}

{#if conflicts > 0}
	<div class="panel mb-4 flex flex-wrap items-center gap-3 text-sm" role="status" data-testid="dms-kind-conflicts">
		<p class="min-w-48 flex-1">{tx(conflicts === 1 ? 'dms.kind.conflictOne' : 'dms.kind.conflictMany', { count: conflicts })}</p>
		<Button type="button" variant="outline" size="sm" aria-pressed={f.conflict} onclick={() => setParams({ conflict: f.conflict ? null : '1' })} data-testid="dms-kind-conflicts-show">
			{tx(f.conflict ? 'dms.kind.conflictAll' : 'dms.kind.conflictShow')}
		</Button>
		{#if workspace.can('dms.document.update')}
			<Button type="button" variant="ghost" size="sm" onclick={acknowledgeConflicts} data-testid="dms-kind-conflicts-done">{tx('dms.kind.conflictDone')}</Button>
		{/if}
	</div>
{/if}

<section aria-labelledby="dms-list-title" aria-busy={loading} class="panel space-y-4">
	<h2 id="dms-list-title" class="sr-only">{tx('dms.list.title')}</h2>

	<form
		role="search"
		class="flex flex-wrap gap-2"
		onsubmit={(e) => {
			e.preventDefault();
			setParams({ q: qInput.trim() });
		}}
	>
		<label class="min-w-48 flex-1">
			<span class="sr-only">{tx('dms.search.label')}</span>
			<Input type="search" bind:ref={searchInput} bind:value={qInput} placeholder={tx('dms.search.placeholder')} data-testid="dms-search" />
		</label>
		<Button type="submit" data-testid="dms-search-submit">{tx('dms.search.submit')}</Button>
	</form>
	<p class="text-muted-foreground text-[13px] max-[760px]:hidden">{tx('dms.search.shortcuts')}</p>

	<SavedViews tenant={tenantId} current={viewFilter(new URLSearchParams(page.url.search))} canSave={hasAnyFilter(f)} />

	<div class="flex flex-wrap items-center gap-2">
	<div class="bg-muted flex max-w-full gap-1 overflow-x-auto rounded-lg p-1" role="group" aria-label={tx('dms.preset.label')} data-testid="dms-presets" use:glide={'[aria-pressed="true"]'}>
		{#each [['today', 'dms.preset.today'], ['week', 'dms.preset.week'], ['month', 'dms.preset.month'], ['year', 'dms.preset.year']] as const as [key, label] (key)}
			<button type="button" class={presetClass} aria-pressed={preset === key} onclick={() => applyPreset(key)} data-testid={`dms-preset-${key}`}>{tx(label)}</button>
		{/each}
		<button type="button" class={presetClass} aria-pressed={!f.from && !f.to} onclick={() => applyPreset(null)} data-testid="dms-preset-all">{tx('dms.preset.all')}</button>
	</div>
		<Button type="button" variant="outline" class="min-[761px]:hidden" aria-expanded={filtersOpen} aria-controls="dms-filter-area" onclick={() => (filtersOpen = !filtersOpen)} data-testid="dms-filter-toggle">
			<SlidersHorizontal class="size-4" aria-hidden="true" />
			{tx('dms.filter.toggle')}{activeFilters ? ` (${activeFilters})` : ''}
		</Button>
		{#if hasAnyFilter(f)}
			<Button
				type="button"
				variant="ghost"
				size="sm"
				class="ml-auto"
				onclick={() => setParams({ q: null, type: null, corr: null, tags: null, from: null, to: null, trash: null, kind: null, min: null, max: null, cur: null, due: null, sort: null, order: null, open: null, source: null, conflict: null })}
				data-testid="dms-filter-reset"
			>
				{tx('dms.filter.reset')}
			</Button>
		{/if}
	</div>

	<div id="dms-filter-area" class="space-y-3 {filtersOpen ? '' : 'max-[760px]:hidden'}">
	<div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-5" data-testid="dms-quickfilters">
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.filter.kind')}</span>
			<select class={selectClass} value={f.type || (f.kind ? `kind:${f.kind}` : '')} onchange={(e) => chooseKindFilter(e.currentTarget.value)} data-testid="dms-filter-kind">
				<option value="">{tx('dms.filter.all')}</option>
				{#each KINDS as kind (kind)}<option value={`kind:${kind}`}>{builtInRow(masters.types, kind)?.name ?? tx(KIND_LABEL[kind])}</option>{/each}
				{#if ownKinds(masters.types).length}
					<optgroup label={tx('dms.kind.own')}>
						{#each ownKinds(masters.types) as type (type.id)}<option value={type.id}>{type.name}</option>{/each}
					</optgroup>
				{/if}
			</select>
		</label>
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.filter.amountMin')}</span>
			<Input type="text" inputmode="decimal" value={f.min} aria-invalid={minInvalid} onchange={(e) => commitAmount('min', e.currentTarget.value)} data-testid="dms-filter-min" />
		</label>
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.filter.amountMax')}</span>
			<Input type="text" inputmode="decimal" value={f.max} aria-invalid={maxInvalid} onchange={(e) => commitAmount('max', e.currentTarget.value)} data-testid="dms-filter-max" />
		</label>
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.filter.due')}</span>
			<select class={selectClass} value={f.due} onchange={(e) => setParams({ due: e.currentTarget.value })} data-testid="dms-filter-due">
				<option value="">{tx('dms.filter.all')}</option>
				<option value="overdue">{tx('dms.filter.due.overdue')}</option>
				<option value="week">{tx('dms.filter.due.week')}</option>
				<option value="due">{tx('dms.filter.due.due')}</option>
			</select>
		</label>
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.sort.label')}</span>
			<select class={selectClass} value={sortValue} onchange={(e) => onSortSelect(e.currentTarget.value)} data-testid="dms-sort">
				{#each SORT_OPTIONS as [value, label] (value)}<option {value}>{tx(label)}</option>{/each}
			</select>
		</label>
	</div>
	{#if minInvalid || maxInvalid}
		<p role="alert" class="text-destructive text-xs" data-testid="dms-amount-invalid">{tx('dms.filter.amountInvalid')}</p>
	{/if}

	<details class="rounded-lg border px-3 py-1.5 open:pb-3" open={detailsOpen} data-testid="dms-filters">
		<summary class="cursor-pointer py-1 text-sm font-medium">{tx('dms.filter.more')}</summary>
		<div class="mt-3 grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
			<label class="text-sm">
				<span class="mb-1 block">{tx('dms.filter.sender')}</span>
				<select class={selectClass} value={f.corr} onchange={(e) => setParams({ corr: e.currentTarget.value })} data-testid="dms-filter-corr">
					<option value="">{tx('dms.filter.all')}</option>
					{#each masters.contacts as contact (contact.id)}<option value={contact.id}>{contact.name}</option>{/each}
				</select>
			</label>
			<label class="text-sm">
				<span class="mb-1 block">{tx('dms.filter.source')}</span>
				<select class={selectClass} value={f.source} onchange={(e) => setParams({ source: e.currentTarget.value })} data-testid="dms-filter-source">
					<option value="">{tx('dms.filter.all')}</option>
					{#each SOURCES as source (source)}<option value={source}>{tx(SOURCE_LABEL[source])}</option>{/each}
				</select>
			</label>
			<label class="text-sm">
				<span class="mb-1 block">{tx('dms.filter.currency')}</span>
				<Input type="text" maxlength={3} value={f.cur} placeholder="EUR" onchange={(e) => setParams({ cur: e.currentTarget.value.trim().toUpperCase() })} data-testid="dms-filter-cur" />
			</label>
			<label class="text-sm">
				<span class="mb-1 block">{tx('dms.filter.dateFrom')}</span>
				<Input type="date" value={f.from} onchange={(e) => setParams({ from: e.currentTarget.value })} data-testid="dms-filter-from" />
			</label>
			<label class="text-sm">
				<span class="mb-1 block">{tx('dms.filter.dateTo')}</span>
				<Input type="date" value={f.to} onchange={(e) => setParams({ to: e.currentTarget.value })} data-testid="dms-filter-to" />
			</label>
		</div>
		<p class="text-muted-foreground mt-1 text-xs">{tx(listRoute ? 'dms.filter.dateHintList' : 'dms.filter.dateHintSearch')}</p>
		{#if masters.tags.length > 0}
			<fieldset class="mt-3">
				<legend class="mb-1 text-sm">{tx('dms.field.tags')}</legend>
				<div class="flex flex-wrap gap-x-4 gap-y-1">
					{#each masters.tags as tag (tag.id)}
						<label class="flex items-center gap-2 text-sm">
							<input type="checkbox" checked={f.tags.includes(tag.id)} onchange={() => toggleTag(tag.id)} data-testid={`dms-filter-tag-${tag.name}`} />
							{tag.name}
						</label>
					{/each}
				</div>
			</fieldset>
		{/if}
		<div class="mt-3 flex flex-wrap items-center justify-between gap-2">
			<div class="flex flex-wrap gap-x-5 gap-y-1">
				{#if canSuggestions}
					<label class="flex items-center gap-2 text-sm">
						<input type="checkbox" checked={f.open} onchange={(e) => setParams({ open: e.currentTarget.checked ? '1' : null })} data-testid="dms-filter-open" />
						{tx('dms.filter.openSuggestions')}
					</label>
				{/if}
				<label class="flex items-center gap-2 text-sm">
					<input type="checkbox" checked={f.trash} onchange={(e) => setParams({ trash: e.currentTarget.checked ? '1' : null })} data-testid="dms-trash-toggle" />
					{tx('dms.filter.trash')}
				</label>
			</div>
		</div>

	</details>
	</div>

	{#if listRoute}
		<p class="text-muted-foreground text-xs" data-testid="dms-list-route-hint">{tx('dms.filter.listRouteTrash')}</p>
	{/if}

	{#if facetGroups.length > 0}
		<div class="space-y-2" data-testid="dms-facets">
			{#each facetGroups as [kind, labelKey, entries] (kind)}
				<div class="flex flex-wrap items-center gap-2" role="group" aria-label={tx(labelKey)}>
					<span class="text-muted-foreground text-xs">{tx(labelKey)}</span>
					{#each entries ?? [] as entry (entry.value)}
						<button
							type="button"
							class="filter-chip hover:bg-muted aria-pressed:text-ui-accent-ink min-h-8 rounded-full border px-3 py-1 text-xs"
							aria-pressed={facetPressed(kind, entry.value)}
							onclick={() => facetToggle(kind, entry.value)}
							data-testid={`dms-facet-${kind}`}
						>
							{facetName(kind, entry.value)} {#key entry.count}<span class="count-in">({entry.count})</span>{/key}
						</button>
					{/each}
				</div>
			{/each}
		</div>
	{/if}

	<ErrorBanner message={error} />
	{#if error && !loading}
		<div><Button type="button" variant="outline" onclick={() => load(true)} data-testid="dms-retry">{tx('common.retry')}</Button></div>
	{/if}

	<div class="flex flex-wrap items-center gap-x-4 gap-y-1">
		{#if canBulk && rows.length > 0}
			<label class="inline-flex min-h-10 items-center gap-2 text-sm">
				<input type="checkbox" class="accent-ui-accent size-5" checked={allSelected} indeterminate={selected.size > 0 && !allSelected} disabled={selecting || bulkRunning} onchange={toggleAll} data-testid="dms-select-all" />
				{selecting ? tx('dms.bulk.selecting') : tx('dms.bulk.selectAll', { count: count(matches) })}
			</label>
		{/if}
		<p role="status" aria-live="polite" class="text-muted-foreground text-sm" data-testid="dms-count" hidden={Boolean(error) && rows.length === 0}>
			{#if loading && rows.length === 0}
				{tx('common.loading')}
			{:else if f.trash}
				{tx('dms.list.countTrash', { count: count(rows.length), total: count(matches) })}
			{:else}
				{tx(searching ? 'dms.list.countHits' : 'dms.list.count', { count: count(rows.length), total: count(matches) })}
			{/if}
		</p>
	</div>
	<!-- On the phone the notice and the bulk bar stay at the bottom edge, so they are reachable far down a long list. -->
	{#if bulkNotice || (canBulk && selected.size > 0)}
		<div class="space-y-2 max-sm:fixed max-sm:inset-x-0 max-sm:bottom-0 max-sm:z-20 max-sm:px-4 max-sm:pb-[max(0.75rem,env(safe-area-inset-bottom))]">
			{#if bulkNotice}
				<div role="status" class="flex items-start gap-2 rounded-md border px-3 py-2 text-sm {bulkNotice.partial ? 'bg-warning text-warning-foreground' : 'bg-background'}" data-testid="dms-bulk-notice">
					{#if bulkNotice.partial}<TriangleAlert class="mt-0.5 size-4 shrink-0" aria-hidden="true" />{/if}
					<div>
						{#if bulkNotice.partial}<p class="font-semibold" data-testid="dms-bulk-notice-title">{tx('dms.bulk.partialTitle')}</p>{/if}
						<p>{bulkNotice.text}</p>
					</div>
				</div>
			{/if}
			{#if canBulk && selected.size > 0}
				<BulkBar
					tenant={tenantId}
					selected={selectedItems}
					bind:masters
					canTrash={workspace.can(P.documentTrash)}
					ondone={bulkDone}
					onclear={() => ((selected = new Map()), (bulkNotice = null))}
					bind:running={bulkRunning}
				/>
			{/if}
		</div>
	{/if}

	{#if loading && rows.length === 0}
		<div class="panel grid gap-3" data-testid="dms-skeleton" aria-hidden="true">
			{#each [1, 2, 3, 4] as line (line)}<p class="bg-muted h-9 animate-pulse rounded-md"></p>{/each}
		</div>
	{/if}

	{#if !loading && rows.length === 0 && !error}
		<p class="text-muted-foreground rounded-md border p-6 text-center" data-testid="dms-empty">
			{#if searching}{tx('dms.list.noHits', { query: f.q })}{:else if f.trash}{tx('dms.list.trashEmpty')}{:else if hasAnyFilter(f)}{tx('dms.list.noMatch')}{:else}{tx('dms.list.empty')}{/if}
			{#if bulkNotice && !f.trash && workspace.can(P.documentTrash)}<a class="text-foreground mt-2 block underline" href="/dms/trash">{tx('dms.list.openTrash')}</a>{/if}
		</p>
	{/if}

	{#if rows.length > 0}
		<div class="@container rounded-lg border">
			<!-- No scroll area of its own: only the page scrolls, and every column fits the width (card E48E431C). -->
			<!-- Roving tabindex: one tab stop for the table, arrow keys inside (AK-F4-3). -->
			<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
			<table bind:this={tableEl} class="table-cards w-full text-sm {still ? 'many-rows' : ''}" aria-label={tx('dms.list.title')} onkeydown={onTableKey} data-testid="dms-list">
				<thead class="bg-muted/50 text-muted-foreground text-xs">
					<tr>
						<th scope="col" class={thClass}>{tx('dms.col.kind')}</th>
						<th scope="col" class={thClass}>{tx('dms.col.title')}</th>
						{#each [['date', 'dms.col.date', 'hidden @min-[620px]:table-cell'], ['amount', 'dms.col.amount', 'hidden text-right @min-[620px]:table-cell'], ['due', 'dms.col.due', 'hidden @min-[760px]:table-cell']] as const as [key, label, cls] (key)}
							<th scope="col" class="{thClass} {cls}" aria-sort={ariaSort(key)}>
								<button type="button" class="hover:text-foreground focus-visible:ring-ring/50 inline-flex min-h-6 items-center gap-1 rounded-sm font-medium focus-visible:ring-3 focus-visible:outline-none" onclick={() => cycleSort(key)} data-testid={`dms-sort-${key}`}>
									{tx(label)}
									{#if f.sort === key}
										{#if f.order === 'asc'}<ArrowUp class="size-3" aria-hidden="true" />{:else}<ArrowDown class="size-3" aria-hidden="true" />{/if}
									{/if}
								</button>
							</th>
						{/each}
						<th scope="col" class="{thClass} hidden @min-[960px]:table-cell">{tx('dms.col.reference')}</th>
						<th scope="col" class="{thClass} hidden @min-[1040px]:table-cell">{tx('dms.col.source')}</th>
						<th scope="col" class={thClass}>{tx('dms.col.status')}</th>
					</tr>
				</thead>
				<tbody>
					{#each rows as row, index (row.id)}
						{@const ex = extractionOf(row)}
						{@const date = row.doc_date ?? ex?.extracted_date}
						{@const money = formatMoney(ex?.amount, ex?.currency, i18n.locale)}
						{@const overdue = isOverdue(ex?.due_date, today) && !f.trash}
						<tr animate:flip={{ duration: rowMs(380) }} out:fly={{ x: 64, duration: rowMs(200), easing: cubicIn }} class="hover:bg-muted/40 border-t align-top {selected.has(row.id) ? 'bg-ui-accent-soft' : ''}" data-testid="dms-row">
							<td class="px-3 py-2">
								<div class="flex items-center gap-2">
									{#if canBulk}
										<label class="-m-1 inline-flex size-7 shrink-0 items-center justify-center">
											<input
												type="checkbox"
												class="accent-ui-accent size-5 shrink-0"
												checked={selected.has(row.id)}
												disabled={bulkRunning}
												onchange={() => toggleRow(row)}
												aria-label={tx('dms.bulk.select', { title: row.title })}
												data-testid="dms-row-select"
											/>
										</label>
									{/if}
									{#if row.kind !== 'credit_note' && row.document_type_id && nameOf(masters.types, row.document_type_id)}<KindBadge label={nameOf(masters.types, row.document_type_id)} />
									{:else if ex}<KindBadge kind={ex.kind} certain={ex.kind_certain} />{:else}<span class="text-muted-foreground" data-testid="dms-row-nokind">–</span>{/if}
								</div>
							</td>
							<td class="min-w-0 px-3 py-2 wrap-anywhere">
								<div class="flex min-w-48 items-start gap-3 max-[760px]:min-w-0">
									<DocumentThumb tenant={tenantId} id={row.id} available={row.has_thumbnail === true} />
									<div class="min-w-0 flex-1">
										<a
											href={`/dms/${row.id}`}
											class="focus-visible:ring-ring/50 block min-h-7 rounded-md font-medium underline-offset-2 hover:underline focus-visible:ring-3 focus-visible:outline-none"
											tabindex={index === active ? 0 : -1}
											data-row-link
											onfocus={() => (active = index)}
										>
											{row.title}
										</a>
										<p class="text-muted-foreground mt-0.5 flex flex-wrap gap-x-3 text-xs">
											{#if row.correspondent_id}<span data-testid="dms-row-sender">{nameOf(masters.contacts, row.correspondent_id)}</span>{/if}
											{#if row.kind_conflict}<span data-testid="dms-row-kind-conflict">{tx('dms.kind.detected', { kind: tx(KIND_LABEL[row.kind_conflict as DmsDocumentKind]) })}</span>{/if}
											{#if row.asn}<span>{tx('dms.field.asn')} {row.asn}</span>{/if}
										</p>
										<p class="text-muted-foreground mt-0.5 flex flex-wrap gap-x-3 text-xs max-[760px]:hidden @min-[1040px]:hidden">
											{#if date}<span class="@min-[620px]:hidden">{formatDate(date, i18n.locale)}</span>{/if}
											{#if money}<span class="@min-[620px]:hidden">{money}</span>{/if}
											{#if ex?.due_date}<span class="@min-[760px]:hidden {overdue ? 'text-destructive font-medium' : ''}">{tx('dms.col.due')} {formatDate(ex.due_date, i18n.locale)}</span>{/if}
											{#if ex?.reference}<span class="@min-[960px]:hidden">{ex.reference}</span>{/if}
											{#if row.source}<span>{tx(SOURCE_LABEL[row.source])}</span>{/if}
										</p>
										{#if row.snippet}
											<!-- Snippet markers become <mark>; the text itself is inserted as text, never as HTML. -->
											<p class="mt-1 text-sm" data-testid="dms-snippet">
												{#each parseSnippet(row.snippet) as part, i (i)}{#if part.mark}<mark class="rounded-sm bg-ui-accent-soft text-foreground px-0.5">{part.text}</mark>{:else}{part.text}{/if}{/each}
											</p>
										{/if}
									</div>
								</div>
							</td>
							<td class="hidden px-3 py-2 whitespace-nowrap @min-[620px]:table-cell" data-testid="dms-row-date" data-label={tx('dms.col.date')} data-empty={!date ? '' : undefined}>{date ? formatDate(date, i18n.locale) : '–'}</td>
							<td class="hidden px-3 py-2 text-right whitespace-nowrap tabular-nums @min-[620px]:table-cell" data-testid="dms-row-amount" data-label={tx('dms.col.amount')} data-empty={!money ? '' : undefined}>{money || '–'}</td>
							<td class="hidden px-3 py-2 whitespace-nowrap @min-[760px]:table-cell" data-testid="dms-row-due" data-label={tx('dms.col.due')} data-empty={!ex?.due_date ? '' : undefined}>
								{#if ex?.due_date}
									<span class={overdue ? 'text-destructive font-medium' : ''}>{formatDate(ex.due_date, i18n.locale)}</span>
									{#if overdue}<span class="text-destructive block text-xs">{tx('dms.due.overdue')}</span>{/if}
								{:else}–{/if}
							</td>
							<td class="hidden px-3 py-2 wrap-anywhere @min-[960px]:table-cell" data-testid="dms-row-reference" data-label={tx('dms.col.reference')} data-empty={!ex?.reference ? '' : undefined}>{ex?.reference || '–'}</td>
							<td class="hidden px-3 py-2 whitespace-nowrap @min-[1040px]:table-cell" data-testid="dms-row-source" data-label={tx('dms.col.source')} data-empty={!row.source ? '' : undefined}>{row.source ? tx(SOURCE_LABEL[row.source]) : '–'}</td>
							<td class="px-3 py-2" data-label={tx('dms.col.status')}>
								<div>
								{#if isQuarantined(processing[row.id])}
									<span class="text-destructive font-medium" data-testid="dms-row-quarantine">{tx('dms.status.quarantine')}</span>
								{:else if processing[row.id] && !isProcessingOver(processing[row.id])}
									<span data-testid="dms-row-status">{tx('dms.status.processing')}</span>
								{:else}
									<span class={row.status === 'needs_review' ? 'bg-warning text-warning-foreground inline-block rounded-md px-1.5 py-0.5 text-xs font-medium whitespace-nowrap' : ''} data-testid="dms-row-status">{tx(statusText[row.status])}</span>
								{/if}
								{#if (row.open_suggestions ?? 0) > 0}
									<span class="bg-secondary text-secondary-foreground mt-1 block w-fit rounded-md px-1.5 py-0.5 text-xs" data-testid="dms-row-suggestions">
										{tx(row.open_suggestions === 1 ? 'dms.row.suggestion' : 'dms.row.suggestions', { count: row.open_suggestions ?? 0 })}
									</span>
								{/if}
								</div>
							</td>
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
	{/if}

	{#if showTotals}
		<div class="bg-muted/50 rounded-lg px-4 py-3 text-sm" data-testid="dms-totals">
			<p class="text-muted-foreground text-xs">{tx('dms.totals.title')}</p>
			<ul class="mt-1 flex flex-wrap gap-x-6 gap-y-1">
				{#each totals as total (total.currency ?? '')}
					<li class="font-medium tabular-nums" data-testid="dms-total" data-currency={total.currency ?? ''}>
						{#if total.currency}{tx('dms.totals.item', { sum: formatMoney(total.sum, total.currency, i18n.locale), count: total.count })}{:else}{tx('dms.totals.noCurrency', { sum: total.sum, count: total.count })}{/if}
					</li>
				{/each}
			</ul>
			<p class="text-muted-foreground mt-1 text-xs">{tx('dms.totals.scope')}</p>
		</div>
	{:else if f.q && !f.trash}
		<p class="text-muted-foreground text-xs" data-testid="dms-totals-hint">{tx('dms.totals.hintQ')}</p>
	{/if}

	{#if nextCursor}
		<div class="text-center">
			<Button type="button" variant="outline" disabled={loading} onclick={() => load(false)} data-testid="dms-more">{tx('dms.list.more')}</Button>
		</div>
	{/if}

	<!-- Room under the list (and under "Mehr laden") for the fixed bar on the phone. -->
	{#if bulkNotice || (canBulk && selected.size > 0)}
		<div class="h-72 sm:hidden" aria-hidden="true"></div>
	{/if}
</section>
