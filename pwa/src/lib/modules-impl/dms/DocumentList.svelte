<script lang="ts">
	import FilePlus from '@lucide/svelte/icons/plus';
	import Keyboard from '@lucide/svelte/icons/keyboard';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { tick, untrack } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { dmsApi, type DmsBulkResult, type DmsSelectionItem, type DmsTableItem, type DmsTablePage } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import ListToolbar from '#lib/components/app/table/ListToolbar.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatMoney, formatNumber } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { changeAddress } from '#lib/table/address';
	import { sortChanges, sortOf, nextSort, withSelected, type Category, type Option, type SortChoice } from '#lib/table/list-state';
	import { workspace } from '#lib/workspace.svelte';
	import BulkBar from './BulkBar.svelte';
	import DocumentPreview from './DocumentPreview.svelte';
	import DocumentThumb from './DocumentThumb.svelte';
	import { folders } from './folders.svelte';
	import { rememberList } from './list-context';
	import { apiParams, folderFilter, layout, legacyChanges, PAGE, pagesFor, visibleRange } from './list-model';
	import { loadMasters, type Masters } from './masters';
	import { KIND_LABEL, SOURCE_LABEL, localToday } from './overview';
	import { P } from './permissions';
	import { parseSnippet } from './snippet';
	import UploadPanel from './UploadPanel.svelte';

	/**
	 * "All documents" (card 62A39513): one list over the documents of a folder. The server filters, sorts, sums and groups; the page
	 * only loads what is near the screen, so 5,000 documents scroll like 50. Search, filters, sort order and folder live in the address.
	 */
	let { tenant }: { tenant: string } = $props();
	// The page is re-keyed on tenant switch, so the tenant is fixed for the lifetime of this component.
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const params = $derived(new URLSearchParams(page.url.search));
	$effect(() => {
		// addresses of the former overview
		if (params.get('trash') === '1') return void goto('/dms/trash', { replace: true });
		const changes = legacyChanges(params);
		if (changes) changeAddress(changes);
	});

	const searching = $derived(!!params.get('q'));
	const sort = $derived(sortOf(params, searching ? { key: 'relevance', desc: true } : { key: 'date', desc: true }));
	const today = localToday();
	const query = $derived.by(() => {
		const q = apiParams(params, sort);
		q.set('today', today);
		return q.toString();
	});
	/** Without the order: sorting keeps the selection, another folder or filter drops it. */
	const filterKey = $derived.by(() => {
		const q = new URLSearchParams(query);
		q.delete('sort');
		q.delete('order');
		return q.toString();
	});

	let masters = $state<Masters>({ types: [], tags: [], fields: [], paths: [], contacts: [] });
	void loadMasters(tenantId).then((m) => (masters = m));

	// --- data: the first page carries totals, sums, groups and filter values; further pages are loaded where the screen is ---
	let meta = $state.raw<DmsTablePage | null>(null);
	let pages = $state.raw<Map<number, DmsTableItem[]>>(new Map());
	let shown = $state('');
	let loading = $state(true);
	let error = $state<string | null>(null);
	let pageError = $state<string | null>(null);
	let run = 0;
	const asked = new Set<number>();

	function request(offset: number, withValues: boolean, of: string): URLSearchParams {
		const q = new URLSearchParams(of);
		q.set('limit', String(PAGE));
		q.set('offset', String(offset));
		if (withValues) {
			q.set('facets', 'true');
			q.set('groups', 'true');
		}
		return q;
	}

	async function load(of: string) {
		const mine = ++run;
		loading = true;
		error = null;
		pageError = null;
		try {
			const first = await dmsApi.table(tenantId, request(0, true, of));
			if (mine !== run) return;
			asked.clear();
			asked.add(0);
			meta = first;
			pages = new Map([[0, first.items]]);
			shown = of;
		} catch (e) {
			if (mine === run) error = errorMessage(e);
		} finally {
			if (mine === run) loading = false;
		}
	}

	async function loadPage(index: number) {
		const mine = run;
		if (asked.has(index)) return;
		asked.add(index);
		try {
			const result = await dmsApi.table(tenantId, request(index * PAGE, false, shown));
			if (mine !== run) return;
			pages = new Map(pages).set(index, result.items);
		} catch (e) {
			if (mine !== run) return;
			asked.delete(index);
			pageError = errorMessage(e);
		}
	}

	$effect(() => {
		const of = query;
		untrack(() => void load(of));
	});
	$effect(() => {
		void filterKey;
		untrack(() => {
			if (bulkRunning) return;
			selected = new Map();
			notice = null;
			chosen = null;
		});
	});

	const total = $derived(meta?.total ?? 0);
	const grouped = $derived(meta?.groups ?? null);
	const rows = $derived(layout(total, grouped));
	const itemAt = (offset: number): DmsTableItem | undefined => pages.get(Math.floor(offset / PAGE))?.[offset % PAGE];

	// --- only the rows near the screen are rendered; all rows have the same height ---
	let listElement = $state<HTMLDivElement | null>(null);
	let width = $state(0);
	let windowWidth = $state(0);
	let windowHeight = $state(800);
	let scrolled = $state(0);
	const wide = $derived(windowWidth >= 1200);
	// Beside the preview the list keeps its row height: otherwise the second click of a double click misses the row.
	const narrow = $derived(width > 0 && width < (wide ? 480 : 720));
	const rowHeight = $derived(narrow ? 64 : 48);
	const range = $derived(visibleRange(scrolled, windowHeight, rowHeight, rows.count, 10));
	const visible = $derived(Array.from({ length: range[1] - range[0] }, (_, i) => range[0] + i));

	function measure() {
		if (listElement) scrolled = -listElement.getBoundingClientRect().top;
	}
	$effect(() => {
		void rows;
		if (listElement) measure();
	});
	$effect(() => {
		const wanted = pagesFor(rows, range[0], range[1]);
		untrack(() => wanted.forEach((index) => void loadPage(index)));
	});

	// --- columns ("Anzeige") ---
	interface Column {
		key: string;
		width: string;
		sort?: string;
		end?: boolean;
	}
	const COLUMNS: Column[] = [
		{ key: 'title', width: 'minmax(9rem, 3fr)', sort: 'title' },
		{ key: 'sender', width: 'minmax(6rem, 2fr)', sort: 'sender' },
		{ key: 'date', width: '6.5rem', sort: 'date' },
		{ key: 'amount', width: '6.5rem', sort: 'amount', end: true },
		{ key: 'due', width: '7.5rem', sort: 'due' },
		{ key: 'kind', width: 'minmax(6rem, 1fr)', sort: 'kind' },
		{ key: 'folder', width: 'minmax(6rem, 1fr)', sort: 'folder' },
		{ key: 'reference', width: 'minmax(6rem, 1fr)', sort: 'reference' },
		{ key: 'source', width: '7rem', sort: 'source' },
		{ key: 'received', width: '6.5rem', sort: 'received' },
		{ key: 'asn', width: '5rem', sort: 'asn', end: true },
		{ key: 'tags', width: 'minmax(6rem, 1fr)' },
		{ key: 'status', width: '7rem' }
	];
	const DEFAULT_COLUMNS = ['sender', 'date', 'amount', 'due'];
	const STORE = 'lh.dms.columns';
	const stored = (() => {
		try {
			const value = JSON.parse(localStorage.getItem(STORE) ?? 'null');
			return Array.isArray(value) ? value.map(String) : null;
		} catch {
			return null;
		}
	})();
	let picked = $state<string[]>(stored ?? DEFAULT_COLUMNS);
	function toggleColumn(key: string, on: boolean) {
		picked = on ? [...picked, key] : picked.filter((k) => k !== key);
		localStorage.setItem(STORE, JSON.stringify(picked));
	}
	const columns = $derived(narrow ? [COLUMNS[0], COLUMNS[3]] : COLUMNS.filter((c) => c.key === 'title' || picked.includes(c.key)));
	const template = $derived(`2.75rem 2.5rem ${columns.map((c) => (narrow ? (c.key === 'title' ? 'minmax(0, 1fr)' : 'auto') : c.width)).join(' ')}`);
	const minWidth = $derived(narrow ? 'auto' : `${5.25 + columns.reduce((sum, c) => sum + Number(/([\d.]+)rem/.exec(c.width)?.[1] ?? 6), 0)}rem`);

	const label = (key: string) => tx(`dms.all.col.${key}`);
	/** A built-in kind, as `kind:invoice` (filter values) or `invoice` (a document); a name of an own kind stays. */
	const kindName = (value: string | null | undefined) => {
		if (!value) return '';
		const bare = value.replace(/^kind:/, '');
		const key = KIND_LABEL[bare as keyof typeof KIND_LABEL];
		return key ? tx(key) : bare;
	};
	/** The one "Art" of a document: the chosen kind by name, otherwise the detected one. */
	const kindOf = (item: DmsTableItem) => {
		// A credit note is filed with the invoices and stays a credit note there (card 87B0610A).
		const chosen = item.kind === 'credit_note' ? undefined : masters.types.find((t) => t.id.toUpperCase() === item.kind_id?.toUpperCase())?.name;
		const name = chosen || kindName(item.kind);
		return item.kind_uncertain ? `${name} (${tx('dms.all.uncertain')})` : name;
	};
	const tagNames = (ids: string[]) => ids.map((id) => masters.tags.find((t) => t.id.toUpperCase() === id.toUpperCase())?.name).filter((n): n is string => !!n);
	const sourceName = (value: string) => {
		const key = SOURCE_LABEL[value as keyof typeof SOURCE_LABEL];
		return key ? tx(key) : value;
	};
	function cell(key: string, item: DmsTableItem): string {
		switch (key) {
			case 'sender':
				return item.correspondent ?? '';
			case 'date':
				return item.date ? formatDate(item.date, i18n.locale) : '';
			case 'amount':
				return item.amount ? formatMoney(item.amount, item.currency, i18n.locale) : '';
			case 'due':
				return item.due_date ? formatDate(item.due_date, i18n.locale) : '';
			case 'kind':
				return kindOf(item);
			case 'folder':
				return folders.name(item.folder_id);
			case 'reference':
				return item.reference ?? '';
			case 'source':
				return sourceName(item.source);
			case 'received':
				return formatDate(item.received_at.slice(0, 10), i18n.locale);
			case 'asn':
				return item.asn ? String(item.asn) : '';
			case 'tags':
				return tagNames(item.tag_ids).join(', ');
			case 'status':
				return item.status === 'needs_review' ? tx('dms.status.needsReview') : item.status === 'archived' ? tx('dms.status.archived') : item.status === 'processing' ? tx('dms.status.processing') : tx('dms.all.unreadable');
			default:
				return '';
		}
	}

	// --- filters ---
	/** "Today", "last 7 days", … as from/to of the document date, in the local calendar. */
	function datePresets() {
		const now = new Date();
		const [y, m, d] = [now.getFullYear(), now.getMonth(), now.getDate()];
		const day = (yy: number, mm: number, dd: number) => new Date(Date.UTC(yy, mm, dd)).toISOString().slice(0, 10);
		const today = day(y, m, d);
		return [
			{ label: tx('dms.all.period.today'), from: today, to: today },
			{ label: tx('dms.all.period.week'), from: day(y, m, d - 6), to: today },
			{ label: tx('dms.all.period.month'), from: day(y, m, 1), to: day(y, m + 1, 0) },
			{ label: tx('dms.all.period.year'), from: day(y, 0, 1), to: day(y, 11, 31) }
		];
	}
	const values = (list: { value?: string | null; label?: string | null; count: number }[] | undefined, name: (value: string, label: string) => string): Option[] =>
		(list ?? []).filter((v) => v.value).map((v) => ({ value: v.value as string, label: name(v.value as string, v.label ?? (v.value as string)), count: v.count }));
	const STATES = ['inbox', 'review', 'duplicate', 'overdue', 'unreadable', 'kind_conflict'];
	const options = (key: string, labelKey: string, list: Option[], name: (value: string) => string = (v) => v, single = false): Category => ({
		type: 'options',
		key,
		label: tx(labelKey),
		options: withSelected(list, params.getAll(key), name),
		single
	});
	const categories = $derived.by((): Category[] => {
		const facets = meta?.facets ?? {};
		return [
			{ type: 'dates', key: 'date', label: tx('dms.all.col.date'), from: 'from', to: 'to', years: values(facets.year, (v) => v).sort((a, b) => b.value.localeCompare(a.value)), presets: datePresets() },
			options('art', 'dms.all.col.kind', values(facets.kind, (_, l) => kindName(l)), kindName),
			{ type: 'amount', key: 'amount', label: tx('dms.all.col.amount'), min: 'min', max: 'max' },
			options(
				'due',
				'dms.all.col.due',
				(
					[
						['overdue', 'dms.filter.due.overdue'],
						['week', 'dms.filter.due.week'],
						['month', 'dms.all.due.month'],
						['none', 'dms.all.due.none']
					] as const
				).map(([value, key]) => ({ value, label: tx(key), count: 0 })),
				(v) => v,
				true
			),
			options('corr', 'dms.all.col.sender', values(facets.correspondent, (_, l) => l)),
			options('source', 'dms.all.col.source', values(facets.source, (v) => sourceName(v)), sourceName),
			options('tags', 'dms.all.col.tags', values(meta?.tag_values, (_, l) => l), (v) => tagNames([v])[0] ?? v),
			options('tagmode', 'dms.all.tagmode', [{ value: 'any', label: tx('dms.all.tagmodeAny'), count: 0 }], () => tx('dms.all.tagmodeAny'), true),
			options('state', 'dms.all.state', values(meta?.state_values, (v) => tx(`dms.all.state.${v}`)), (v) => (STATES.includes(v) ? tx(`dms.all.state.${v}`) : v)),
			options('cur', 'dms.filter.currency', values(facets.currency, (v) => v))
		];
	});
	const sortChoices = $derived<SortChoice[]>(
		[...(searching ? [{ key: 'relevance', label: tx('dms.all.sort.relevance'), desc: true }] : []), ...COLUMNS.filter((c) => c.sort).map((c) => ({ key: c.sort as string, label: label(c.key), desc: ['date', 'received', 'amount'].includes(c.key) }))]
	);
	const filtered = $derived(Object.keys(folderFilter(params)).some((k) => k !== 'folder' && k !== 'subfolders'));

	function clearFilters() {
		changeAddress({ q: null, art: null, corr: null, tags: null, tagmode: null, source: null, state: null, from: null, to: null, min: null, max: null, cur: null, due: null });
	}

	// --- title, sums ---
	const folderId = $derived(params.get('folder'));
	const auto = $derived(folders.auto.find((a) => a.id === params.get('auto')) ?? null);
	const heading = $derived(
		auto
			? auto.name
			: folderId === 'inbox'
				? tx('dms.all.inbox')
				: folderId
					? folders.name(folderId) || tx('dms.all.title')
					: tx('dms.all.title')
	);
	const hasSubfolders = $derived(!!folderId && folders.tree.some((f) => f.parent_id === folderId));
	const count = (n: number) => formatNumber(n, i18n.locale);
	const sumText = (sums: { currency?: string | null; sum?: string | null }[]) =>
		sums
			.filter((s) => s.sum)
			.map((s) => formatMoney(s.sum as string, s.currency, i18n.locale))
			.join(' + ');
	const countText = $derived(
		!meta
			? ''
			: meta.total === meta.all
				? meta.total === 1
					? tx('dms.all.countOne')
					: tx('dms.all.count', { count: count(meta.total) })
				: tx('dms.all.countOf', { count: count(meta.total), all: count(meta.all) })
	);
	const monthName = (key: string | null | undefined) =>
		key ? new Intl.DateTimeFormat(i18n.locale, { month: 'long', year: 'numeric' }).format(new Date(`${key}-01T12:00:00`)) : tx('dms.all.noDate');

	// --- selection and bulk actions ---
	let selected = $state.raw<Map<string, DmsSelectionItem>>(new Map());
	let selecting = $state(false);
	let bulkRunning = $state(false);
	let notice = $state<{ text: string; partial: boolean; undo?: () => Promise<DmsBulkResult> } | null>(null);
	let undoing = $state(false);
	let anchor: number | null = null;
	const canBulk = $derived(workspace.can(P.documentUpdate));
	const selectedItems = $derived([...selected.values()]);
	const allSelected = $derived(total > 0 && selected.size >= total);
	const target = (item: DmsTableItem): DmsSelectionItem => ({ id: item.id, rev: item.rev, title: item.title });

	/** The documents of the offsets `from`..`to`, loading what is missing. */
	async function loadRange(from: number, to: number): Promise<DmsTableItem[]> {
		for (let index = Math.floor(from / PAGE); index <= Math.floor((to - 1) / PAGE); index++) {
			if (!pages.has(index)) {
				const result = await dmsApi.table(tenantId, request(index * PAGE, false, shown));
				pages = new Map(pages).set(index, result.items);
				asked.add(index);
			}
		}
		return Array.from({ length: to - from }, (_, i) => itemAt(from + i)).filter((x): x is DmsTableItem => !!x);
	}

	async function addRange(from: number, to: number, on: boolean) {
		selecting = true;
		const key = filterKey;
		try {
			const items = await loadRange(from, to);
			if (key !== filterKey) return;
			const next = new Map(selected);
			for (const item of items) {
				if (on) next.set(item.id, target(item));
				else next.delete(item.id);
			}
			selected = next;
			notice = null;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			selecting = false;
		}
	}

	function toggle(offset: number, item: DmsTableItem, shift: boolean) {
		const on = !selected.has(item.id);
		const from = shift && anchor !== null ? Math.min(anchor, offset) : offset;
		const to = shift && anchor !== null ? Math.max(anchor, offset) + 1 : offset + 1;
		anchor = offset;
		if (to - from === 1) {
			const next = new Map(selected);
			if (on) next.set(item.id, target(item));
			else next.delete(item.id);
			selected = next;
			notice = null;
		} else void addRange(from, to, on);
	}

	const groupState = (index: number) => {
		if (!grouped) return false;
		const start = rows.start(index);
		for (let i = 0; i < grouped[index].count; i++) {
			const item = itemAt(start + i);
			if (!item || !selected.has(item.id)) return false;
		}
		return true;
	};

	async function toggleAll() {
		notice = null;
		if (allSelected) return void (selected = new Map());
		selecting = true;
		const key = filterKey;
		try {
			const q = new URLSearchParams(shown);
			q.delete('sort');
			q.delete('order');
			const all = await dmsApi.tableSelection(tenantId, q);
			if (key === filterKey) selected = new Map(all.items.map((x) => [x.id, x]));
		} catch (e) {
			error = errorMessage(e);
		} finally {
			selecting = false;
		}
	}

	async function reload() {
		await load(query);
		void folders.refresh();
	}

	async function bulkDone(left: string[], message: string, undo?: () => Promise<DmsBulkResult>) {
		selected = new Map(left.flatMap((id) => (selected.has(id) ? [[id, selected.get(id)!]] : [])));
		notice = { text: message, partial: left.length > 0, undo };
		await reload();
		if (!left.length) return;
		// What was left over may have been changed meanwhile: take the current revisions, so that a new attempt works.
		try {
			const q = new URLSearchParams(shown);
			q.delete('sort');
			q.delete('order');
			const current = new Map((await dmsApi.tableSelection(tenantId, q)).items.map((x) => [x.id, x]));
			selected = new Map([...selected].map(([id, item]) => [id, current.get(id) ?? item]));
		} catch {
			// the next attempt names the reason
		}
	}

	async function undo() {
		const action = notice?.undo;
		if (!action || undoing) return;
		undoing = true;
		try {
			const result = await action();
			const left = result.results.length - result.updated;
			notice = { text: left ? tx('dms.all.undonePartly', { left: count(left) }) : tx('dms.all.undone'), partial: left > 0 };
			await reload();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			undoing = false;
		}
	}

	// --- preview beside the list, and opening the document ---
	let chosen = $state.raw<{ offset: number; id: string } | null>(null);
	const chosenItem = $derived.by(() => {
		if (!chosen) return null;
		const item = itemAt(chosen.offset);
		return item?.id === chosen.id ? item : null;
	});

	function remember(offset: number, item: DmsTableItem) {
		rememberList({ tenant: tenantId, query: shown, total, offset, id: item.id, address: `/dms${page.url.search}` });
	}
	function open(offset: number, item: DmsTableItem) {
		remember(offset, item);
		void goto(`/dms/${item.id}`);
	}
	function rowClick(event: MouseEvent, offset: number, item: DmsTableItem) {
		if (event.ctrlKey || event.metaKey || event.shiftKey || event.button !== 0) return;
		focused = offset;
		if (wide) {
			event.preventDefault();
			chosen = { offset, id: item.id };
		} else remember(offset, item);
	}

	/** A click anywhere in the row counts like one on the title; controls keep their own click. */
	function cellClick(event: MouseEvent, offset: number, item: DmsTableItem) {
		if ((event.target as HTMLElement).closest('a, input, label, button') || window.getSelection()?.toString()) return;
		if (wide) rowClick(event, offset, item);
		else open(offset, item);
	}

	/** On the whole row: the preview opening with the first click may move the title away under the pointer. */
	function cellDoubleClick(event: MouseEvent, offset: number, item: DmsTableItem) {
		if (!(event.target as HTMLElement).closest('input, label, button')) open(offset, item);
	}

	// --- keyboard ---
	let focused = $state(0);
	let helpDialog = $state<HTMLDialogElement | null>(null);

	async function focusDoc(offset: number) {
		if (!total) return;
		const next = Math.max(0, Math.min(total - 1, offset));
		focused = next;
		if (listElement) {
			const top = listElement.getBoundingClientRect().top + rows.rowOf(next) * rowHeight;
			// the header of the shell covers the top of the window
			if (top < 130) window.scrollBy(0, top - 130);
			else if (top + rowHeight > window.innerHeight) window.scrollBy(0, top + rowHeight - window.innerHeight + 8);
			measure();
		}
		await loadPage(Math.floor(next / PAGE));
		await tick();
		listElement?.querySelector<HTMLAnchorElement>(`a[data-offset="${next}"]`)?.focus({ preventScroll: true });
		const item = itemAt(next);
		if (wide && chosen && item) chosen = { offset: next, id: item.id };
	}

	function onListKey(event: KeyboardEvent) {
		if (event.altKey || event.ctrlKey || event.metaKey) return;
		const link = (event.target as HTMLElement).closest<HTMLAnchorElement>('a[data-offset]');
		if (!link) return;
		const offset = Number(link.dataset.offset);
		const moves: Record<string, number> = { ArrowDown: offset + 1, j: offset + 1, ArrowUp: offset - 1, k: offset - 1, Home: 0, End: total - 1 };
		const item = itemAt(offset);
		if (event.key in moves) {
			event.preventDefault();
			void focusDoc(moves[event.key]);
		} else if ((event.key === ' ' || event.key === 'x' || event.key === 'X') && canBulk && item) {
			event.preventDefault();
			toggle(offset, item, event.shiftKey);
		} else if (event.key === 'ArrowRight' && wide && item) {
			event.preventDefault();
			chosen = { offset, id: item.id };
		} else if (event.key === 'Enter' && item) {
			event.preventDefault();
			open(offset, item);
		}
	}

	function onWindowKey(event: KeyboardEvent) {
		const el = event.target as HTMLElement | null;
		if (event.ctrlKey || event.metaKey || event.altKey || (el && ['INPUT', 'TEXTAREA', 'SELECT'].includes(el.tagName))) return;
		if (event.key === '/') {
			event.preventDefault();
			document.querySelector<HTMLInputElement>('[data-testid="dms-search"]')?.focus();
		} else if (event.key === '?') {
			event.preventDefault();
			helpDialog?.showModal();
		} else if (event.key === 'Escape' && !document.querySelector('dialog[open]')) {
			if (selected.size && !bulkRunning) selected = new Map();
			else chosen = null;
		}
	}
	const KEYS = [
		['/', 'dms.all.key.search'],
		['↑ ↓  J K', 'dms.all.key.move'],
		['Home End', 'dms.all.key.ends'],
		['→', 'dms.all.key.preview'],
		['Enter', 'dms.all.key.open'],
		['␣  X', 'dms.all.key.select'],
		['⇧ ␣', 'dms.all.key.range'],
		['Esc', 'dms.all.key.clear'],
		['?', 'dms.all.key.help']
	] as const;

	// --- adding files: the button, or dropping them anywhere (on a folder of the sidebar: into that folder) ---
	const canCreate = $derived(workspace.can('dms.document.create'));
	// `add=1`: the "upload" shortcut of the start page opens the panel
	let adding = $state(page.url.searchParams.get('add') === '1');
	let dragging = $state(0);
	let uploader = $state<ReturnType<typeof UploadPanel> | null>(null);
	const targetFolder = $derived(folderId && folderId !== 'inbox' ? folderId : null);
	const hasFiles = (event: DragEvent) => !!event.dataTransfer?.types.includes('Files');

	function drop(event: DragEvent) {
		dragging = 0;
		if (!canCreate || !hasFiles(event)) return;
		event.preventDefault();
		const files = Array.from(event.dataTransfer?.files ?? []);
		if (!files.length) return;
		adding = true;
		uploader?.add(files, targetFolder);
	}
	$effect(() => {
		const dropped = folders.dropped;
		if (!dropped || !uploader || !canCreate) return;
		untrack(() => {
			folders.dropped = null;
			adding = true;
			uploader?.add(dropped.files, dropped.folder);
		});
	});

	// --- kind conflicts after "kind" and "type" became one field ---
	let conflicts = $state(0);
	void dmsApi.kindConflicts(tenantId).then(
		(r) => (conflicts = r.count),
		() => (conflicts = 0)
	);
	async function acknowledgeConflicts() {
		await dmsApi.acknowledgeKindConflicts(tenantId);
		conflicts = 0;
		changeAddress({ state: null });
		void reload();
	}

	// --- save the filtered list as an automatic folder ---
	// "Filter ändern" of an automatic folder: its filter lies open in the address and is written back
	const editing = $derived(folders.auto.find((a) => a.id === params.get('edit')) ?? null);
	let saveOpen = $state(false);
	let folderName = $state('');
	let groupBy = $state('');
	let saving = $state(false);
	let saveError = $state<string | null>(null);
	async function saveFolder(event: SubmitEvent) {
		event.preventDefault();
		if (!folderName.trim()) return;
		saving = true;
		saveError = null;
		try {
			const created = await dmsApi.createAutoFolder(tenantId, folderName.trim(), folderFilter(params), groupBy || null);
			saveOpen = false;
			folderName = '';
			await folders.refresh();
			await goto(`/dms?auto=${created.id}`);
		} catch (e) {
			saveError = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	async function saveFilter() {
		if (!editing) return;
		saving = true;
		saveError = null;
		try {
			const { id } = editing;
			await dmsApi.updateAutoFolder(tenantId, id, { filter: folderFilter(params) });
			await folders.refresh();
			await goto(`/dms?auto=${id}`);
		} catch (e) {
			saveError = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	// what was typed names a sender, kind or tag: one click makes it a filter instead of a word search
	const suggestions = $derived.by(() => {
		const word = params.get('q')?.trim().toLocaleLowerCase();
		const facets = meta?.facets;
		if (!word || word.length < 2 || !facets) return [];
		// a facet value is already the filter value (a detected kind is `kind:invoice`)
		const of = (key: string, list: { value?: string | null; label?: string | null }[] | undefined, name: (value: string, label: string) => string) =>
			(list ?? [])
				.flatMap((o) => (o.value ? [{ key, value: o.value, text: name(o.value, o.label ?? '') }] : []))
				.filter((o) => o.text.toLocaleLowerCase().includes(word));
		return [
			...of('corr', facets.correspondent, (_, l) => l),
			...of('art', facets.kind, (_, l) => kindName(l)),
			...of('tags', meta?.tag_values, (_, l) => l)
		].slice(0, 4);
	});

	const selectClass = 'border-input bg-card h-11 rounded-md border px-3 text-base sm:text-sm';
	const cellClass = 'min-w-0 truncate px-2';
</script>

<svelte:window
	bind:innerWidth={windowWidth}
	bind:innerHeight={windowHeight}
	onscroll={measure}
	onresize={measure}
	onkeydown={onWindowKey}
	onbeforeunload={(e) => bulkRunning && e.preventDefault()}
	ondragenter={(e) => hasFiles(e) && dragging++}
	ondragleave={(e) => hasFiles(e) && (dragging = Math.max(0, dragging - 1))}
	ondragover={(e) => hasFiles(e) && e.preventDefault()}
	ondrop={drop}
/>

<div class="mb-3 flex flex-wrap items-end justify-between gap-3">
	<div class="min-w-0">
		<h1 class="page-title break-words" data-testid="dms-title">{heading}</h1>
		<p class="text-muted-foreground text-sm tabular-nums" data-testid="dms-count">
			{countText}{#if meta && sumText(meta.sums)}{' · '}<span data-testid="dms-sums">{sumText(meta.sums)}</span>{/if}
		</p>
	</div>
	<div class="flex gap-2">
		<Button type="button" variant="ghost" class="size-11 p-0 max-sm:hidden" aria-label={tx('dms.all.keys')} onclick={() => helpDialog?.showModal()} data-testid="dms-keys"><Keyboard class="size-5" aria-hidden="true" /></Button>
		{#if canCreate}
			<Button type="button" class="min-h-11" aria-expanded={adding} onclick={() => (adding = !adding)} data-testid="dms-add"><FilePlus class="size-4" aria-hidden="true" />{tx('dms.all.add')}</Button>
		{/if}
	</div>
</div>

{#if canCreate}
	<div class={adding ? '' : 'hidden'}>
		<UploadPanel bind:this={uploader} tenant={tenantId} folder={targetFolder} onSettled={() => void reload()} />
	</div>
{/if}

{#if conflicts > 0}
	<div class="panel mb-3 flex flex-wrap items-center gap-3 text-sm" role="status" data-testid="dms-kind-conflicts">
		<p class="min-w-48 flex-1">{tx(conflicts === 1 ? 'dms.kind.conflictOne' : 'dms.kind.conflictMany', { count: conflicts })}</p>
		<Button type="button" variant="outline" size="sm" aria-pressed={params.get('state') === 'kind_conflict'} onclick={() => changeAddress({ state: params.get('state') === 'kind_conflict' ? null : 'kind_conflict' })} data-testid="dms-kind-conflicts-show">
			{tx(params.get('state') === 'kind_conflict' ? 'dms.kind.conflictAll' : 'dms.kind.conflictShow')}
		</Button>
		{#if workspace.can('dms.document.update')}
			<Button type="button" variant="ghost" size="sm" onclick={acknowledgeConflicts} data-testid="dms-kind-conflicts-done">{tx('dms.kind.conflictDone')}</Button>
		{/if}
	</div>
{/if}

{#snippet display()}
	<fieldset class="max-sm:hidden">
		<legend class="text-muted-foreground px-2 pb-1 text-sm">{tx('dms.all.columns')}</legend>
		<div class="grid grid-cols-2">
			{#each COLUMNS.slice(1) as column (column.key)}
				<label class="hover:bg-muted flex min-h-11 items-center gap-3 rounded-md px-2 text-sm">
					<input type="checkbox" class="accent-ui-accent size-5" checked={picked.includes(column.key)} onchange={(e) => toggleColumn(column.key, e.currentTarget.checked)} data-testid={`dms-column-${column.key}`} />
					{label(column.key)}
				</label>
			{/each}
		</div>
	</fieldset>
{/snippet}

<ListToolbar
	{params}
	{categories}
	sorts={sortChoices}
	{sort}
	onchange={changeAddress}
	{total}
	search={tx('dms.all.search')}
	searchHint={tx('dms.all.searchHint')}
	resultLabel={tx('dms.all.results', { count: count(total) })}
	{display}
	testid="dms"
/>

<div class="mb-3 flex flex-wrap items-center gap-3 text-sm empty:hidden">
	{#if hasSubfolders}
		<label class="flex min-h-11 items-center gap-2">
			<input type="checkbox" class="accent-ui-accent size-5" checked={params.get('subfolders') !== 'false'} onchange={(e) => changeAddress({ subfolders: e.currentTarget.checked ? null : 'false' })} data-testid="dms-subfolders" />
			{tx('dms.folders.subfolders')}
		</label>
	{/if}
	{#each suggestions as s (s.key + s.value)}
		<Button type="button" variant="outline" size="sm" class="min-h-11 sm:min-h-8" onclick={() => changeAddress({ q: null, [s.key]: [...params.getAll(s.key), s.value] })} data-testid="dms-suggest-filter">
			{tx('dms.all.suggest', { what: tx(s.key === 'corr' ? 'dms.all.col.sender' : s.key === 'art' ? 'dms.all.col.kind' : 'dms.all.col.tags'), value: s.text })}
		</Button>
	{/each}
	{#if editing}
		<Button type="button" size="sm" class="min-h-11 sm:min-h-8" disabled={saving} onclick={saveFilter} data-testid="dms-filter-save">{tx('dms.folders.saveFilter', { name: editing.name })}</Button>
		<Button type="button" variant="ghost" size="sm" class="min-h-11 sm:min-h-8" onclick={() => goto(`/dms?auto=${editing.id}`)}>{tx('common.cancel')}</Button>
		{#if saveError}<span class="text-destructive" role="alert">{saveError}</span>{/if}
	{:else if filtered && !auto && !saveOpen}
		<Button type="button" variant="outline" size="sm" class="min-h-11 sm:min-h-8" onclick={() => (saveOpen = true)} data-testid="dms-view-save">{tx('dms.all.saveFolder')}</Button>
	{/if}
</div>
{#if saveOpen}
	<form class="panel mb-3 flex flex-wrap items-end gap-3" onsubmit={saveFolder} data-testid="dms-view-form">
		<label class="min-w-48 flex-1 text-sm">
			<span class="mb-1 block">{tx('dms.folders.name')}</span>
			<Input bind:value={folderName} maxlength={100} required class="min-h-11" data-testid="dms-view-name" />
		</label>
		<label class="text-sm">
			<span class="mb-1 block">{tx('dms.folders.groupBy')}</span>
			<select class={selectClass} bind:value={groupBy} data-testid="dms-view-group-by">
				<option value="">{tx('dms.folders.groupBy.none')}</option>
				{#each ['year', 'month', 'correspondent', 'kind'] as by (by)}<option value={by}>{tx(`dms.folders.groupBy.${by}`)}</option>{/each}
			</select>
		</label>
		<Button type="submit" class="min-h-11" working={saving} disabled={saving || !folderName.trim()} data-testid="dms-view-submit">{tx('dms.folders.save')}</Button>
		<Button type="button" variant="ghost" class="min-h-11" onclick={() => (saveOpen = false)}>{tx('common.cancel')}</Button>
		<p class="text-muted-foreground w-full text-xs">{tx('dms.folders.autoHint')}</p>
		<ErrorBanner message={saveError} />
	</form>
{/if}

{#if selected.size > 0}
	<div class="sticky top-16 z-10 mb-3">
		<BulkBar tenant={tenantId} selected={selectedItems} bind:masters canTrash={workspace.can('dms.document.trash')} bind:running={bulkRunning} ondone={bulkDone} onclear={() => (selected = new Map())} />
	</div>
{/if}
{#if notice}
	<div class="panel mb-3 flex flex-wrap items-center gap-3 text-sm {notice.partial ? 'border-destructive' : ''}" role="status" data-testid="dms-bulk-notice">
		{#if notice.partial}<p class="w-full font-semibold" data-testid="dms-bulk-notice-title">{tx('dms.all.partialTitle')}</p>{/if}
		<p class="min-w-48 flex-1">{notice.text}</p>
		{#if notice.undo}
			<Button type="button" variant="outline" size="sm" class="min-h-11 sm:min-h-8" working={undoing} disabled={undoing} onclick={undo} data-testid="dms-undo">{tx('dms.all.undo')}</Button>
		{/if}
	</div>
{/if}
<ErrorBanner message={pageError} />

<div class="flex items-start gap-4">
	<div class="min-w-0 flex-1">
		{#if error}
			<div class="panel space-y-3" data-testid="dms-load-error">
				<p class="font-medium">{tx('dms.all.loadFailed')}</p>
				<ErrorBanner message={error} />
				<Button type="button" class="min-h-11" onclick={() => load(query)} data-testid="dms-retry">{tx('common.retry')}</Button>
			</div>
		{:else if !meta}
			<div class="panel space-y-2" role="status" data-testid="dms-loading">
				<p class="sr-only">{tx('dms.all.loading')}</p>
				{#each { length: 8 } as _, i (i)}<div class="bg-muted h-10 animate-pulse rounded-md" aria-hidden="true"></div>{/each}
			</div>
		{:else if total === 0}
			<div class="panel space-y-3 text-sm" data-testid="dms-empty">
				{#if meta.all > 0}
					<p>{tx('dms.all.noHits')}</p>
					<Button type="button" variant="outline" class="min-h-11" onclick={clearFilters}>{tx('dms.all.clearFilters')}</Button>
				{:else}
					<p>{tx(folderId ? 'dms.all.emptyFolder' : 'dms.all.empty')}</p>
					{#if !folderId && workspace.can('dms.document.trash')}<a href="/dms/trash" class="text-ui-accent-ink inline-flex min-h-11 items-center underline">{tx('dms.all.openTrash')}</a>{/if}
				{/if}
			</div>
		{:else}
			<div class="bg-card overflow-x-auto rounded-xl border" bind:clientWidth={width} aria-busy={loading}>
				<div role="table" aria-label={tx('dms.all.listLabel')} aria-rowcount={rows.count + 1} style={`min-width: ${minWidth}`} data-testid="dms-table">
					<div role="row" aria-rowindex={1} class="text-muted-foreground grid h-11 items-center border-b text-sm" style={`grid-template-columns: ${template}`}>
						<div role="columnheader" class="flex justify-center">
							{#if canBulk}
								<label class="flex size-11 items-center justify-center">
									<input type="checkbox" class="accent-ui-accent size-5" checked={allSelected} indeterminate={selected.size > 0 && !allSelected} disabled={selecting || bulkRunning} onchange={toggleAll} aria-label={tx('dms.all.selectAll', { count: count(total) })} data-testid="dms-select-all" />
								</label>
							{/if}
						</div>
						<div role="columnheader"><span class="sr-only">{tx('dms.all.preview')}</span></div>
						{#each columns as column (column.key)}
							<div role="columnheader" class="min-w-0 px-2 {column.end ? 'text-right' : ''}" aria-sort={column.sort && sort.key === column.sort ? (sort.desc ? 'descending' : 'ascending') : undefined}>
								{#if column.sort}
									<button
										type="button"
										class="hover:text-foreground focus-visible:ring-ring/50 inline-flex min-h-11 max-w-full items-center gap-1 rounded-sm font-semibold focus-visible:ring-3 focus-visible:outline-none {sort.key === column.sort ? 'text-foreground' : ''}"
										onclick={() => changeAddress(sortChanges(nextSort(sort, { key: column.sort as string, label: '', desc: ['date', 'amount', 'received'].includes(column.key) })))}
										data-testid={`sort-${column.sort}`}
									>
										<span class="truncate">{label(column.key)}</span>{#if sort.key === column.sort}<span aria-hidden="true">{sort.desc ? '↓' : '↑'}</span>{/if}
									</button>
								{:else}
									<span class="font-semibold">{label(column.key)}</span>
								{/if}
							</div>
						{/each}
					</div>
					<!-- the rows near the screen, each at its place; the box has the height of all of them -->
					<!-- keys of the rows bubble up to the box --><!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
					<div role="rowgroup" class="relative" style={`height: ${rows.count * rowHeight}px`} bind:this={listElement} onkeydown={onListKey}>
						{#each visible as index (index)}
							{@const row = rows.at(index)}
							{#if row.kind === 'group' && grouped}
								{@const group = grouped[row.index]}
								<div role="row" aria-rowindex={index + 2} class="bg-muted/60 absolute inset-x-0 grid items-center border-b text-sm" style={`top: ${index * rowHeight}px; height: ${rowHeight}px; grid-template-columns: 2.75rem minmax(0, 1fr)`} data-testid="dms-group">
									<div role="cell" class="flex justify-center">
										{#if canBulk}
											<label class="flex size-11 items-center justify-center">
												<input type="checkbox" class="accent-ui-accent size-5" checked={groupState(row.index)} disabled={selecting || bulkRunning} onchange={(e) => void addRange(rows.start(row.index), rows.start(row.index) + group.count, e.currentTarget.checked)} aria-label={tx('dms.all.selectGroup', { group: monthName(group.key) })} data-testid="dms-group-select" />
											</label>
										{/if}
									</div>
									<div role="cell" class="flex min-w-0 flex-wrap items-baseline gap-x-3 px-2">
										<span class="font-semibold">{monthName(group.key)}</span>
										<span class="text-muted-foreground truncate tabular-nums">{group.count === 1 ? tx('dms.all.countOne') : tx('dms.all.count', { count: count(group.count) })}{#if sumText(group.sums)}{' · '}{sumText(group.sums)}{/if}</span>
									</div>
								</div>
							{:else if row.kind === 'doc'}
								{@const item = itemAt(row.offset)}
								<!-- svelte-ignore a11y_click_events_have_key_events, a11y_interactive_supports_focus (the keyboard path is the title link in the row) -->
								<div
									role="row"
									aria-rowindex={index + 2}
									class="hover:bg-muted/50 absolute inset-x-0 grid items-center border-b text-sm {item && chosen?.id === item.id ? 'bg-ui-accent-soft' : ''}"
									style={`top: ${index * rowHeight}px; height: ${rowHeight}px; grid-template-columns: ${template}`}
									data-testid={item ? 'dms-row' : 'dms-row-pending'}
									onclick={(e) => item && cellClick(e, row.offset, item)}
									ondblclick={(e) => item && cellDoubleClick(e, row.offset, item)}
								>
									{#if item}
										<div role="cell" class="flex justify-center">
											{#if canBulk}
												<label class="flex size-11 items-center justify-center">
													<input type="checkbox" class="accent-ui-accent size-5" checked={selected.has(item.id)} disabled={bulkRunning} onclick={(e) => toggle(row.offset, item, e.shiftKey)} aria-label={tx('dms.all.select', { title: item.title })} data-testid="dms-row-select" />
												</label>
											{/if}
										</div>
										<div role="cell" class="flex h-full items-center overflow-hidden py-1">
											<div class="origin-left scale-[0.7]"><DocumentThumb tenant={tenantId} id={item.id} available={item.has_thumbnail} /></div>
										</div>
										{#each columns as column (column.key)}
											{#if column.key === 'title'}
												<div role="cell" class="@container min-w-0 px-2">
													<div class="flex min-w-0 items-center gap-2">
														<a href={`/dms/${item.id}`} data-row-link data-offset={row.offset} tabindex={row.offset === focused || !visible.some((i) => rows.rowOf(focused) === i) ? 0 : -1} class="focus-visible:ring-ring/50 min-w-0 truncate rounded-sm py-1 font-medium focus-visible:ring-3 focus-visible:outline-none" title={item.title} onclick={(e) => rowClick(e, row.offset, item)}>{item.title}</a>
														{#if item.detected_kind}<span class="shrink-0 rounded-md border px-1.5 text-xs max-sm:hidden" data-testid="dms-row-kind-conflict">{tx('dms.kind.detected', { kind: kindName(item.detected_kind) })}</span>{/if}
														{#if item.open_suggestions}<span class="text-muted-foreground shrink-0 rounded-md border px-1.5 text-xs @max-[20rem]:hidden" data-testid="dms-row-suggestions">{item.open_suggestions === 1 ? tx('dms.all.suggestionOne') : tx('dms.all.suggestions', { count: count(item.open_suggestions) })}</span>{/if}
														{#if item.duplicate}<span class="shrink-0 rounded-md border px-1.5 text-xs">{tx('dms.all.duplicate')}</span>{/if}
														{#if item.status === 'quarantine'}<span class="text-destructive shrink-0 rounded-md border px-1.5 text-xs" data-testid="dms-row-quarantine">{tx('dms.all.unreadable')}</span>{/if}
														{#if item.status === 'processing'}<span class="text-muted-foreground shrink-0 rounded-md border px-1.5 text-xs">{tx('dms.all.processing')}</span>{/if}
													</div>
													{#if item.snippet && !narrow}
														<p class="text-muted-foreground truncate text-xs" data-testid="dms-snippet">{#each parseSnippet(item.snippet) as part, i (i)}{#if part.mark}<mark>{part.text}</mark>{:else}{part.text}{/if}{/each}</p>
													{/if}
													{#if narrow}
														<p class="text-muted-foreground flex min-w-0 gap-1 text-xs">
															{#if item.date}<span class="shrink-0">{formatDate(item.date, i18n.locale)}{item.correspondent ? ' ·' : ''}</span>{/if}<span class="min-w-0 truncate">{item.correspondent ?? ''}</span>{#if item.overdue}<span class="text-destructive shrink-0">{tx('dms.all.overdue')}</span>{/if}
														</p>
													{/if}
												</div>
											{:else}
												<div role="cell" class="{cellClass} {column.end ? 'text-right tabular-nums' : ''} {column.key === 'due' && item.overdue ? 'text-destructive font-medium' : ''}" title={cell(column.key, item)} data-testid={`dms-row-${column.key}`}>
													{#if column.key === 'due' && item.overdue}<TriangleAlert class="mr-1 inline size-3.5" aria-hidden="true" /><span class="sr-only">{tx('dms.all.overdue')}: </span>{/if}{cell(column.key, item)}
												</div>
											{/if}
										{/each}
									{:else}
										<div role="cell" class="col-span-full px-3"><div class="bg-muted h-4 w-2/3 animate-pulse rounded" aria-hidden="true"></div><span class="sr-only">{tx('dms.all.loading')}</span></div>
									{/if}
								</div>
							{/if}
						{/each}
					</div>
				</div>
			</div>
		{/if}
	</div>
	{#if wide && chosenItem}
		<div class="sticky top-20 w-80 shrink-0 min-[1600px]:w-96">
			<DocumentPreview
				tenant={tenantId}
				item={chosenItem}
				kind={kindOf(chosenItem)}
				folder={folders.name(chosenItem.folder_id) || tx('dms.all.inbox')}
				tags={tagNames(chosenItem.tag_ids)}
				onopen={() => open(chosen!.offset, chosenItem)}
				onclose={() => (chosen = null)}
			/>
		</div>
	{/if}
</div>

{#if dragging > 0 && canCreate}
	<div class="pointer-events-none fixed inset-0 z-40 flex items-center justify-center bg-black/30">
		<p class="bg-card rounded-xl border-2 border-dashed px-6 py-4 font-medium" data-testid="dms-drop-hint">{tx('dms.all.dropHint')}</p>
	</div>
{/if}

<dialog bind:this={helpDialog} class="bg-card text-foreground m-auto w-full max-w-md rounded-xl border p-5 shadow-lg backdrop:bg-black/40" aria-labelledby="dms-keys-title" data-testid="dms-keys-dialog">
	<h2 id="dms-keys-title" class="panel-title mb-3">{tx('dms.all.keys')}</h2>
	<dl class="grid grid-cols-[7rem_1fr] gap-y-2 text-sm">
		{#each KEYS as [key, text] (text)}
			<dt><kbd class="bg-muted rounded px-1.5 py-0.5 font-mono text-xs">{key}</kbd></dt>
			<dd>{tx(text)}</dd>
		{/each}
	</dl>
	<div class="mt-4 flex justify-end"><Button type="button" class="min-h-11" onclick={() => helpDialog?.close()}>{tx('table.done')}</Button></div>
</dialog>
