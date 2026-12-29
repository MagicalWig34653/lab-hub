<script lang="ts">
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import Sheet from '#lib/components/app/Sheet.svelte';
	import { ApiError, contactApi, invoiceApi, invoiceMasterApi, type Contact, type InvoiceCalculation, type InvoiceDocument, type InvoiceDocumentType } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { addDays, draftProblems, emptyForm, emptyLine, formFromDocument, mergeForm, previewLines, termOf, termOptions, toInput, toPatch, todayIso, typeForKind, type Carry, type DraftForm, type DraftProblem, type EntryKind } from './documents';
	import CustomerForm from './CustomerForm.svelte';
	import CustomerPicker from './CustomerPicker.svelte';
	import { sameVat } from './customers';
	import SameVatHint from './SameVatHint.svelte';
	import Totals from './Totals.svelte';

	/** New quote, order or invoice (`kind`), or the editor of a stored draft (`draft`, WP-F6b); both with the totals the server calculates. */
	let { tenant, kind, draft, carry, onreload }: { tenant: string; kind?: EntryKind; draft?: InvoiceDocument; carry?: Carry; onreload?: (carry?: Carry) => void } = $props();

	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	let types = $state<InvoiceDocumentType[]>([]);
	let ready = $state(false);
	let error = $state<string | null>(null);
	let busy = $state(false);
	let submitted = $state(false);
	// svelte-ignore state_referenced_locally -- the route remounts the editor per document
	const stored: DraftForm = draft ? formFromDocument(draft) : emptyForm(todayIso());
	// svelte-ignore state_referenced_locally
	const documentKind = draft?.kind ?? kind!;
	const isInvoice = documentKind === 'invoice';
	const isCredit = documentKind === 'credit_note';
	// after a save conflict: the own changes on top of the newly stored version, saved only on the next click
	// svelte-ignore state_referenced_locally
	const merged = carry && mergeForm(carry, stored);
	let form = $state<DraftForm>(structuredClone(merged?.form ?? stored));
	const fieldNames = (keys: (keyof DraftForm)[]) =>
		keys.map((k) => tx(k === 'contactId' ? 'invoice.form.contact' : `invoice.form.${k}`)).join(', ');
	// what the other side stored for a field both changed; lines are too long to repeat, the saved version shows them
	const storedValue = (k: keyof DraftForm): string => {
		if (k === 'lines') return '';
		if (k === 'contactId') return known[stored.contactId]?.display_name ?? '';
		if (k === 'note' || k === 'buyerReference') return stored[k];
		return stored[k] ? formatDate(stored[k], i18n.locale) : '';
	};

	// unsaved input is never dropped without asking; closing the tab gets the browser's own question
	let initial = $state(JSON.stringify(stored));
	const dirty = $derived(JSON.stringify(form) !== initial);
	const leave = new Leave();
	/** The draft changed elsewhere (412) or was finalized meanwhile: saving again cannot work, the input stays. */
	let conflict = $state<'changed' | 'final' | null>(null);
	let problemBox = $state<HTMLDivElement | null>(null);
	const reapply = () => onreload?.({ base: JSON.parse(initial), mine: $state.snapshot(form) });

	/** Contacts this form names: the stored customer, the chosen one. `null`: deleted or merged meanwhile. */
	let known = $state<Record<string, Contact | null>>({});
	const chosen = $derived(form.contactId ? (known[form.contactId] ?? null) : null);
	const contactGone = $derived(!!form.contactId && known[form.contactId] === null);
	async function loadContact(id: string) {
		try {
			const contact = await contactApi.get(tenant, id);
			known[id] = contact.merged_into ? null : contact;
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) known[id] = null;
			else throw e;
		}
	}
	let twins = $state<{ id: string; name: string }[]>([]);
	function choose(contact: Contact) {
		known[contact.id] = contact;
		form.contactId = contact.id;
		twins = sameVat(contact);
	}
	/** New customer in a sheet over the document: the document keeps everything typed so far. */
	let creating = $state(false);
	let sheetDirty = $state(false);
	let sheetBusy = $state(false);

	// payment term of an invoice: the due date follows the invoice date until a date of its own is chosen
	let companyTerm = $state(14);
	const terms = $derived(termOptions(companyTerm));
	let term = $state<number | 'date'>('date');
	function setTerm(next: number | 'date') {
		term = next;
		if (next !== 'date') form.dueDate = addDays(form.issueDate, next);
	}
	function setIssueDate(value: string) {
		form.issueDate = value;
		if (isInvoice && term !== 'date') form.dueDate = addDays(value, term);
	}
	async function loadTerm() {
		if (workspace.can('invoice.master.read')) {
			try {
				companyTerm = (await invoiceMasterApi.settings(tenant)).payment_term_days;
			} catch {
				// the usual term stays; it can be changed right here
			}
		}
		if (draft) return void (term = termOf(form.issueDate, form.dueDate, terms));
		setTerm(companyTerm);
		// the suggested due date is no input of the person: leaving asks nothing
		initial = JSON.stringify({ ...stored, dueDate: form.dueDate });
	}

	async function load() {
		try {
			const ids = [...new Set([form.contactId, stored.contactId])].filter(Boolean);
			const [t] = await Promise.all([invoiceApi.types(tenant), isInvoice ? loadTerm() : null, ...ids.map(loadContact)]);
			types = t.items;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			ready = true;
		}
	}
	void load();

	// several active types of one kind (e.g. "Rechnung" and "Exportrechnung"): the user picks one, the first is preselected
	const kindTypes = $derived(types.filter((t) => t.kind === kind && t.active));
	let chosenTypeId = $state('');
	const documentType = $derived(kindTypes.find((t) => t.id === chosenTypeId) ?? (kind && typeForKind(types, kind)));

	// the draft has no number yet: kind and customer say which one is open
	const editTitle = $derived.by(() => {
		if (!draft) return '';
		const kindName = tx(`invoice.kind.${draft.kind}`);
		const name = known[draft.contact_id ?? '']?.display_name;
		return name ? tx('invoice.form.titleEditFor', { kind: kindName, name }) : tx('invoice.form.titleEdit', { kind: kindName });
	});

	// totals preview of the editor: the server calculates; a short pause collects typing, a late answer to an older state is dropped
	// svelte-ignore state_referenced_locally
	let preview = $state<InvoiceCalculation | InvoiceDocument | null>(draft ?? null);
	let previewError = $state<string | null>(null);
	let calculating = $state(false);
	const pending = $derived(previewLines(form.lines, isCredit));
	/** A new document says nothing about totals before its first line is there. */
	const showTotals = $derived(!!draft || pending === null || pending.length > 0);
	const pendingKey = $derived(JSON.stringify(pending));
	let attempt = $state(0);
	let sequence = 0;
	$effect(() => {
		const key = pendingKey;
		void attempt;
		if (!draft && key === '[]') return;
		const current = ++sequence;
		previewError = null;
		if (key === 'null') {
			calculating = false;
			return;
		}
		calculating = true;
		const id = draft?.id;
		const timer = setTimeout(async () => {
			try {
				const result = await (id ? invoiceApi.calculate(tenant, id, JSON.parse(key)) : invoiceApi.calculateNew(tenant, JSON.parse(key)));
				if (current === sequence) preview = result;
			} catch (e) {
				if (current === sequence) previewError = errorMessage(e);
			} finally {
				if (current === sequence) calculating = false;
			}
		}, 250);
		return () => clearTimeout(timer);
	});
	/** A new invoice can be finalized from here; every other document is stored first. */
	const finalizes = $derived(!draft && isInvoice && workspace.can('invoice.document.finalize'));
	let finalizing = $state(false);
	const problems = $derived(submitted ? draftProblems(form) : []);
	const fieldLabel = (field: string) => tx(`invoice.form.line.${field === 'unitPrice' ? 'unitPrice' : field}`);
	const describe = (p: DraftProblem): string =>
		typeof p === 'string' ? tx(`invoice.form.problem.${p}`) : tx('invoice.form.problem.line', { n: p.line + 1, field: fieldLabel(p.field) });
	const lineInvalid = (index: number, field: string) => problems.some((p) => typeof p !== 'string' && p.line === index && p.field === field);

	/** `finalize`: the new invoice is stored and the document page goes on with what finalizing asks. */
	async function save(finalize = false) {
		if (conflict || busy) return;
		submitted = true;
		if ((!draft && !documentType) || draftProblems(form).length > 0 || contactGone) {
			// the message sits at the top; on a phone the button is far below it
			await tick();
			problemBox?.focus();
			problemBox?.scrollIntoView({ block: 'center' });
			return;
		}
		busy = true;
		finalizing = finalize;
		error = null;
		try {
			// a contact from elsewhere (e.g. from a document) becomes a customer with the first document
			if (chosen && !chosen.is_customer && workspace.can('contact.contact.update')) known[chosen.id] = await contactApi.update(tenant, chosen.id, { is_customer: true });
			const saved = draft
				? await invoiceApi.update(
						tenant,
						draft.id,
						toPatch(form, draft.kind),
						draft.rev
					)
				: await invoiceApi.create(tenant, toInput(form, documentType!.id, documentKind));
			leave.free = true;
			await goto(`/invoice/${saved.id}`, draft ? { state: { invoiceSaved: true } } : finalize ? { state: { finalize: true }, replaceState: true } : undefined);
		} catch (e) {
			leave.free = false;
			if (draft && e instanceof ApiError && (e.status === 412 || e.code === 'document_final_immutable'))
				conflict = e.code === 'document_final_immutable' ? 'final' : 'changed';
			else if (e instanceof ApiError && (e.code === 'contact_merged' || e.fieldErrors.some((f) => f.field === 'contact_id') || (e.status === 404 && !draft))) known[form.contactId] = null;
			else error = errorMessage(e);
			busy = false;
		}
	}
