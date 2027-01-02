<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { tick } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import Check from '@lucide/svelte/icons/check';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import Sheet from '#lib/components/app/Sheet.svelte';
	import { ApiError, contactApi, invoiceApi, invoiceMasterApi, type Contact, type InvoiceBalance, type InvoiceDocument, type InvoiceDocumentLink, type InvoiceDocumentType, type InvoiceSettings } from '#lib/api/client';
	import { isUnclear } from '#lib/api/create-once';
	import { Button } from '#lib/components/ui/button';
	import { formatDate, formatDecimal, formatMoney } from '#lib/format';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { CONVERSIONS, gapKeys, orderStateKey, serviceText, stateBadge, toCents, typeForKind, xrechnungSenderGaps } from './documents';
	import CustomerForm from './CustomerForm.svelte';
	import DocumentSkeleton from './DocumentSkeleton.svelte';
	import { lacksAddress, senderGaps, type SenderField } from './customers';
	import ForeignOrdersBlock from './ForeignOrdersBlock.svelte';
	import PaymentBlock from './PaymentBlock.svelte';
	import PdfBlock from './PdfBlock.svelte';
	import PdfPreview from './PdfPreview.svelte';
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
	/** What went wrong with a button at the end of the page: said right there, not at the top out of sight. */
	let failure = $state<string | null>(null);
	/** A button was used since the page opened: "saved" from before no longer describes the last step. */
	let acted = $state(false);
	let failureBox = $state<HTMLElement | null>(null);
	let warnings = $state<HTMLElement | null>(null);
	/** Not finalized because the draft was changed elsewhere; the page shows the new version since. */
	let changed = $state(false);
	async function showProblem() {
		await tick();
		(failure ? failureBox : warnings)?.scrollIntoView({ block: 'center' });
	}
	let busy = $state(false);

	// ---- delete a draft (card 4FFFA48B) ----
	let deleting = $state(false);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);
	async function remove() {
		deleteBusy = true;
		deleteError = null;
		try {
			await invoiceApi.removeDraft(tenant, id, doc!.rev).catch((e: unknown) => {
				// gone already: an earlier try whose answer got lost, or somebody else deleted it
				if (!(e instanceof ApiError && e.status === 404)) throw e;
			});
			await goto('/invoice', { state: { draftDeleted: true } });
		} catch (e) {
			if (e instanceof ApiError && (e.code === 'document_final_immutable' || e.code === 'precondition_failed')) {
				deleting = false;
				acted = true;
				await load();
				failure = tx(e.code === 'precondition_failed' ? 'invoice.delete.changed' : 'invoice.delete.final');
				await showProblem();
			} else deleteError = isUnclear(e) ? tx('invoice.delete.unclear') : errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}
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
			if ((d.kind === 'invoice' || d.kind === 'credit_note') && d.status === 'final') void loadBalance();
			if ((d.kind === 'invoice' && d.status === 'final') || d.kind === 'credit_note') void loadLinks();
			// "finalize" in the form of a new invoice stored it first and goes on here with that revision; once only, also after going back
			const stored = (page.state as { finalize?: number }).finalize;
			if (stored) {
				replaceState('', {});
				if (d.status === 'draft' && d.rev !== stored) changed = true;
				else if (d.status === 'draft' && workspace.can('invoice.document.finalize')) void requestFinalize();
			}
		} catch (e) {
			error = errorMessage(e);
		}
	}
	void load();

	// ---- money of a final invoice or credit note, and the credit notes around an invoice ----
	let balance = $state<InvoiceBalance | null>(null);
	let balanceError = $state(false);
	async function loadBalance() {
		if (!workspace.can('invoice.payment.read')) return;
		balanceError = false;
		try {
			balance = await invoiceApi.balance(tenant, id);
		} catch {
			balanceError = true;
		}
	}
	let links = $state<InvoiceDocumentLink[]>([]);
	async function loadLinks() {
		try {
			links = (await invoiceApi.links(tenant, id)).items.filter((l) => l.kind === 'credit_note');
		} catch {
			// without the links the page only lacks the reference to the other document
		}
	}
	const final = $derived(doc?.status === 'final');
	/** Invoice and credit note: with payments, files and an e-invoice. */
	const billing = $derived(doc?.kind === 'invoice' || doc?.kind === 'credit_note');
	/** The law wants the date of supply on an invoice; without it finalizing would fail. */
	const missingService = $derived(doc?.kind === 'invoice' && doc.status === 'draft' && !doc.delivery_date);
	/** A preview of the PDF was asked for. */
	let previewing = $state(false);
	const isCredit = $derived(doc?.kind === 'credit_note');
	const creditedInvoice = $derived(isCredit ? links.find((l) => l.direction === 'incoming')?.document : undefined);
	const creditDraft = $derived(isCredit ? undefined : links.find((l) => l.direction === 'outgoing' && l.document.status === 'draft')?.document);
	const mayCredit = $derived(doc?.kind === 'invoice' && final && workspace.can('invoice.document.create') && !(balance && toCents(balance.credited) >= toCents(balance.gross_total)));
	const creditLead = $derived(
		isCredit && !final && creditedInvoice?.number
			? contactName
				? tx('invoice.credit.lead', { number: creditedInvoice.number, name: contactName })
				: tx('invoice.credit.leadShort', { number: creditedInvoice.number })
			: undefined
	);

	/** An invoice is open, paid, credited …; a credit note is only finished. */
	const payState = $derived(final && doc?.kind === 'invoice' ? balance?.payment_state : null);
	/** What a question names: kind and number, customer, amount. */
	const whichText = $derived(
		doc ? [`${tx(`invoice.kind.${doc.kind}`)} ${doc.number ?? ''}`.trim(), contactName, formatMoney(doc.gross_total.replace('-', ''), doc.currency, i18n.locale)].filter(Boolean).join(', ') : ''
	);
	const stateKey = $derived(doc ? orderStateKey(doc) : null);
	const targets = $derived(doc && doc.status === 'final' ? (CONVERSIONS[doc.kind] ?? []) : []);
	/** What usually follows a finished document; that button stands out. */
	const nextStep = $derived(!workspace.can('invoice.document.create') ? null : doc?.kind === 'quote' ? 'order_confirmation' : targets.length > 0 ? 'invoice' : null);

	// ---- what a complete invoice still lacks: asked before finalizing, never blocking ----
	type Gap = 'tax' | 'address' | 'customer' | 'xsender' | 'xcustomer';
	/** The rows of the question with their text; they stay while it is open and get a tick once filled in. */
	let asked = $state<{ gap: Gap; text: string }[]>([]);
	let asking = $state(false);
	let eInvoiceProblem = $state<ApiError | null>(null);
	const vatIssue = $derived(eInvoiceProblem?.fieldErrors.find((issue) => issue.field === 'sender.vat_id'));
	const otherEInvoiceReasons = $derived([...new Set((eInvoiceProblem?.fieldErrors ?? [])
		.filter((issue) => issue.field !== 'sender.vat_id')
		.map(({ field, code }) => code === 'tax_category_undecided' || code === 'small_business_with_tax'
			? tx(`invoice.gaps.eInvoice.${code}`)
			: tx('invoice.gaps.eInvoice.checkField', { field: tx(gapKeys([field])[0]) })))]);
	const mayEditVAT = $derived(workspace.can('invoice.master.manage') && settings !== null);
	const eInvoiceRequired = $derived(eInvoiceProblem?.code === 'xml_unavailable');
	// a reference of the customer says that an XRechnung is wanted; what it needs beyond a complete invoice
	const wantsXrechnung = $derived(!!doc?.buyer_reference);
	const xSender = $derived(wantsXrechnung && settings?.configured ? xrechnungSenderGaps(settings) : []);
	const xCustomer = $derived(wantsXrechnung && contact && !contactGone && !contact.emails?.[0]?.email ? (['email'] as const) : []);
	const gapsNow = $derived<Gap[]>([
		...(settings?.configured ? [...senderGaps(settings)].reverse() : []),
		...(contact && !contactGone && lacksAddress(contact) ? (['customer'] as const) : []),
		...(xSender.length > 0 ? (['xsender'] as const) : []),
		...(xCustomer.length > 0 ? (['xcustomer'] as const) : [])
	]);
	const allDone = $derived(asked.every((g) => !gapsNow.includes(g.gap)));
	const gapText = (gap: Gap) => {
		const fields = (gap === 'xsender' ? xSender : xCustomer).map((f) => tx(`invoice.gapname.${f}`)).join(', ');
		return tx(`invoice.gaps.${gap}`, { name: contactName, fields });
	};

	async function requestFinalize() {
		eInvoiceProblem = null;
		failure = null;
		changed = false;
		acted = true;
		if (doc!.kind !== 'invoice') return finalize();
		busy = true;
		await check(doc!);
		busy = false;
		if (missingSender || contactGone || missingService) return showProblem();
		asked = gapsNow.map((gap) => ({ gap, text: gapText(gap) }));
		if (asked.length > 0) asking = true;
		else await finalize();
	}

	async function finalize() {
		busy = true;
		failure = null;
		missingSender = false;
		let showEInvoiceProblem = false;
		try {
			doc = await invoiceApi.finalize(tenant, id, doc!.rev, eInvoiceProblem?.code === 'finalization_confirmation_required').catch(finalizedAnyway);
			if (billing) void loadBalance();
		} catch (e) {
			if (e instanceof ApiError && e.status === 412) await showNewVersion(e);
			else if (e instanceof ApiError && (e.code === 'finalization_confirmation_required' || e.code === 'xml_unavailable')) {
				eInvoiceProblem = e;
				showEInvoiceProblem = true;
			} else if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'settings')) missingSender = true;
			else if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'contact_id' && f.code === 'not_found')) contactGone = true;
			else if (e instanceof ApiError && e.fieldErrors.some((f) => f.code === 'credit_exceeds_invoice')) failure = tx('invoice.credit.exceeds');
			else if (e instanceof ApiError && e.fieldErrors.some((f) => f.code === 'credit_must_be_negative')) failure = tx('invoice.credit.negative');
			else failure = isUnclear(e) ? tx('invoice.detail.finalizeUnclear') : errorMessage(e);
		} finally {
			busy = false;
			asking = showEInvoiceProblem;
		}
		if (failure || missingSender || contactGone || changed) await showProblem();
	}
	/** The draft changed since it was read: show what is stored now, finalizing it takes another click. */
	async function showNewVersion(e: ApiError) {
		const now = await invoiceApi.get(tenant, id).catch(() => null);
		if (!now) {
			failure = errorMessage(e);
			return;
		}
		if (now.contact_id !== doc!.contact_id) contact = null;
		contactGone = false;
		previewing = false;
		doc = now;
		changed = now.status === 'draft';
		if (changed) await check(now);
		else if (now.kind === 'invoice') void loadBalance();
	}
	/** Without an answer, or refused because it is finalized already: look at the document itself before calling it a failure. */
	async function finalizedAnyway(e: unknown): Promise<InvoiceDocument> {
		if (isUnclear(e) || (e instanceof ApiError && e.code === 'document_final_immutable')) {
			const now = await invoiceApi.get(tenant, id).catch(() => null);
			if (now?.status === 'final') return now;
		}
		throw e;
	}

	/** Sheet over the document with the same form as on the page. */
	let sheet = $state<{ form: 'sender'; focus: SenderField } | { form: 'customer' } | null>(null);
	let sheetDirty = $state(false);
	let sheetBusy = $state(false);
	function openSender(focus: SenderField) {
		sheetDirty = false;
		sheet = { form: 'sender', focus };
	}
	const mayEnter = (gap: Gap) => workspace.can(gap === 'customer' || gap === 'xcustomer' ? 'contact.contact.update' : 'invoice.master.manage');
	function enter(gap: Gap) {
		sheetDirty = false;
		sheet = gap === 'customer' || gap === 'xcustomer' ? { form: 'customer' } : { form: 'sender', focus: gap === 'xsender' ? xSender[0] : gap === 'tax' ? 'tax_number' : 'street' };
	}
	async function enterSender() {
		if (!settings) await check(doc!);
		if (settings) openSender('sender_name');
		else error = `${tx('invoice.sender.loadError')} ${tx('invoice.retryText')}`;
	}

	/** The question before a credit note; it names the invoice, and cancelling creates nothing (card 4FFFA48B). */
	let crediting = $state(false);
	/** One key per kind of new draft: trying again after a lost answer opens the draft that was made then. */
	const convertKeys: Record<string, string> = {};
	async function convert(kind: (typeof targets)[number] | 'credit_note') {
		const type = typeForKind(types, kind);
		if (!type) {
			failure = tx('invoice.detail.noType', { kind: tx(`invoice.kind.${kind}`) });
			return showProblem();
		}
		busy = true;
		failure = null;
		const key = (convertKeys[kind] ??= crypto.randomUUID());
		try {
			const created = await (kind === 'credit_note' ? invoiceApi.creditNote(tenant, id, type.id, key) : invoiceApi.convert(tenant, id, type.id, key));
			await goto(`/invoice/${created.id}`);
		} catch (e) {
			if (!isUnclear(e)) delete convertKeys[kind];
			failure = isUnclear(e) ? tx('invoice.detail.convertUnclear') : errorMessage(e);
			busy = false;
			await showProblem();
		}
	}
