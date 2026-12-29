<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import Check from '@lucide/svelte/icons/check';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import Sheet from '#lib/components/app/Sheet.svelte';
	import { ApiError, contactApi, invoiceApi, invoiceMasterApi, type Contact, type InvoiceDocument, type InvoiceDocumentType, type InvoiceSettings } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { formatDate, formatDecimal, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { CONVERSIONS, orderStateKey, typeForKind } from './documents';
	import CustomerForm from './CustomerForm.svelte';
	import { lacksAddress, senderGaps, type SenderField } from './customers';
	import ForeignOrdersBlock from './ForeignOrdersBlock.svelte';
	import PdfBlock from './PdfBlock.svelte';
	import SenderForm from './SenderForm.svelte';
	import Totals from './Totals.svelte';

	let { tenant, id }: { tenant: string; id: string } = $props();

	let doc = $state<InvoiceDocument | null>(null);
	let types = $state<InvoiceDocumentType[]>([]);
	let contact = $state<Contact | null>(null);
	/** The customer of this draft was deleted or merged: it needs another one before it can be finalized. */
	let contactGone = $state(false);
	// a finished document carries the customer as it was then
	const contactName = $derived((doc?.recipient?.display_name as string | undefined) ?? contact?.display_name ?? '');
	let error = $state<string | null>(null);
	let busy = $state(false);
	// Finalizing needs the sender data. Who may read the settings sees it before the click; for everyone else the first failed
	// finalize says it. Either way the button stays locked, a second click would fail the same way (acceptance round 2, N6).
	let settings = $state<InvoiceSettings | null>(null);
	let missingSender = $state(false);

	/** Current sender data and customer; whatever may not be read or does not load stays unknown and finalize reports it. */
	async function check(d: InvoiceDocument) {
		await Promise.all([
			workspace.can('invoice.master.read') &&
				invoiceMasterApi.settings(tenant).then(
					(s) => {
						settings = s;
						missingSender = !s.configured;
					},
					() => {}
				),
			d.contact_id &&
				workspace.can('contact.contact.read') &&
				contactApi.get(tenant, d.contact_id).then(
					(c) => {
						contact = c;
						contactGone = !!c.merged_into;
					},
					(e) => {
						contactGone = e instanceof ApiError && e.status === 404;
					}
				)
		]);
	}

	async function load() {
		try {
			const [d, t] = await Promise.all([invoiceApi.get(tenant, id), invoiceApi.types(tenant)]);
			doc = d;
			types = t.items;
			error = null;
			if (d.status === 'draft' || !d.recipient) void check(d);
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();

	const stateKey = $derived(doc ? orderStateKey(doc) : null);
	const targets = $derived(doc && doc.status === 'final' ? (CONVERSIONS[doc.kind] ?? []) : []);

	// ---- what a complete invoice still lacks: asked before finalizing, never blocking ----
	type Gap = 'tax' | 'address' | 'customer';
	/** The rows of the question; they stay while it is open and get a tick once filled in. */
	let asked = $state<Gap[]>([]);
	let asking = $state(false);
	const gapsNow = $derived<Gap[]>([...(settings?.configured ? [...senderGaps(settings)].reverse() : []), ...(contact && !contactGone && lacksAddress(contact) ? (['customer'] as const) : [])]);
	const allDone = $derived(asked.every((g) => !gapsNow.includes(g)));

	async function requestFinalize() {
		if (doc!.kind !== 'invoice') return finalize();
		busy = true;
		await check(doc!);
		busy = false;
		if (missingSender || contactGone) return;
		asked = gapsNow;
		if (asked.length > 0) asking = true;
		else await finalize();
	}

	async function finalize() {
		busy = true;
		error = null;
		missingSender = false;
		try {
			doc = await invoiceApi.finalize(tenant, id);
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'settings')) missingSender = true;
			else if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'contact_id' && f.code === 'not_found')) contactGone = true;
			else error = errorMessage(e);
		} finally {
			busy = false;
			asking = false;
		}
	}

	/** Sheet over the document with the same form as on the page. */
	let sheet = $state<{ form: 'sender'; focus: SenderField } | { form: 'customer' } | null>(null);
	let sheetDirty = $state(false);
	let sheetBusy = $state(false);
	const mayEnter = (gap: Gap) => workspace.can(gap === 'customer' ? 'contact.contact.update' : 'invoice.master.manage');
	function enter(gap: Gap) {
		sheetDirty = false;
		sheet = gap === 'customer' ? { form: 'customer' } : { form: 'sender', focus: gap === 'tax' ? 'tax_number' : 'street' };
	}
	async function enterSender() {
		if (!settings) await check(doc!);
		sheetDirty = false;
		if (settings) sheet = { form: 'sender', focus: 'sender_name' };
		else error = `${tx('invoice.sender.loadError')} ${tx('invoice.retryText')}`;
	}

	async function convert(kind: (typeof targets)[number]) {
		const type = typeForKind(types, kind);
		if (!type) {
			error = tx('invoice.detail.noType', { kind: tx(`invoice.kind.${kind}`) });
			return;
		}
		busy = true;
		error = null;
		try {
			const created = await invoiceApi.convert(tenant, id, type.id);
			await goto(`/invoice/${created.id}`);
		} catch (e) {
			error = errorMessage(e);
			busy = false;
		}
	}
