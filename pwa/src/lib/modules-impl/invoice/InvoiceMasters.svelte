<script lang="ts">
	import { tick } from 'svelte';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import X from '@lucide/svelte/icons/x';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { ApiError, invoiceMasterApi, type InvoiceDocumentType, type InvoiceSeries } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import type { DocumentKind } from './documents';
	import { ALL_KINDS, applySetup, codeFromName, formatProblem, formatProblemToken, formatScope, missingKinds, previewNumber, setupPlan } from './masters';

	/**
	 * Master data of the invoice module (card 3E3CDA78): document types and number series of the tenant. A fresh tenant has none;
	 * the standard set creates one type with its own yearly series per kind in one click. Technical codes are derived from the
	 * name and never shown. The backend stays the judge: formats are checked again there, used series keep their format.
	 */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	const MANAGE = 'invoice.master.manage';
	const canManage = $derived(workspace.can(MANAGE));

	let series = $state<InvoiceSeries[]>([]);
	let types = $state<InvoiceDocumentType[]>([]);
	let abbreviation = $state<string | null>(null);
	let loading = $state(true);
	let loadError = $state<string | null>(null);
	let status = $state<string | null>(null);
	let setupBusy = $state(false);
	let setupError = $state<string | null>(null);
	// every confirmation offers the way back to the documents once at least one type is usable (same on phone and desktop)
	const showDocumentsLink = $derived(types.some((t) => t.active));
	/** "Selbst einrichten" on the empty page: show the lists without the standard set. */
	let customSetup = $state(false);
	/** The types table already names each series and its next number, so the series list stays folded until needed. */
	let seriesOpen = $state(false);

	async function load() {
		loadError = null;
		try {
			const [s, t] = await Promise.all([invoiceMasterApi.series(tenantId), invoiceMasterApi.types(tenantId)]);
			series = s.items;
			types = t.items;
			if (types.length === 0) seriesOpen = true;
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	async function loadAbbreviation() {
		try {
			abbreviation = (await invoiceMasterApi.settings(tenantId)).abbreviation ?? null;
		} catch {
			abbreviation = null;
		}
	}
	void load();
	void loadAbbreviation();

	const missing = $derived(missingKinds(types));
	const isEmpty = $derived(types.length === 0 && series.length === 0);
	const showLists = $derived(!isEmpty || customSetup);
	const kindName = (kind: string) => tx(`invoice.kind.${kind}`);
	const missingText = $derived(
		tx(missing.length === 1 ? 'invoice.masters.setupMissingOne' : 'invoice.masters.setupMissingText', {
			kinds: new Intl.ListFormat(i18n.locale, { style: 'long', type: 'conjunction' }).format(missing.map(kindName))
		})
	);
	const exampleNumber = $derived(previewNumber('AN-{YYYY}-{N:4}', { counter: 1 }) ?? '');

	async function runSetup() {
		setupBusy = true;
		setupError = null;
		status = null;
		try {
			// recompute from the server state: an interrupted earlier run never creates anything twice
			const [s, t] = await Promise.all([invoiceMasterApi.series(tenantId), invoiceMasterApi.types(tenantId)]);
			const count = await applySetup(tenantId, setupPlan(t.items, s.items), invoiceMasterApi);
			await load();
			seriesOpen = false;
			status = count === 1 ? tx('invoice.masters.setupDoneOne') : tx('invoice.masters.setupDone', { count });
		} catch (e) {
			setupError = errorMessage(e);
			await load();
		} finally {
			setupBusy = false;
		}
	}

	function focusFirst(node: HTMLElement) {
		void tick().then(() => node.querySelector<HTMLInputElement>('input:not([disabled])')?.focus());
	}

	// ---- number series ----
	/** `undefined`: no form; `null`: creating; a row: editing it. */
	let editingSeries = $state<InvoiceSeries | null | undefined>(undefined);
	let seriesForm = $state({ name: '', format: '', start: '1', next: '', active: true });
	let seriesSubmitted = $state(false);
	let seriesError = $state<string | null>(null);
	let seriesSaving = $state(false);

	function startSeries(row: InvoiceSeries | null, fromType = false) {
		if (!fromType) typeDraft = null;
		editingTypeRow = undefined;
		editingSeries = row;
		seriesOpen = true;
		status = null;
		seriesSubmitted = false;
		seriesError = null;
		seriesForm = row ? { name: row.name, format: row.number_format, start: String(row.start_number), next: '', active: row.active } : { name: '', format: 'RE-{YYYY}-{N:4}', start: '1', next: '', active: true };
	}

	const formatLocked = $derived(editingSeries?.in_use === true);
	// locked because numbers were issued, or only because the first number was set above 1 (or by an import)
	const lockedText = $derived(editingSeries?.numbers_issued ? tx('invoice.masters.series.formatLocked') : tx('invoice.masters.series.startLocked'));
	const formatIssue = $derived(formatLocked ? null : formatProblem(seriesForm.format));
	const formatIssueText = $derived(
		formatIssue ? tx(`invoice.masters.series.problem.${formatIssue}`, { token: formatProblemToken(seriesForm.format) ?? '' }) : null
	);
	const isNumber = (text: string) => /^\d{1,12}$/.test(text.trim()) && Number(text) >= 1;
	const startValid = $derived(isNumber(seriesForm.start));
	/** The period of the pattern: every new year (month) begins with the first number again. */
	const seriesScope = $derived(editingSeries?.in_use ? editingSeries.counter_scope : formatIssue ? null : formatScope(seriesForm.format));
	const periodic = $derived(seriesScope === 'per_year' || seriesScope === 'per_month');
	/** A series that counts on for ever has its first number behind it once it is used. */
	const showStart = $derived(!editingSeries?.in_use || periodic);
	/** Only for a new series: the running year of another program goes on without a gap. */
	const showNext = $derived(!editingSeries && periodic);
	const nextValid = $derived(!showNext || !seriesForm.next.trim() || isNumber(seriesForm.next));
	const seriesExample = $derived.by(() => {
		if (editingSeries?.in_use) return editingSeries.next_number_preview;
		if (formatIssue) return null;
		const first = startValid ? Number(seriesForm.start) : 1;
		const counter = showNext && isNumber(seriesForm.next) ? Number(seriesForm.next) : first;
		return previewNumber(seriesForm.format, { counter, abbreviation });
	});

	async function saveSeries(event: SubmitEvent) {
		event.preventDefault();
		seriesSubmitted = true;
		seriesError = null;
		const name = seriesForm.name.trim();
		if (!name || formatIssue || (showStart && !startValid) || !nextValid) return;
		seriesSaving = true;
		try {
			let createdId: string | null = null;
			if (editingSeries) {
				const body: { name: string; active: boolean; number_format?: string; start_number?: number } = { name, active: seriesForm.active };
				if (showStart && Number(seriesForm.start) !== editingSeries.start_number) body.start_number = Number(seriesForm.start);
				if (!editingSeries.in_use && seriesForm.format.trim() !== editingSeries.number_format) body.number_format = seriesForm.format.trim();
				await invoiceMasterApi.updateSeries(tenantId, editingSeries.id, body);
			} else {
				const start = Number(seriesForm.start);
				const created = await invoiceMasterApi.createSeries(tenantId, {
					code: codeFromName(name, series.map((s) => s.code)),
					name,
					number_format: seriesForm.format.trim(),
					active: seriesForm.active,
					...(start > 1 ? { start_number: start } : {}),
					...(showNext && seriesForm.next.trim() ? { next_number: Number(seriesForm.next) } : {})
				});
				createdId = created.id;
			}
			editingSeries = undefined;
			status = tx('invoice.masters.saved');
			await load();
			if (typeDraft) returnToType(createdId);
		} catch (e) {
			seriesError = describeSaveError(e, 'number_format');
		} finally {
			seriesSaving = false;
		}
	}

	/** 409 on create/update = name (code) taken; a field error on the format gets its own text; the rest the common error text. */
	function describeSaveError(e: unknown, formatField?: string): string {
		if (e instanceof ApiError) {
			if (e.code === 'series_in_use') return tx('error.series_in_use');
			if (e.status === 409) return tx('invoice.masters.problem.duplicate');
			const field = e.fieldErrors.find((f) => f.field === formatField);
			if (field) {
				const key = `invoice.masters.series.problem.${field.code}`;
				const text = tx(key, { token: '' });
				return text === key ? tx('invoice.masters.series.problem.invalid') : text;
			}
		}
		return errorMessage(e);
	}

	function cancelSeries() {
		editingSeries = undefined;
		if (typeDraft) returnToType(null);
	}

	// ---- document types ----
	/** A type form left for "Neue Nummernserie anlegen": restored after the series is saved (with it chosen) or cancelled. */
	let typeDraft = $state<{ row: InvoiceDocumentType | null; form: typeof typeForm } | null>(null);

	function newSeriesFromType() {
		typeDraft = { row: editingTypeRow ?? null, form: { ...typeForm } };
		startSeries(null, true);
	}

	function returnToType(seriesId: string | null) {
		if (!typeDraft) return;
		const draft = typeDraft;
		typeDraft = null;
		editingSeries = undefined;
		editingTypeRow = draft.row;
		typeSubmitted = false;
		typeError = null;
		typeForm = { ...draft.form, seriesId: seriesId ?? draft.form.seriesId };
	}

	let editingTypeRow = $state<InvoiceDocumentType | null | undefined>(undefined);
	let typeForm = $state<{ name: string; kind: DocumentKind; seriesId: string; active: boolean }>({ name: '', kind: 'invoice', seriesId: '', active: true });
	let typeSubmitted = $state(false);
	let typeError = $state<string | null>(null);
	let typeSaving = $state(false);
	const selectableSeries = $derived(series.filter((s) => s.active || s.id === editingTypeRow?.default_series_id));

	function startType(row: InvoiceDocumentType | null) {
		typeDraft = null;
		editingSeries = undefined;
		editingTypeRow = row;
		status = null;
		typeSubmitted = false;
		typeError = null;
		typeForm = row
			? { name: row.name, kind: row.kind, seriesId: row.default_series_id ?? '', active: row.active }
			: { name: '', kind: missing[0] ?? 'invoice', seriesId: '', active: true };
	}

	async function saveType(event: SubmitEvent) {
		event.preventDefault();
		typeSubmitted = true;
		typeError = null;
		const name = typeForm.name.trim();
		if (!name) return;
		typeSaving = true;
		try {
			const seriesId = typeForm.seriesId || null;
			if (editingTypeRow) await invoiceMasterApi.updateType(tenantId, editingTypeRow.id, { name, default_series_id: seriesId, active: typeForm.active });
			else
				await invoiceMasterApi.createType(tenantId, {
					code: codeFromName(name, types.map((t) => t.code)),
					name,
					kind: typeForm.kind,
					default_series_id: seriesId,
					active: typeForm.active
				});
			editingTypeRow = undefined;
			status = tx('invoice.masters.saved');
			await load();
		} catch (e) {
			typeError = describeSaveError(e);
		} finally {
			typeSaving = false;
		}
	}

	// ---- delete ----
	let deleting = $state<{ what: 'series' | 'types'; id: string; name: string } | null>(null);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);

	async function confirmDelete() {
		if (!deleting) return;
		const { what, id } = deleting;
		deleteBusy = true;
		deleteError = null;
		try {
			if (what === 'series') await invoiceMasterApi.deleteSeries(tenantId, id);
			else await invoiceMasterApi.deleteType(tenantId, id);
			deleting = null;
			status = null;
			await load();
		} catch (e) {
			deleteError =
				e instanceof ApiError && e.code === 'series_in_use'
					? tx('error.series_in_use')
					: e instanceof ApiError && e.status === 409
						? tx(`invoice.masters.${what}.deleteInUse`)
						: errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}

	const note = 'text-muted-foreground block text-xs font-normal';
</script>


<PageHeader title={tx('invoice.masters.title')} lead={tx('invoice.masters.lead')} testid="invoice-masters-title" />

{#if loadError}
	<!-- plain words instead of the server's title (acceptance round 2, N1): what did not load, that nothing is lost, and the retry -->
	<div data-testid="invoice-masters-load-error">
		<ErrorBanner message={tx('invoice.masters.loadError')} />
		<Button type="button" variant="outline" class="mb-4" onclick={() => void load()} data-testid="invoice-masters-retry">{tx('common.retry')}</Button>
	</div>
{/if}

{#if loading}
	<p class="text-muted-foreground text-sm" role="status" data-testid="invoice-masters-loading">{tx('common.loading')}</p>
{:else if !loadError}
	{#if isEmpty}
		<section class="panel mb-5 space-y-3" data-testid="invoice-masters-empty" aria-labelledby="masters-empty-title">
			<h2 id="masters-empty-title" class="panel-title">{tx('invoice.masters.empty.title')}</h2>
			<p class="text-muted-foreground max-w-2xl text-sm">{tx('invoice.masters.empty.text', { example: exampleNumber })}</p>
			{#if canManage}
				<div class="flex flex-wrap gap-2">
					<Button type="button" disabled={setupBusy} onclick={runSetup} data-testid="invoice-setup">
						{setupBusy ? tx('invoice.masters.setupBusy') : tx('invoice.masters.setup')}
					</Button>
					{#if !customSetup}
						<Button type="button" variant="outline" onclick={() => ((customSetup = true), startSeries(null))} data-testid="masters-custom">{tx('invoice.masters.custom')}</Button>
					{/if}
				</div>
			{:else}
				<p class="text-sm">{tx('invoice.masters.empty.readonly')}</p>
			{/if}
			<ErrorBanner message={setupError} />
		</section>
	{:else if missing.length > 0 && canManage}
		<section class="panel mb-5 space-y-3" data-testid="invoice-masters-missing">
			<p class="text-sm">{missingText}</p>
			<Button type="button" variant="outline" disabled={setupBusy} onclick={runSetup} data-testid="invoice-setup">
				{setupBusy ? tx('invoice.masters.setupBusy') : tx('invoice.masters.setupMissing')}
			</Button>
			<ErrorBanner message={setupError} />
		</section>
	{/if}

	{#if !canManage}
		<p class="text-muted-foreground mb-4 text-sm" data-testid="invoice-masters-readonly">{tx('invoice.masters.readonly')}</p>
	{/if}

	{#if showLists}
		<section class="panel mb-5" aria-labelledby="types-title" data-testid="types-section">
			<div class="mb-3 flex flex-wrap items-center justify-between gap-2">
				<h2 id="types-title" class="panel-title">{tx('invoice.masters.types.title')}</h2>
				{#if canManage && editingTypeRow === undefined}
					<Button type="button" variant="outline" size="sm" onclick={() => startType(null)} data-testid="type-new">{tx('invoice.masters.types.new')}</Button>
				{/if}
			</div>

			{#if editingTypeRow !== undefined}
				<form class="bg-muted/40 mb-4 space-y-3 rounded-lg border p-4" onsubmit={saveType} novalidate data-testid="type-form" use:focusFirst>
					<h3 class="font-medium">{tx(editingTypeRow ? 'invoice.masters.types.formEdit' : 'invoice.masters.types.formNew')}</h3>
					<div class="grid gap-3 sm:grid-cols-3">
						<label class="block text-sm">
							<span class="mb-1 block">{tx('invoice.masters.types.name')}</span>
							<Input bind:value={typeForm.name} maxlength={100} aria-invalid={typeSubmitted && !typeForm.name.trim()} aria-describedby={typeSubmitted && !typeForm.name.trim() ? 'type-name-error' : undefined} data-testid="type-name" />
							{#if typeSubmitted && !typeForm.name.trim()}<span id="type-name-error" class="text-destructive mt-1 block text-xs">{tx('invoice.masters.problem.name')}</span>{/if}
						</label>
						<label class="block text-sm">
							<span class="mb-1 block">{tx('invoice.masters.types.kind')}</span>
							<select class={selectClass} bind:value={typeForm.kind} disabled={editingTypeRow !== null} aria-describedby={editingTypeRow ? 'type-kind-locked' : undefined} data-testid="type-kind">
								{#each ALL_KINDS as kind (kind)}<option value={kind}>{kindName(kind)}</option>{/each}
							</select>
							{#if editingTypeRow}<span id="type-kind-locked" class="text-muted-foreground mt-1 block text-xs">{tx('invoice.masters.types.kindLocked')}</span>{/if}
						</label>
						<label class="block text-sm">
							<span class="mb-1 block">{tx('invoice.masters.types.series')}</span>
							<select class={selectClass} bind:value={typeForm.seriesId} aria-describedby={typeForm.seriesId ? undefined : 'type-no-series'} data-testid="type-series">
								<option value="">{tx('invoice.masters.types.seriesNone')}</option>
								{#each selectableSeries as s (s.id)}<option value={s.id}>{s.name}</option>{/each}
							</select>
						</label>
					</div>
					<div class="flex flex-wrap items-center gap-x-3 gap-y-2">
						{#if !typeForm.seriesId}
							<p id="type-no-series" class="text-sm text-warning-ink" data-testid="type-no-series">{tx('invoice.masters.types.noSeriesWarn')}</p>
						{/if}
						<Button type="button" variant="outline" size="sm" onclick={newSeriesFromType} data-testid="type-series-new">{tx('invoice.masters.types.seriesNew')}</Button>
					</div>
					<label class="flex items-center gap-2 text-sm">
						<input type="checkbox" class="size-4" bind:checked={typeForm.active} data-testid="type-active" />
						{tx('invoice.masters.types.activeLabel')}
					</label>
					<ErrorBanner message={typeError} />
					<div class="flex flex-wrap gap-2">
						<Button type="submit" disabled={typeSaving} data-testid="type-save">
							{typeSaving ? tx('invoice.masters.saving') : tx(editingTypeRow ? 'invoice.masters.save' : 'invoice.masters.types.create')}
						</Button>
						<Button type="button" variant="outline" onclick={() => (editingTypeRow = undefined)} data-testid="type-cancel">{tx('invoice.masters.cancel')}</Button>
					</div>
				</form>
			{/if}

			{#if types.length === 0}
				<p class="text-muted-foreground text-sm" data-testid="types-empty">{tx('invoice.masters.types.empty')}</p>
			{:else}
				<table class="table-cards w-full text-left text-sm" data-testid="types-table">
					<caption class="sr-only">{tx('invoice.masters.types.title')}</caption>
					<thead>
						<tr class="text-muted-foreground border-b">
							<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.types.col.name')}</th>
							<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.types.col.series')}</th>
							{#if canManage}<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.masters.edit')}</span></th>{/if}
						</tr>
					</thead>
					<tbody>
						{#each types as row (row.id)}
							{@const typeSeries = series.find((s) => s.id === row.default_series_id)}
							<tr class="border-b last:border-b-0" data-testid="type-row">
								<td class="py-2 pr-3 font-medium break-words">
									{row.name}
									{#if kindName(row.kind) !== row.name}<span class={note}>{kindName(row.kind)}</span>{/if}
									{#if !row.active}<span class={note}>{tx('invoice.masters.inactive')}</span>{/if}
								</td>
								<td class="py-2 pr-3" data-label={tx('invoice.masters.types.col.series')}>
									{#if typeSeries}
										<span>{typeSeries.name}{#if typeSeries.next_number_preview}<span class="hidden sm:inline" aria-hidden="true" data-testid="type-series-sep">{' · '}</span><span class="text-muted-foreground block whitespace-nowrap sm:inline">{tx('invoice.masters.types.next', { number: typeSeries.next_number_preview })}</span>{/if}</span>
									{:else}
										<span class="text-warning-ink"><span class="font-medium">{tx('invoice.masters.types.noSeries')}</span><span class="block text-xs">{tx('invoice.masters.types.noSeriesRow')}</span></span>
									{/if}
								</td>
								{#if canManage}
									<td class="py-2">
										<div class="flex flex-wrap justify-end gap-2">
											<Button type="button" size="sm" variant="outline" aria-label={tx('invoice.masters.types.editLabel', { name: row.name })} onclick={() => startType(row)} data-testid="type-edit">{tx('invoice.masters.edit')}</Button>
											<Button type="button" size="sm" variant="outline" aria-label={tx('invoice.masters.types.deleteLabel', { name: row.name })} onclick={() => ((deleting = { what: 'types', id: row.id, name: row.name }), (deleteError = null))} data-testid="type-delete">{tx('invoice.masters.delete')}</Button>
										</div>
									</td>
								{/if}
							</tr>
						{/each}
					</tbody>
				</table>
			{/if}
		</section>

		<section class="panel mb-5" aria-labelledby="series-title" data-testid="series-section">
			<details bind:open={seriesOpen} class="group">
				<summary class="-m-1 flex cursor-pointer list-none items-center justify-between gap-2 rounded-md p-1 [&::-webkit-details-marker]:hidden" data-testid="series-toggle">
					<h2 id="series-title" class="panel-title">{tx('invoice.masters.series.toggle', { count: series.length })}</h2>
					<ChevronDown class="text-muted-foreground size-4 shrink-0 transition-transform group-open:rotate-180" aria-hidden="true" />
				</summary>
				<div class="mt-3">
					{#if canManage && editingSeries === undefined}
						<Button type="button" variant="outline" size="sm" class="mb-3" onclick={() => startSeries(null)} data-testid="series-new">{tx('invoice.masters.series.new')}</Button>
					{/if}

					{#if editingSeries !== undefined}
						<form class="bg-muted/40 mb-4 space-y-3 rounded-lg border p-4" onsubmit={saveSeries} novalidate data-testid="series-form" use:focusFirst>
							<h3 class="font-medium">{tx(editingSeries ? 'invoice.masters.series.formEdit' : 'invoice.masters.series.formNew')}</h3>
							<div class="grid gap-3 sm:grid-cols-2">
								<label class="block text-sm">
									<span class="mb-1 block">{tx('invoice.masters.series.name')}</span>
									<Input bind:value={seriesForm.name} maxlength={100} aria-invalid={seriesSubmitted && !seriesForm.name.trim()} aria-describedby={seriesSubmitted && !seriesForm.name.trim() ? 'series-name-error' : undefined} data-testid="series-name" />
									{#if seriesSubmitted && !seriesForm.name.trim()}<span id="series-name-error" class="text-destructive mt-1 block text-xs">{tx('invoice.masters.problem.name')}</span>{/if}
								</label>
								<label class="block text-sm">
									<span class="mb-1 block">{tx('invoice.masters.series.format')}</span>
									<Input
										bind:value={seriesForm.format}
										disabled={formatLocked}
										maxlength={100}
										spellcheck={false}
										autocomplete="off"
										class="font-mono"
										aria-invalid={formatIssueText !== null}
										aria-describedby={formatLocked ? 'series-format-locked' : formatIssueText ? 'series-format-error series-format-help' : 'series-format-help'}
										data-testid="series-format"
									/>
									{#if formatIssueText}<span id="series-format-error" class="text-destructive mt-1 block text-xs" data-testid="series-format-error">{formatIssueText}</span>{/if}
								</label>
							</div>
							{#if formatLocked}
								<p id="series-format-locked" class="text-muted-foreground text-xs" data-testid="series-format-locked">{lockedText}</p>
							{:else}
								<p id="series-format-help" class="text-muted-foreground text-xs" data-testid="series-format-help">{tx('invoice.masters.series.formatHelp')}</p>
							{/if}
							{#if showStart}
							<div class="grid gap-3 sm:grid-cols-2">
								<label class="block text-sm">
									<span class="mb-1 block">{tx(`invoice.masters.series.start.${seriesScope ?? 'continuous'}`)}</span>
									<Input bind:value={seriesForm.start} inputmode="numeric" aria-invalid={!startValid} aria-describedby={startValid ? 'series-start-help' : 'series-start-error series-start-help'} data-testid="series-start" />
									{#if !startValid}<span id="series-start-error" class="text-destructive mt-1 block text-xs">{tx('invoice.masters.series.problem.start')}</span>{/if}
									<span id="series-start-help" class="text-muted-foreground mt-1 block text-xs">{tx(`invoice.masters.series.startHelp.${editingSeries ? 'edit' : periodic ? 'period' : 'continuous'}`)}</span>
								</label>
								{#if showNext}
									<label class="block text-sm">
										<span class="mb-1 block">{tx(`invoice.masters.series.next.${seriesScope}`)}</span>
										<Input bind:value={seriesForm.next} inputmode="numeric" aria-invalid={!nextValid} aria-describedby={nextValid ? 'series-next-help' : 'series-next-error series-next-help'} data-testid="series-next" />
										{#if !nextValid}<span id="series-next-error" class="text-destructive mt-1 block text-xs">{tx('invoice.masters.series.problem.start')}</span>{/if}
										<span id="series-next-help" class="text-muted-foreground mt-1 block text-xs">{tx('invoice.masters.series.nextHelp')}</span>
									</label>
								{/if}
							</div>
							{/if}
							<p class="text-sm" aria-live="polite">
								<span class="text-muted-foreground">{tx('invoice.masters.series.example')}:</span>
								{#if seriesExample}
									<span class="font-mono font-semibold" data-testid="series-example">{seriesExample}</span>
									{#if !formatIssue}<span class="text-muted-foreground"> · {tx(`invoice.masters.series.scope.${formatScope(seriesForm.format)}`)}</span>{/if}
								{:else if !formatIssue}
									<span class="text-muted-foreground">{tx('invoice.masters.series.exampleUnknown')}</span>
								{:else}
									<span class="text-muted-foreground">–</span>
								{/if}
							</p>
							<label class="flex items-center gap-2 text-sm">
								<input type="checkbox" class="size-4" bind:checked={seriesForm.active} data-testid="series-active" />
								{tx('invoice.masters.series.activeLabel')}
							</label>
							<ErrorBanner message={seriesError} />
							<div class="flex flex-wrap gap-2">
								<Button type="submit" disabled={seriesSaving} data-testid="series-save">
									{seriesSaving ? tx('invoice.masters.saving') : tx(editingSeries ? 'invoice.masters.save' : 'invoice.masters.series.create')}
								</Button>
								<Button type="button" variant="outline" onclick={cancelSeries} data-testid="series-cancel">{tx('invoice.masters.cancel')}</Button>
							</div>
						</form>
					{/if}

					{#if series.length === 0}
						<p class="text-muted-foreground text-sm" data-testid="series-empty">{tx('invoice.masters.series.empty')}</p>
					{:else}
						<table class="table-cards w-full text-left text-sm" data-testid="series-table">
							<caption class="sr-only">{tx('invoice.masters.series.title')}</caption>
							<thead>
								<tr class="text-muted-foreground border-b">
									<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.series.col.name')}</th>
									<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.series.col.format')}</th>
									<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.series.col.next')}</th>
									<th scope="col" class="py-2 pr-3 font-medium">{tx('invoice.masters.series.col.scope')}</th>
									{#if canManage}<th scope="col" class="py-2"><span class="sr-only">{tx('invoice.masters.edit')}</span></th>{/if}
								</tr>
							</thead>
							<tbody>
								{#each series as row (row.id)}
									<tr class="border-b last:border-b-0" data-testid="series-row">
										<td class="py-2 pr-3 font-medium break-words">
											{row.name}
											{#if !row.active}<span class={note}>{tx('invoice.masters.inactive')}</span>{/if}
											{#if row.in_use}<span class={note}>{tx(row.numbers_issued ? 'invoice.masters.series.inUse' : 'invoice.masters.series.startSet')}</span>{/if}
										</td>
										<td class="py-2 pr-3" data-label={tx('invoice.masters.series.col.format')}><span class="font-mono text-xs break-all">{row.number_format}</span></td>
										<td class="py-2 pr-3" data-label={tx('invoice.masters.series.col.next')}>
											{#if row.next_number_preview}<span class="font-mono font-semibold">{row.next_number_preview}</span>{:else}<span class="text-muted-foreground">{tx('invoice.masters.series.noPreview')}</span>{/if}
										</td>
										<td class="py-2 pr-3" data-label={tx('invoice.masters.series.col.scope')}>{tx(`invoice.masters.series.scope.${row.counter_scope}`)}</td>
										{#if canManage}
											<td class="py-2">
												<div class="flex flex-wrap justify-end gap-2">
													<Button type="button" size="sm" variant="outline" aria-label={tx('invoice.masters.series.editLabel', { name: row.name })} onclick={() => startSeries(row)} data-testid="series-edit">{tx('invoice.masters.edit')}</Button>
													{#if !row.in_use}
														<Button type="button" size="sm" variant="outline" aria-label={tx('invoice.masters.series.deleteLabel', { name: row.name })} onclick={() => ((deleting = { what: 'series', id: row.id, name: row.name }), (deleteError = null))} data-testid="series-delete">{tx('invoice.masters.delete')}</Button>
													{/if}
												</div>
											</td>
										{/if}
									</tr>
								{/each}
							</tbody>
						</table>
					{/if}
				</div>
			</details>
		</section>
	{/if}
{/if}

<!-- confirmation stays in view wherever the saved row is (fixed at the bottom, WP-F6m acceptance B7) -->
<div role="status" class="pointer-events-none fixed inset-x-0 bottom-4 max-md:bottom-18 z-30 flex justify-center px-4 lg:pl-68">
	{#if status}
		<p class="bg-background pointer-events-auto flex max-w-xl flex-wrap items-center gap-x-3 gap-y-1 rounded-lg border px-4 py-2 text-sm shadow-lg">
			<span data-testid="invoice-masters-status">{status}</span>
			{#if showDocumentsLink}<a href="/invoice" class="font-medium underline underline-offset-2" data-testid="invoice-masters-to-documents">{tx('invoice.masters.toDocuments')}</a>{/if}
			<button type="button" class="text-muted-foreground hover:text-foreground -mr-1 rounded p-1" aria-label={tx('invoice.masters.closeStatus')} onclick={() => (status = null)} data-testid="invoice-masters-status-close">
				<X class="size-4" aria-hidden="true" />
			</button>
		</p>
	{/if}
</div>
{#if status}<div class="h-24 sm:h-16" aria-hidden="true"></div>{/if}

<ConfirmDialog
	open={deleting !== null}
	title={tx(deleting?.what === 'series' ? 'invoice.masters.series.deleteTitle' : 'invoice.masters.types.deleteTitle')}
	confirmLabel={tx(deleting?.what === 'series' ? 'invoice.masters.series.deleteConfirm' : 'invoice.masters.types.deleteConfirm')}
	destructive
	busy={deleteBusy}
	error={deleteError}
	testid="invoice-masters-delete"
	onconfirm={confirmDelete}
	oncancel={() => (deleting = null)}
>
	<p>{tx(deleting?.what === 'series' ? 'invoice.masters.series.deleteText' : 'invoice.masters.types.deleteText', { name: deleting?.name ?? '' })}</p>
</ConfirmDialog>
