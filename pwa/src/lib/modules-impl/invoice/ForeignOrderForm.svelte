<script lang="ts">
	import { goto } from '$app/navigation';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import Skeleton from '#lib/components/app/Skeleton.svelte';
	import { contactApi, foreignOrderApi, invoiceApi, type Contact, type InvoiceDocument, type InvoiceForeignOrderInput } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { formatDate } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { normalizeCost } from './foreign-orders';

	/** New foreign order (WP-FA1) at a finalized customer order, with a supplier contact. */
	let { tenant, documentId = '' }: { tenant: string; documentId?: string } = $props();

	const selectClass = 'border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm';
	let orders = $state<InvoiceDocument[]>([]);
	let suppliers = $state<Contact[]>([]);
	let ready = $state(false);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	let busy = $state(false);
	let submitted = $state(false);
	// svelte-ignore state_referenced_locally
	let form = $state({ document: documentId, supplier: '', what: '', orderedOn: '', promisedOn: '', cost: '', note: '' });

	async function load() {
		try {
			const [o, s] = await Promise.all([invoiceApi.list(tenant, { kind: 'order_confirmation', status: 'final' }), contactApi.list(tenant, { role: 'supplier', limit: 200 })]);
			orders = o.items;
			suppliers = s.items;
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			ready = true;
		}
	}
	void load();

	const problems = $derived.by(() => {
		if (!submitted) return [] as string[];
		const out: string[] = [];
		if (!form.document) out.push('document');
		if (!form.supplier) out.push('supplier');
		if (!form.what.trim()) out.push('what');
		if (form.cost.trim() && normalizeCost(form.cost) === null) out.push('cost');
		return out;
	});

	async function save(event: SubmitEvent) {
		event.preventDefault();
		submitted = true;
		if (!form.document || !form.supplier || !form.what.trim() || (form.cost.trim() && normalizeCost(form.cost) === null)) return;
		busy = true;
		error = null;
		const input: InvoiceForeignOrderInput = { document_id: form.document, supplier_id: form.supplier, what: form.what.trim() };
		if (form.orderedOn) input.ordered_on = form.orderedOn;
		if (form.promisedOn) input.promised_on = form.promisedOn;
		if (form.cost.trim()) input.cost = normalizeCost(form.cost)!;
		if (form.note.trim()) input.note = form.note.trim();
		try {
			const created = await foreignOrderApi.create(tenant, input);
			await goto(`/invoice/foreign-orders/${created.id}`);
		} catch (e) {
			error = errorMessage(e);
			busy = false;
		}
	}
</script>

<PageHeader title={tx('invoice.fo.form.title')} testid="fo-form-title" />
<ErrorBanner message={loadError} onRetry={() => ((ready = false), load())} />
<ErrorBanner message={error} />

{#if !ready}
	<Skeleton />
{:else if loadError}
{:else if orders.length === 0}
	<p class="text-muted-foreground" data-testid="fo-no-order">
		{tx('invoice.fo.form.noOrder')}
		<a class="text-ui-accent-ink underline underline-offset-4" href="/invoice" data-touch data-testid="fo-no-order-link">{tx('invoice.fo.form.toDocuments')}</a>
	</p>
{:else if suppliers.length === 0}
	<p class="text-muted-foreground" data-testid="fo-no-supplier">{tx('invoice.fo.form.noSupplier')}</p>
{:else}
	<form class="max-w-2xl space-y-5" onsubmit={save} novalidate data-testid="fo-form">
		{#if problems.length > 0}
			<div role="alert" class="bg-destructive/10 border-transparent text-destructive rounded-lg border px-3 py-2 text-sm" data-testid="fo-problems">
				<p class="font-medium">{tx('invoice.fo.form.problems')}</p>
				<ul class="list-disc pl-5">
					{#each problems as p (p)}<li>{tx(`invoice.fo.form.problem.${p}`)}</li>{/each}
				</ul>
			</div>
		{/if}
		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.fo.form.order')}</span>
			<select class={selectClass} bind:value={form.document} data-testid="fo-order" aria-invalid={problems.includes('document')}>
				<option value="">{tx('invoice.fo.form.orderChoose')}</option>
				{#each orders as o (o.id)}<option value={o.id}>{o.number} · {formatDate(o.issue_date, i18n.locale)}</option>{/each}
			</select>
		</label>
		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.fo.supplier')}</span>
			<select class={selectClass} bind:value={form.supplier} data-testid="fo-supplier" aria-invalid={problems.includes('supplier')}>
				<option value="">{tx('invoice.fo.form.supplierChoose')}</option>
				{#each suppliers as s (s.id)}<option value={s.id}>{s.display_name}</option>{/each}
			</select>
		</label>
		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.fo.what')}</span>
			<Input bind:value={form.what} maxlength={1000} data-testid="fo-what" aria-invalid={problems.includes('what')} />
		</label>
		<div class="grid gap-4 sm:grid-cols-3">
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.fo.orderedOn')}</span>
				<Input type="date" bind:value={form.orderedOn} data-testid="fo-ordered-on" />
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.fo.promisedOn')}</span>
				<Input type="date" bind:value={form.promisedOn} data-testid="fo-promised-on" />
			</label>
			<label class="block text-sm">
				<span class="mb-1 block">{tx('invoice.fo.cost')}</span>
				<Input inputmode="decimal" bind:value={form.cost} data-testid="fo-cost" aria-invalid={problems.includes('cost')} />
			</label>
		</div>
		<label class="block text-sm">
			<span class="mb-1 block">{tx('invoice.fo.form.note')}</span>
			<Input bind:value={form.note} maxlength={2000} data-testid="fo-form-note" />
		</label>
		<div class="flex flex-wrap gap-2">
			<Button working={busy} failed={!!error} type="submit" disabled={busy} data-testid="fo-save">{busy ? tx('invoice.fo.form.saving') : tx('invoice.fo.form.save')}</Button>
			<Button href="/invoice/foreign-orders" variant="outline">{tx('invoice.form.cancel')}</Button>
		</div>
	</form>
{/if}