</script>

<ErrorBanner message={error} />
{#if missingSender}
	<div role="alert" class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-missing-sender">
		<p>{tx(workspace.can('invoice.master.manage') ? 'invoice.detail.missingSender' : 'invoice.detail.missingSenderAsk')}</p>
		{#if workspace.can('invoice.master.manage')}
			<Button type="button" class="bg-warning-foreground text-warning hover:bg-warning-foreground/90 max-sm:w-full" onclick={enterSender} data-testid="invoice-enter-sender">{tx('invoice.detail.enterSender')}</Button>
		{/if}
	</div>
{/if}
{#if contactGone && doc?.status === 'draft'}
	<div role="alert" class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-customer-gone">
		<p>{tx('invoice.customers.gone')}</p>
		{#if workspace.can('invoice.document.update')}<Button href={`/invoice/${id}/edit`} class="bg-warning-foreground text-warning hover:bg-warning-foreground/90 max-sm:w-full">{tx('invoice.detail.chooseOther')}</Button>{/if}
	</div>
{/if}

{#if doc}
	<PageHeader title={`${tx(`invoice.kind.${doc.kind}`)} ${doc.number ?? ''}`.trim()} testid="invoice-detail-title">
		{#snippet actions()}
			<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		{/snippet}
	</PageHeader>

	<div class="mb-4 flex flex-wrap items-center gap-2 text-sm" data-testid="invoice-detail-meta">
		<span class="bg-secondary text-secondary-foreground rounded-md px-1.5 py-0.5 text-xs font-medium" data-testid="invoice-detail-status">
			{stateKey ? tx(stateKey) : tx(`invoice.status.${doc.status}`)}
		</span>
		{#if doc.order_origin}<span class="text-muted-foreground" data-testid="invoice-origin">{tx(`invoice.order.origin.${doc.order_origin}`)}</span>{/if}
		<span class="text-muted-foreground">{tx('invoice.col.date')}: {formatDate(doc.issue_date, i18n.locale)}</span>
		{#if doc.delivery_date}<span class="text-muted-foreground">{tx('invoice.detail.deliveryDate')}: {formatDate(doc.delivery_date, i18n.locale)}</span>{/if}
		{#if contactName}<span class="text-muted-foreground">{tx('invoice.detail.customer')}: {contactName}</span>{/if}
	</div>

	{#if doc.status === 'draft' && (page.state as { invoiceSaved?: boolean }).invoiceSaved}
		<p role="status" class="mb-3 text-sm font-medium" data-testid="invoice-saved">{tx('invoice.detail.saved')}</p>
	{/if}
	<div class="overflow-x-auto rounded-lg border">
		<table class="w-full text-xs sm:text-sm" data-testid="invoice-detail-lines">
			<caption class="sr-only">{tx('invoice.detail.lines')}</caption>
			<thead class="bg-muted/50 text-left">
				<tr>
					<th scope="col" class="px-2 py-2 font-medium sm:px-3">{tx('invoice.form.line.description')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.quantity')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.unitPrice')}</th>
					<th scope="col" class="px-2 py-2 text-right font-medium whitespace-nowrap sm:px-3">{tx('invoice.form.line.taxRate')}</th>
				</tr>
			</thead>
			<tbody>
				{#each doc.lines ?? [] as line (line.id)}
					<tr class="border-t">
						<td class="px-2 py-2 sm:px-3">{line.description}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.quantity, i18n.locale)}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatMoney(line.unit_price, doc.currency, i18n.locale)}</td>
						<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.tax_rate, i18n.locale)}</td>
					</tr>
				{/each}
			</tbody>
		</table>
	</div>
	<div class="mt-3">
		<Totals totals={doc} currency={doc.currency} testid="invoice-detail-totals" />
	</div>

	<div class="mt-6 flex flex-wrap items-center gap-2">
		{#if doc.status === 'draft' && workspace.can('invoice.document.update')}
			<Button href={`/invoice/${doc.id}/edit`} variant="outline" data-testid="invoice-edit">{tx('invoice.detail.edit')}</Button>
		{/if}
		{#if doc.status === 'draft' && workspace.can('invoice.document.finalize')}
			<Button working={busy} failed={!!error || missingSender || contactGone || asking} type="button" disabled={busy || missingSender || contactGone} onclick={requestFinalize} data-testid="invoice-finalize">{tx('invoice.detail.finalize')}</Button>
			<span class="text-muted-foreground text-sm">{tx('invoice.detail.finalizeHint')}</span>
		{/if}
		{#if targets.length > 0 && workspace.can('invoice.document.create')}
			<span class="text-sm font-medium">{tx('invoice.detail.convert')}:</span>
			{#each targets as target (target)}
				<Button type="button" variant="outline" disabled={busy} onclick={() => void convert(target)} data-testid={`invoice-convert-${target}`}>
					{tx(`invoice.detail.convertTo.${target}`)}
				</Button>
			{/each}
		{/if}
	</div>
	{#if doc.status === 'final'}
		<PdfBlock {tenant} id={doc.id} />
	{/if}
	{#if doc.kind === 'order_confirmation' && doc.status === 'final'}
		<ForeignOrdersBlock {tenant} documentId={doc.id} />
	{/if}
{:else if !error}
	<p class="text-muted-foreground text-sm">{tx('common.loading')}</p>
{/if}

<ConfirmDialog
	open={asking}
	title={tx(allDone ? 'invoice.gaps.titleDone' : 'invoice.gaps.title')}
	confirmLabel={tx(allDone ? 'invoice.detail.finalize' : 'invoice.gaps.anyway')}
	emphasis={allDone ? 'confirm' : 'none'}
	busy={busy && asking}
	testid="invoice-gaps"
	onconfirm={finalize}
	oncancel={() => (asking = false)}
>
	<ul class="divide-y border-y">
		{#each asked as gap (gap)}
			<li class="flex min-h-14 items-center justify-between gap-3 py-2" data-testid={`invoice-gap-${gap}`}>
				<span class="min-w-0 break-words">{tx(`invoice.gaps.${gap}`, { name: contactName })}</span>
				{#if !gapsNow.includes(gap)}
					<span class="inline-flex shrink-0 items-center gap-1 font-medium" data-testid="invoice-gap-done"><Check class="size-4" aria-hidden="true" />{tx('invoice.gaps.done')}</span>
				{:else if mayEnter(gap)}
					<Button type="button" disabled={busy} onclick={() => enter(gap)}>{tx('invoice.gaps.enter')}</Button>
				{/if}
			</li>
		{/each}
	</ul>
	<p>{tx('invoice.gaps.text')}</p>
</ConfirmDialog>
<Sheet
	open={sheet !== null}
	title={sheet?.form === 'customer' ? contactName : tx('invoice.sender.title')}
	dirty={sheetDirty}
	busy={sheetBusy}
	testid={sheet?.form === 'customer' ? 'customer-sheet' : 'sender-sheet'}
	onclose={() => (sheet = null)}
>
	{#if sheet?.form === 'sender' && settings}
		<SenderForm
			{tenant}
			{settings}
			sheet
			focus={sheet.focus}
			bind:dirty={sheetDirty}
			bind:busy={sheetBusy}
			onsaved={(saved) => {
				settings = saved;
				missingSender = false;
				sheet = null;
			}}
		/>
	{:else if sheet?.form === 'customer' && contact}
		<CustomerForm
			{tenant}
			{contact}
			sheet
			saveLabel={tx('invoice.customers.save')}
			bind:dirty={sheetDirty}
			bind:busy={sheetBusy}
			ongone={() => {
				contactGone = true;
				asking = false;
				sheet = null;
			}}
			onsaved={(saved) => {
				contact = saved;
				sheet = null;
			}}
		/>
	{/if}
</Sheet>
