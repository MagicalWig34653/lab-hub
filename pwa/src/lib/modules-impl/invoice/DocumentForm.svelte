<script lang="ts">
	import { goto } from '$app/navigation';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { contactApi, invoiceApi, type Contact, type InvoiceDocumentType } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { draftProblems, emptyLine, toInput, todayIso, typeForKind, type DraftForm, type DraftProblem, type EntryKind } from './documents';

	let { tenant, kind }: { tenant: string; kind: EntryKind } = $props();

	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	let contacts = $state<Contact[]>([]);
	let types = $state<InvoiceDocumentType[]>([]);
	let ready = $state(false);
	let error = $state<string | null>(null);
	let busy = $state(false);
	let submitted = $state(false);
	let form = $state<DraftForm>({ contactId: '', issueDate: todayIso(), deliveryDate: '', note: '', lines: [emptyLine()] });

	async function load() {
		try {
			const [c, t] = await Promise.all([contactApi.list(tenant, { limit: 200 }), invoiceApi.types(tenant)]);
			contacts = c.items;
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
	const documentType = $derived(kindTypes.find((t) => t.id === chosenTypeId) ?? typeForKind(types, kind));
	const problems = $derived(submitted ? draftProblems(form) : []);
	const fieldLabel = (field: string) => tx(`invoice.form.line.${field === 'unitPrice' ? 'unitPrice' : field}`);
	const describe = (p: DraftProblem): string =>
		typeof p === 'string' ? tx(`invoice.form.problem.${p}`) : tx('invoice.form.problem.line', { n: p.line + 1, field: fieldLabel(p.field) });
	const lineInvalid = (index: number, field: string) => problems.some((p) => typeof p !== 'string' && p.line === index && p.field === field);

	async function save(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		if (!documentType || draftProblems(form).length > 0) return;
		busy = true;
		error = null;
		try {
			const created = await invoiceApi.create(tenant, toInput(form, documentType.id));
			await goto(`/invoice/${created.id}`);
		} catch (e) {
			error = errorMessage(e);
			busy = false;
		}
	}
</script>

<PageHeader title={tx(kind === 'order_confirmation' ? 'invoice.form.titleOrder' : 'invoice.form.titleQuote')} lead={kind === 'order_confirmation' ? tx('invoice.new.hintOrder') : undefined} testid="invoice-form-title" />

<ErrorBanner message={error} />

{#if !ready}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{:else if !documentType}
	<div class="panel max-w-2xl space-y-3" data-testid="invoice-no-type">
		<p>{tx('invoice.form.noType')}</p>
		{#if workspace.can('invoice.master.manage')}
			<Button href="/invoice/masters" data-testid="invoice-setup-link">{tx('invoice.setup.link')}</Button>
		{:else}
			<p class="text-muted-foreground text-sm">{tx('invoice.masters.empty.readonly')}</p>
		{/if}
	</div>
{:else if contacts.length === 0 && !error}
	<!-- no customers: say what is missing and where it comes from instead of an empty choice (WP-F6m acceptance B2) -->
	<section class="panel max-w-2xl space-y-2" data-testid="invoice-no-contacts" aria-labelledby="invoice-no-contacts-title">
		<h2 id="invoice-no-contacts-title" class="panel-title">{tx('invoice.form.noContacts.title')}</h2>
		<p class="text-muted-foreground text-sm">{tx('invoice.form.noContacts.text')}</p>
	</section>
{:else}
	<form class="max-w-3xl space-y-5" onsubmit={save} novalidate data-testid="invoice-form" data-kind={kind}>
		{#if problems.length > 0}
			<div role="alert" class="border-destructive/50 text-destructive rounded-lg border px-3 py-2 text-sm" data-testid="invoice-problems">
				<p class="font-medium">{tx('invoice.form.problems')}</p>
				<ul class="list-disc pl-5">
					{#each problems as p, i (i)}<li>{describe(p)}</li>{/each}
				</ul>
			</div>
		{/if}
		<div class="grid gap-4 sm:grid-cols-3">
			{#if kindTypes.length > 1}
				<label class="block text-sm sm:col-span-3">
					<span class="mb-1 block">{tx('invoice.form.type')}</span>
					<select class={selectClass} value={documentType.id} onchange={(e) => (chosenTypeId = e.currentTarget.value)} data-testid="invoice-type">
						{#each kindTypes as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
					</select>
				</label>
			{/if}
			<label class="block text-sm sm:col-span-3">
				<span class="mb-1 block">{tx('invoice.form.contact')}</span>
				<select class={selectClass} bind:value={form.contactId} data-testid="invoice-contact" aria-invalid={problems.includes('contact')}>
					<option value="">{tx('invoice.form.contactChoose')}</option>
					{#each contacts as c (c.id)}<option value={c.id}>{c.display_name}</option>{/each}
				</select>
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.form.issueDate')}</span>
				<Input type="date" bind:value={form.issueDate} data-testid="invoice-issue-date" aria-invalid={problems.includes('issueDate')} />
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.form.deliveryDate')}</span>
				<Input type="date" bind:value={form.deliveryDate} data-testid="invoice-delivery-date" />
			</label>
		</div>

		<fieldset class="space-y-3">
			<legend class="mb-1 text-sm font-medium">{tx('invoice.form.lines')}</legend>
			{#each form.lines as line, index (index)}
				<div class="grid items-end gap-2 sm:grid-cols-[1fr_6rem_8rem_5rem_auto]" data-testid="invoice-line">
					<label class="block text-sm">
						<span class="mb-1 block">{tx('invoice.form.line.description')}</span>
						<Input bind:value={line.description} data-testid="invoice-line-description" aria-invalid={lineInvalid(index, 'description')} />
					</label>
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
					<Button
						type="button"
						variant="outline"
						disabled={form.lines.length === 1}
						aria-label={tx('invoice.form.line.remove', { n: index + 1 })}
						onclick={() => (form.lines = form.lines.filter((_, i) => i !== index))}
					>
						×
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

		<div class="flex flex-wrap gap-2">
			<Button type="submit" disabled={busy} data-testid="invoice-save">{busy ? tx('invoice.form.saving') : tx('invoice.form.save')}</Button>
			<Button href="/invoice" variant="outline">{tx('invoice.form.cancel')}</Button>
		</div>
	</form>
{/if}