</script>

<PageHeader
	title={draft ? editTitle : tx(isInvoice ? 'invoice.form.titleInvoice' : kind === 'order_confirmation' ? 'invoice.form.titleOrder' : 'invoice.form.titleQuote')}
	lead={isCredit ? tx('invoice.form.creditHint') : draft ? tx('invoice.form.leadEdit') : isInvoice ? tx('invoice.new.hintInvoice') : kind === 'order_confirmation' ? tx('invoice.new.hintOrder') : undefined}
	testid="invoice-form-title"
/>

<ErrorBanner message={error} />

{#if !ready}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{:else if !draft && !documentType}
	<div class="panel max-w-2xl space-y-3" data-testid="invoice-no-type">
		<p>{tx('invoice.form.noType')}</p>
		{#if workspace.can('invoice.master.manage')}
			<Button href="/invoice/masters" data-testid="invoice-setup-link">{tx('invoice.setup.link')}</Button>
		{:else}
			<p class="text-muted-foreground text-sm">{tx('invoice.masters.empty.readonly')}</p>
		{/if}
	</div>
{:else}
	<form class="max-w-3xl space-y-5 max-sm:[&_input]:scroll-mb-24" onsubmit={(event) => {
			event.preventDefault();
			void save(event.submitter?.dataset.finalize !== undefined);
		}} novalidate data-testid={draft ? 'invoice-editor' : 'invoice-form'} data-kind={draft?.kind ?? kind}>
		{#if merged && !conflict}
			<div role="status" class="space-y-1 rounded-lg border px-3 py-2 text-sm" data-testid="invoice-merged">
				<p class="font-medium">
					{merged.mine.length > 0 ? tx('invoice.conflict.merged', { fields: fieldNames(merged.mine) }) : tx('invoice.conflict.mergedNone')}
				</p>
				{#each merged.both as key (key)}
					<p class="text-destructive" data-testid="invoice-merged-both">
						{tx('invoice.conflict.both', { field: fieldNames([key]) })}
						{#if storedValue(key)}{tx('invoice.conflict.bothStored', { value: storedValue(key) })}{/if}
					</p>
				{/each}
				{#if merged.both.length > 0}
					<a class="underline" href={`/invoice/${draft?.id}`} target="_blank" rel="noopener">{tx('invoice.conflict.view')}</a>
				{/if}
			</div>
		{/if}
		{#if problems.length > 0}
			<div bind:this={problemBox} tabindex="-1" role="alert" class="bg-destructive/10 border-transparent text-destructive rounded-lg border px-3 py-2 text-sm" data-testid="invoice-problems">
				<p class="font-medium">{tx('invoice.form.problems')}</p>
				<ul class="list-disc pl-5">
					{#each problems as p, i (i)}<li>{describe(p)}</li>{/each}
				</ul>
			</div>
		{/if}
		<div class="grid gap-4 sm:grid-cols-3">
			{#if !draft && documentType && kindTypes.length > 1}
				<label class="block text-sm sm:col-span-3">
					<span class="mb-1 block">{tx('invoice.form.type')}</span>
					<select class={selectClass} value={documentType.id} onchange={(e) => (chosenTypeId = e.currentTarget.value)} data-testid="invoice-type">
						{#each kindTypes as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
					</select>
				</label>
			{/if}
			<div class="space-y-2 sm:col-span-3">
				{#if contactGone}
					<p role="alert" class="text-destructive text-sm" data-testid="invoice-contact-gone">{tx('invoice.picker.gone')}</p>
				{/if}
				{#if isCredit}
					<!-- a credit note goes to the customer of its invoice -->
					<p class="text-sm"><span class="mb-1 block">{tx('invoice.form.contact')}</span><span class="font-medium" data-testid="invoice-credit-customer">{chosen?.display_name ?? '–'}</span></p>
				{:else}
					<CustomerPicker {tenant} {chosen} invalid={contactGone || problems.includes('contact')} onchoose={choose} onnew={workspace.can('contact.contact.create') ? () => (creating = true) : undefined} />
					<SameVatHint others={twins} />
				{/if}
			</div>
			<label class="block text-sm">
				<span class="mb-1 block">{tx(isInvoice ? 'invoice.form.invoiceDate' : 'invoice.form.issueDate')}</span>
				<Input type="date" bind:value={() => form.issueDate, setIssueDate} data-testid="invoice-issue-date" aria-invalid={problems.includes('issueDate')} />
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx(isInvoice || isCredit ? 'invoice.form.serviceDate' : 'invoice.form.deliveryDate')}</span>
				<Input type="date" bind:value={form.deliveryDate} data-testid="invoice-delivery-date" />
			</label>
		</div>

		{#if isInvoice}
			<fieldset class="space-y-2 text-sm" data-testid="invoice-term">
				<legend class="mb-1">{tx('invoice.form.term')}</legend>
				<div class="flex flex-wrap gap-2">
					{#each [...terms, 'date' as const] as option (option)}
						<label
							class="border-input bg-background text-muted-foreground has-checked:border-ui-accent-ink has-checked:text-ui-accent-ink has-focus-visible:ring-ring/50 flex h-10 cursor-pointer items-center rounded-lg border px-3 has-checked:font-semibold has-focus-visible:ring-3"
						>
							<input type="radio" class="sr-only" name="payment-term" checked={term === option} onchange={() => setTerm(option)} data-testid={`invoice-term-${option}`} />
							{option === 'date' ? tx('invoice.form.term.other') : option === 0 ? tx('invoice.form.term.now') : tx('invoice.form.term.days', { days: option })}
						</label>
					{/each}
				</div>
				{#if term === 'date'}
					<label class="block sm:max-w-56">
						<span class="mb-1 block">{tx('invoice.form.dueDate')}</span>
						<Input type="date" bind:value={form.dueDate} min={form.issueDate} data-testid="invoice-due-date" aria-invalid={problems.includes('dueDate')} />
					</label>
				{:else if form.dueDate}
					<p class="text-muted-foreground" aria-live="polite" data-testid="invoice-due">{tx('invoice.form.term.due', { date: formatDate(form.dueDate, i18n.locale) })}</p>
				{/if}
			</fieldset>
		{/if}

		<fieldset class="space-y-3">
			<legend class="mb-1 text-sm font-medium">{tx('invoice.form.lines')}</legend>
			{#each form.lines as line, index (index)}
				<div class="grid items-end gap-2 sm:grid-cols-[1fr_6rem_8rem_5rem_auto]" data-testid="invoice-line">
					<label class="block text-sm" class:sm:col-span-4={line.kind === 'text'}>
						<span class="mb-1 block">{tx(line.kind === 'text' ? 'invoice.form.line.text' : 'invoice.form.line.description')}</span>
						<Input bind:value={line.description} data-testid="invoice-line-description" aria-invalid={lineInvalid(index, 'description')} />
					</label>
					{#if line.kind !== 'text'}
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.form.line.quantity')}</span>
						<Input inputmode="decimal" bind:value={line.quantity} data-testid="invoice-line-quantity" aria-invalid={lineInvalid(index, 'quantity')} />
					</label>
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.form.line.unitPrice')}</span>
						<Input inputmode="decimal" bind:value={line.unitPrice} data-testid="invoice-line-price" aria-invalid={lineInvalid(index, 'unitPrice')} />
					</label>
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.form.line.taxRate')}</span>
						<Input inputmode="decimal" bind:value={line.taxRate} data-testid="invoice-line-tax" aria-invalid={lineInvalid(index, 'taxRate')} />
					</label>
					{/if}
					<Button
						type="button"
						variant="outline"
						disabled={form.lines.length === 1}
						aria-label={tx('invoice.form.line.remove', { n: index + 1 })}
						onclick={() => (form.lines = form.lines.filter((_, i) => i !== index))}
					>
						<span class="hidden sm:inline" aria-hidden="true">×</span>
						<span class="sm:hidden">{tx('invoice.form.line.remove', { n: index + 1 })}</span>
					</Button>
				</div>
			{/each}
			<Button type="button" variant="outline" onclick={() => (form.lines = [...form.lines, emptyLine()])} data-testid="invoice-line-add">
				{tx('invoice.form.line.add')}
			</Button>
		</fieldset>

		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.form.note')}</span>
			<Input bind:value={form.note} data-testid="invoice-note" />
		</label>
		{#if isInvoice}
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.form.buyerReference')}</span>
				<Input bind:value={form.buyerReference} maxlength={200} aria-describedby="invoice-buyer-reference-hint" data-testid="invoice-buyer-reference" />
				<span id="invoice-buyer-reference-hint" class="text-muted-foreground mt-1 block text-xs">{tx('invoice.form.buyerReferenceHint')}</span>
			</label>
		{/if}

		{#if showTotals}
			<section class="panel space-y-3" aria-labelledby="invoice-preview-title" aria-busy={calculating}>
				<h2 id="invoice-preview-title" class="panel-title">{tx('invoice.preview.title')}</h2>
				<p class="text-muted-foreground text-sm" role="status" data-testid="invoice-preview-state">
					{#if pending === null}
						<span data-testid="invoice-preview-incomplete">{tx('invoice.preview.incomplete')}</span>
					{:else if previewError}
						<span class="text-destructive">{tx('invoice.preview.failed')} {previewError} {tx('invoice.preview.failedHint')}</span>
					{:else if calculating}
						{tx('invoice.preview.calculating')}
					{:else}
						{tx(!draft ? 'invoice.preview.new' : dirty ? 'invoice.preview.current' : 'invoice.preview.unchanged')}
					{/if}
				</p>
				{#if previewError && pending !== null}
					<Button type="button" variant="outline" onclick={() => attempt++} data-testid="invoice-preview-retry">{tx('common.retry')}</Button>
				{/if}
				{#if preview && pending !== null && !previewError}
					<Totals totals={preview} currency={preview.currency} testid="invoice-preview-totals" prefix="preview" />
				{/if}
				{#if draft && ((draft.charges?.length ?? 0) > 0 || Number(draft.discount_total) !== 0)}
					<p class="text-muted-foreground text-sm">{tx('invoice.preview.stored')}</p>
				{/if}
			</section>
		{/if}

		{#if conflict && draft}
			<div role="alert" class="bg-destructive/10 border-transparent space-y-3 rounded-lg border px-3 py-3 text-sm" data-testid="invoice-conflict">
				<p class="text-destructive font-medium">{tx('invoice.conflict.title')}</p>
				<p>{tx(conflict === 'final' ? 'invoice.conflict.finalText' : 'invoice.conflict.text')}</p>
				<div class="flex flex-wrap gap-2">
					{#if conflict === 'changed'}
						<Button type="button" class="h-auto max-w-full shrink py-2 text-left whitespace-normal" onclick={reapply} data-testid="invoice-conflict-apply">{tx('invoice.conflict.apply')}</Button>
					{/if}
					<Button href={`/invoice/${draft.id}`} target="_blank" rel="noopener" variant={conflict === 'final' ? 'default' : 'outline'} data-testid="invoice-conflict-view">{tx('invoice.conflict.view')}</Button>
					<Button type="button" variant="outline" class="h-auto max-w-full shrink py-2 text-left whitespace-normal" onclick={() => onreload?.()} data-testid="invoice-conflict-reload">{tx(conflict === 'final' ? 'invoice.conflict.reloadFinal' : 'invoice.conflict.reload')}</Button>
				</div>
			</div>
		{/if}

		{#if showTotals}
			<!-- phone: the totals sit below all lines, this bar keeps the effect of typing on screen (the section above announces it) -->
			<p class="bg-background sticky bottom-14 z-10 border-t py-2 text-sm tabular-nums sm:hidden" aria-hidden="true" data-testid="invoice-mobile-totals">
				{#if pending === null}
					{tx('invoice.preview.barIncomplete')}
				{:else if previewError}
					{tx('invoice.preview.failed')}
				{:else if calculating || !preview}
					{tx('invoice.preview.calculating')}
				{:else}
					{tx('invoice.preview.bar', { net: formatMoney(preview.net_total, preview.currency, i18n.locale), tax: formatMoney(preview.tax_total, preview.currency, i18n.locale) })}
					<strong class="block text-base">{tx('invoice.preview.barGross', { gross: formatMoney(preview.gross_total, preview.currency, i18n.locale) })}</strong>
				{/if}
			</p>
		{/if}

		<div class="flex flex-wrap gap-2">
			{#if !conflict}
				{#if finalizes}
					<Button working={busy && finalizing} failed={!!error} type="submit" data-finalize disabled={busy} data-testid="invoice-save-finalize">{tx('invoice.detail.finalize')}</Button>
				{/if}
				<Button working={busy && !finalizing} failed={!!error} type="submit" variant={finalizes ? 'outline' : 'default'} disabled={busy} data-testid="invoice-save">
					{busy && !finalizing ? tx('invoice.form.saving') : tx(draft ? 'invoice.form.saveEdit' : 'invoice.form.save')}
				</Button>
			{/if}
			<Button href={draft ? `/invoice/${draft.id}` : '/invoice'} variant="outline">{tx('invoice.form.cancel')}</Button>
		</div>
		{#if finalizes && !conflict}<p class="text-muted-foreground text-sm">{tx('invoice.detail.finalizeHintInvoice')}</p>{/if}
	</form>
	<LeaveGuard {dirty} {leave} testid="invoice-leave" />
	<Sheet open={creating} title={tx('invoice.customers.new')} dirty={sheetDirty} busy={sheetBusy} testid="customer-sheet" onclose={() => (creating = false)}>
		<CustomerForm
			{tenant}
			sheet
			bind:dirty={sheetDirty}
			bind:busy={sheetBusy}
			onsaved={(saved) => {
				choose(saved);
				creating = false;
			}}
		/>
	</Sheet>
{/if}