</script>

<ErrorBanner message={error} onRetry={doc ? undefined : load} />
<div bind:this={warnings}>
{#if changed && doc?.status === 'draft'}
	<div role="alert" class="mb-4 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-changed">
		<p class="font-medium">{tx('invoice.detail.changedTitle')}</p>
		<p>{tx('invoice.detail.changedText')}</p>
	</div>
{/if}
{#if missingSender}
	<div role="alert" class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-missing-sender">
		<p>{tx(workspace.can('invoice.master.manage') ? 'invoice.detail.missingSender' : 'invoice.detail.missingSenderAsk')}</p>
		{#if workspace.can('invoice.master.manage')}
			<Button type="button" class="bg-warning-foreground text-warning hover:bg-warning-foreground/90 max-sm:w-full" onclick={enterSender} data-testid="invoice-enter-sender">{tx('invoice.detail.enterSender')}</Button>
		{/if}
	</div>
{/if}
{#if missingService}
	<div role="status" class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-missing-service">
		<p>{tx('invoice.detail.missingService')}</p>
		{#if workspace.can('invoice.document.update')}<Button href={`/invoice/${id}/edit`} class="bg-warning-foreground text-warning hover:bg-warning-foreground/90 max-sm:w-full" data-testid="invoice-enter-service">{tx('invoice.detail.enterService')}</Button>{/if}
	</div>
{/if}
{#if contactGone && doc?.status === 'draft'}
	<div role="alert" class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg bg-warning px-3 py-3 text-sm text-warning-foreground" data-testid="invoice-customer-gone">
		<p>{tx('invoice.customers.gone')}</p>
		{#if workspace.can('invoice.document.update')}<Button href={`/invoice/${id}/edit`} class="bg-warning-foreground text-warning hover:bg-warning-foreground/90 max-sm:w-full">{tx('invoice.detail.chooseOther')}</Button>{/if}
	</div>
{/if}
</div>

{#snippet positions(doc: InvoiceDocument)}
	{#if doc.header_text}<p class="mb-3 max-w-3xl text-sm break-words whitespace-pre-line" data-testid="invoice-detail-header-text">{doc.header_text}</p>{/if}
	<div class="overflow-x-auto rounded-lg border">
		<table class="w-full text-xs sm:text-sm" data-testid="invoice-detail-lines">
			<caption class="sr-only">{tx('invoice.detail.lines')}</caption>
			<thead class="bg-muted/50 text-left">
				<tr>
					<th scope="col" class="px-2 py-2 align-bottom font-medium sm:px-3">{tx('invoice.form.line.description')}</th>
					<th scope="col" class="px-2 py-2 text-right align-bottom font-medium sm:px-3">{tx('invoice.form.line.quantity')}</th>
					<th scope="col" class="px-2 py-2 text-right align-bottom font-medium sm:px-3">{tx('invoice.form.line.unitPrice')}</th>
					<th scope="col" class="px-2 py-2 text-right align-bottom font-medium sm:px-3">{tx('invoice.form.line.taxRate')}</th>
				</tr>
			</thead>
			<tbody>
				{#each doc.lines ?? [] as line (line.id)}
					{#if line.kind === 'heading'}
						<tr class="bg-muted/30 border-t"><th scope="colgroup" colspan="4" class="px-2 py-2 text-left font-semibold break-words sm:px-3">{line.description}</th></tr>
					{:else if line.kind === 'text'}
						<tr class="border-t"><td colspan="4" class="px-2 py-2 break-words whitespace-pre-line sm:px-3">{line.description}</td></tr>
					{:else}
						{@const [first, ...more] = line.description.split('\n')}
						<tr class="border-t align-top">
							<td class="px-2 py-2 break-words sm:px-3">
								{#if more.length > 0}<strong class="font-semibold">{first}</strong><span class="text-muted-foreground block whitespace-pre-line">{more.join('\n')}</span>{:else}{first}{/if}
							</td>
							<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.quantity, i18n.locale)}{line.unit ? `\u00a0${line.unit}` : ''}</td>
							<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatMoney(line.unit_price, doc.currency, i18n.locale)}</td>
							<td class="px-2 py-2 text-right tabular-nums whitespace-nowrap sm:px-3">{formatDecimal(line.tax_rate, i18n.locale)}</td>
						</tr>
					{/if}
				{/each}
			</tbody>
		</table>
	</div>
	<div class="mt-3">
		<Totals totals={doc} currency={doc.currency} testid="invoice-detail-totals" />
	</div>
	{#if doc.footer_text}<p class="mt-3 max-w-3xl text-sm break-words whitespace-pre-line" data-testid="invoice-detail-footer-text">{doc.footer_text}</p>{/if}
{/snippet}

<!-- the document a question is about: kind, customer and amount -->
{#snippet which()}
	<p class="font-semibold break-words" data-testid="invoice-which">{whichText}</p>
{/snippet}

{#if doc}
	<PageHeader title={`${tx(`invoice.kind.${doc.kind}`)} ${doc.number ?? ''}`.trim()} lead={creditLead} testid="invoice-detail-title">
		{#snippet actions()}
			<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		{/snippet}
	</PageHeader>

	<div class="mb-4 flex flex-wrap items-center gap-2 text-sm" data-testid="invoice-detail-meta">
		<span class="rounded-md px-1.5 py-0.5 text-xs font-medium {stateBadge(payState)}" data-testid="invoice-detail-status">
			{stateKey ? tx(stateKey) : payState ? tx(`invoice.pay.status.${payState}`) : tx(`invoice.status.${doc.status}`)}
		</span>
		{#if doc.order_origin}<span class="text-muted-foreground" data-testid="invoice-origin">{tx(`invoice.order.origin.${doc.order_origin}`)}</span>{/if}
		{#if doc.kind === 'invoice' && doc.due_date}<span class="text-muted-foreground" data-testid="invoice-detail-due">{tx('invoice.detail.dueDate', { date: formatDate(doc.due_date, i18n.locale) })}</span>{/if}
		<span class="text-muted-foreground">{tx('invoice.col.date')}: {formatDate(doc.issue_date, i18n.locale)}</span>
		{#if doc.delivery_date}<span class="text-muted-foreground">{tx(billing ? 'invoice.detail.serviceDate' : 'invoice.detail.deliveryDate')}: {serviceText(doc.delivery_date, doc.delivery_period, i18n.locale)}</span>{/if}
		{#if contactName}<span class="text-muted-foreground">{tx('invoice.detail.customer')}: {contactName}</span>{/if}
		{#if isCredit && final && creditedInvoice}
			<a class="text-ui-accent-ink underline-offset-2 hover:underline" href={`/invoice/${creditedInvoice.id}`} data-testid="invoice-credited">{tx('invoice.credit.to', { number: creditedInvoice.number ?? '' })}</a>
		{/if}
	</div>

	{#if doc.status === 'draft' && !acted && (page.state as { invoiceSaved?: boolean }).invoiceSaved}
		<p role="status" class="mb-3 text-sm font-medium" data-testid="invoice-saved">{tx('invoice.detail.saved')}</p>
	{/if}
	{#if final && billing && balance}
		<div class="mb-5"><PaymentBlock {tenant} bind:balance refund={isCredit} /></div>
	{:else if balanceError}
		<div class="panel mb-5 flex flex-wrap items-center justify-between gap-3" data-testid="invoice-pay-error">
			<p role="alert" class="text-sm">{tx('invoice.pay.loadError')}</p>
			<Button type="button" variant="outline" onclick={() => void loadBalance()}>{tx('common.retry')}</Button>
		</div>
	{/if}
	{#if final && billing}
		<div class="mb-5"><PdfBlock {tenant} id={doc.id} eInvoice /></div>
	{/if}
	{@render positions(doc)}

	{#if isCredit && !final}
		<p class="mt-6 max-w-2xl text-sm" data-testid="invoice-credit-hint">{tx('invoice.credit.hint')}</p>
	{/if}
	<div class="mt-6 max-w-3xl" bind:this={failureBox}><ErrorBanner message={crediting ? null : failure} /></div>
	<div class="mt-6 flex flex-wrap items-center gap-2">
		{#if doc.status === 'draft' && workspace.can('invoice.document.update')}
			<Button href={`/invoice/${doc.id}/edit`} variant="outline" data-testid="invoice-edit">{tx(isCredit ? 'invoice.credit.edit' : 'invoice.detail.edit')}</Button>
			<!-- the preview prints the sender data, without them the server refuses it -->
			{#if !previewing && !missingSender}<Button type="button" variant="outline" onclick={() => (previewing = true)} data-testid="draft-preview-make">{tx('invoice.detail.preview')}</Button>{/if}
		{/if}
		{#if doc.status === 'draft' && workspace.can('invoice.document.finalize')}
			<Button working={busy} failed={!!failure || missingSender || contactGone || changed || asking} type="button" disabled={busy || missingSender || contactGone || missingService} onclick={requestFinalize} data-testid="invoice-finalize">{tx(isCredit ? 'invoice.credit.finalize' : 'invoice.detail.finalize')}</Button>
			<span class="text-muted-foreground text-sm">{tx(isCredit ? 'invoice.credit.finalizeHint' : doc.kind === 'invoice' ? 'invoice.detail.finalizeHintInvoice' : 'invoice.detail.finalizeHint')}</span>
		{:else if doc.status === 'draft'}
			<span class="text-muted-foreground text-sm" data-testid="invoice-finalize-who">{tx('invoice.finalizeWho')}</span>
		{/if}
		{#if targets.length > 0 && workspace.can('invoice.document.create')}
			<span class="text-sm font-medium">{tx('invoice.detail.convert')}:</span>
			{#each targets as target (target)}
				<Button type="button" variant={target === nextStep ? 'default' : 'outline'} disabled={busy} onclick={() => void convert(target)} data-testid={`invoice-convert-${target}`}>
					{tx(`invoice.detail.convertTo.${target}`)}
				</Button>
			{/each}
		{/if}
		{#if mayCredit}
			{#if creditDraft}
				<Button href={`/invoice/${creditDraft.id}`} variant="outline" data-testid="invoice-credit-draft">{tx('invoice.credit.openDraft')}</Button>
			{:else}
				<Button type="button" variant="outline" disabled={busy} onclick={() => {
						failure = null;
						crediting = true;
					}} data-testid="invoice-credit">{tx('invoice.credit.create')}</Button>
			{/if}
		{/if}
		{#if doc.status === 'draft' && workspace.can('invoice.document.update')}
			<Button
				type="button"
				variant="outline"
				class="text-destructive sm:ml-auto"
				disabled={busy}
				onclick={() => {
					deleteError = null;
					deleting = true;
				}}
				data-testid="invoice-delete">{tx('invoice.delete.button')}</Button
			>
		{/if}
	</div>
	{#if previewing && !final}
		<div class="mt-6 max-w-3xl">
			<PdfPreview {tenant} ask={() => invoiceApi.preview(tenant, id)} text={tx('invoice.detail.previewText')} frame={tx('invoice.detail.previewFrame')} testid="draft-preview" />
		</div>
	{/if}
	{#if final && !billing}
		<PdfBlock {tenant} id={doc.id} quiet={!!nextStep} />
	{/if}
	{#if doc.kind === 'order_confirmation' && doc.status === 'final'}
		<ForeignOrdersBlock {tenant} documentId={doc.id} />
	{/if}
{:else}
	<PageHeader title={tx('invoice.detail.loadTitle')} testid="invoice-detail-title">
		{#snippet actions()}
			<Button href="/invoice" variant="outline">{tx('invoice.detail.back')}</Button>
		{/snippet}
	</PageHeader>
	{#if !error}<DocumentSkeleton shape="page" testid="invoice-detail-loading" />{/if}
{/if}

<ConfirmDialog
	open={asking}
	title={tx(eInvoiceProblem ? (eInvoiceRequired ? 'invoice.gaps.eInvoice.required' : 'invoice.gaps.eInvoice.title') : allDone ? 'invoice.gaps.titleDone' : 'invoice.gaps.title')}
	confirmLabel={tx(!eInvoiceRequired && (eInvoiceProblem || !allDone) ? 'invoice.gaps.anyway' : 'invoice.detail.finalize')}
	emphasis={eInvoiceProblem ? 'cancel' : allDone ? 'confirm' : 'none'}
	disabled={eInvoiceRequired}
	busy={busy && asking}
	testid="invoice-gaps"
	onconfirm={finalize}
	oncancel={() => (asking = false)}
>
	{#if eInvoiceProblem}
		<p>{tx(eInvoiceRequired ? 'invoice.gaps.eInvoice.requiredText' : 'invoice.gaps.eInvoice.onlyPdf')}</p>
		{#if vatIssue}
			<div class="flex flex-wrap items-center justify-between gap-2 rounded-lg border p-3">
				<p>{tx(vatIssue.code === 'invalid' ? 'invoice.gaps.eInvoice.vatInvalid' : 'invoice.gaps.eInvoice.vatMissing')}</p>
				{#if mayEditVAT}
					<Button type="button" variant="outline" disabled={busy} onclick={() => openSender('vat_id')}>{tx('invoice.gaps.eInvoice.enterVAT')}</Button>
				{:else if workspace.can('invoice.master.manage')}
					<Button href="/invoice/sender" variant="outline">{tx('invoice.sender.title')}</Button>
				{:else}
					<p class="text-muted-foreground">{tx('invoice.gaps.eInvoice.askVAT')}</p>
				{/if}
			</div>
		{/if}
		{#if otherEInvoiceReasons.length}
			<ul class="list-disc space-y-1 pl-5">
				{#each otherEInvoiceReasons as reason (reason)}<li>{reason}</li>{/each}
			</ul>
		{/if}
	{:else}
		<ul class="divide-y border-y">
			{#each asked as { gap, text } (gap)}
				<li class="flex min-h-14 items-center justify-between gap-3 py-2" data-testid={`invoice-gap-${gap}`}>
					<span class="min-w-0 break-words">{text}</span>
					{#if !gapsNow.includes(gap)}
						<span class="inline-flex shrink-0 items-center gap-1 font-medium" data-testid="invoice-gap-done"><Check class="size-4" aria-hidden="true" />{tx('invoice.gaps.done')}</span>
					{:else if mayEnter(gap)}
						<Button type="button" disabled={busy} onclick={() => enter(gap)}>{tx('invoice.gaps.enter')}</Button>
					{/if}
				</li>
			{/each}
		</ul>
	{/if}
	<p>{tx('invoice.gaps.text')}</p>
</ConfirmDialog>
<ConfirmDialog
	open={deleting}
	title={tx('invoice.delete.title')}
	confirmLabel={tx('invoice.delete.button')}
	destructive
	emphasis="cancel"
	busy={deleteBusy}
	error={deleteError}
	testid="invoice-delete-dialog"
	onconfirm={remove}
	oncancel={() => (deleting = false)}
>
	{@render which()}
	<p>{tx('invoice.delete.text')}{#if creditedInvoice?.number}{' '}{tx('invoice.delete.invoiceStays', { number: creditedInvoice.number })}{/if}</p>
</ConfirmDialog>
<ConfirmDialog
	open={crediting}
	title={tx('invoice.credit.askTitle', { number: doc?.number ?? '' })}
	confirmLabel={tx('invoice.credit.create')}
	busy={busy && crediting}
	error={failure}
	testid="invoice-credit-dialog"
	onconfirm={() => void convert('credit_note')}
	oncancel={() => {
		failure = null;
		crediting = false;
	}}
>
	{@render which()}
	<p>{tx('invoice.credit.askText')}</p>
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
				if (eInvoiceProblem) {
					asking = false;
					eInvoiceProblem = null;
				}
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
