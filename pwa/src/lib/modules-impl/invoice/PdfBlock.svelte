<script lang="ts">
	import { onDestroy } from 'svelte';
	import { invoiceApi, linkApi, type InvoicePdfState } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, i18n, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { gapKeys } from './documents';

	/** PDF of a final document from the server renderer (WP-R6): wait for the render job, then view or download. With `eInvoice`
	 * (invoice, credit note) also the XRechnung, which is made together with the PDF. `quiet`: the main button of the page is another one. */
	let { tenant, id, eInvoice = false, quiet = false }: { tenant: string; id: string; eInvoice?: boolean; quiet?: boolean } = $props();

	const POLL_MS = 2000;
	const MAX_POLLS = 60;
	let status = $state<InvoicePdfState | 'checking' | 'slow'>('checking');
	let error = $state<string | null>(null);
	let busy = $state(false);
	let polls = 0;
	let timer: ReturnType<typeof setTimeout> | undefined;
	let gone = false;

	async function check() {
		clearTimeout(timer);
		try {
			const next = await invoiceApi.pdfState(tenant, id);
			if (gone) return;
			error = null;
			if (next !== 'pending') {
				status = next;
				if (next === 'ready' && eInvoice) {
					void checkEInvoice();
					void findFiled();
				}
			} else if (++polls >= MAX_POLLS) status = 'slow';
			else {
				status = 'pending';
				timer = setTimeout(check, POLL_MS);
			}
		} catch (e) {
			error = errorMessage(e);
		}
	}

	/** What the e-invoice in the PDF and the XRechnung lack; null: it is there; undefined: not known (yet). */
	let missing = $state<{ facturx: string[] | null; xrechnung: string[] | null } | undefined>(undefined);
	let unchecked = $state(false);
	async function checkEInvoice() {
		unchecked = false;
		try {
			const [facturx, xrechnung] = await Promise.all([invoiceApi.eInvoiceGaps(tenant, id, 'facturx'), invoiceApi.eInvoiceGaps(tenant, id, 'xrechnung')]);
			if (!gone) missing = { facturx, xrechnung };
		} catch {
			unchecked = true;
		}
	}
	/** The document in docs this invoice is filed as. Right after finishing it takes a few seconds, so it is looked up again for a while. */
	let filedAs = $state<string | null>(null);
	let filedTimer: ReturnType<typeof setTimeout> | undefined;
	async function findFiled(left = 10) {
		clearTimeout(filedTimer);
		if (!workspace.moduleEffective('dms') || !workspace.can('dms.document.read') || !workspace.can('contact.link.read')) return;
		try {
			const { items } = await linkApi.list(tenant, 'invoice.document', id);
			if (gone) return;
			filedAs = items.find((l) => l.to_type === 'dms.document' && l.kind === 'attachment' && l.source === 'rule' && !l.removed_at)?.to_id ?? null;
			if (!filedAs && left > 1) filedTimer = setTimeout(() => void findFiled(left - 1), POLL_MS);
		} catch {
			// only a shortcut; the files above work without it
		}
	}
	const named = (fields: string[]) => new Intl.ListFormat(i18n.locale, { style: 'long', type: 'conjunction' }).format(gapKeys(fields).map((key) => tx(key)));

	function again() {
		polls = 0;
		status = 'checking';
		error = null;
		void check();
	}

	async function create() {
		busy = true;
		try {
			await invoiceApi.render(tenant, id);
			again();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	void check();
	onDestroy(() => {
		gone = true;
		clearTimeout(timer);
		clearTimeout(filedTimer);
	});
</script>

<section class="panel mt-6 space-y-3" aria-labelledby="invoice-pdf-title" data-testid="invoice-pdf">
	<h2 id="invoice-pdf-title" class="panel-title">{tx(eInvoice ? 'invoice.files.title' : 'invoice.pdf.title')}</h2>
	{#if error}
		<p role="alert" class="text-destructive text-sm">{error}</p>
		<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
	{:else if status === 'ready'}
		{#if !eInvoice}<p class="text-muted-foreground text-sm">{tx('invoice.pdf.ready')}</p>{/if}
		<div class="flex flex-wrap gap-2">
			<Button href={invoiceApi.pdfUrl(tenant, id, 'inline')} target="_blank" rel="noopener" variant={eInvoice || quiet ? 'outline' : 'default'} data-testid="invoice-pdf-view">{tx('invoice.pdf.view')}</Button>
			<Button href={invoiceApi.pdfUrl(tenant, id, 'attachment')} download="" variant="outline" data-testid="invoice-pdf-download">{tx('invoice.pdf.download')}</Button>
			{#if missing && missing.xrechnung === null}
				<Button href={invoiceApi.eInvoiceUrl(tenant, id, 'xrechnung')} download="" variant="outline" data-testid="invoice-xrechnung">{tx('invoice.files.xrechnung')}</Button>
			{/if}
			{#if filedAs}<Button href={`/dms/${filedAs}`} variant="outline" data-testid="invoice-filed">{tx('invoice.files.inDocs')}</Button>{/if}
		</div>
		{#if missing}
			<div class="text-muted-foreground max-w-2xl space-y-1 text-sm" data-testid="invoice-einvoice-info">
				<p>{missing.facturx === null ? tx('invoice.files.included') : tx('invoice.files.noEinvoice', { fields: named(missing.facturx) })}</p>
				{#if missing.facturx === null && missing.xrechnung !== null}<p>{tx('invoice.files.noXrechnung', { fields: named(missing.xrechnung) })}</p>{/if}
			</div>
		{:else if unchecked}
			<p class="text-muted-foreground flex flex-wrap items-center gap-2 text-sm" role="status">{tx('invoice.files.checkFailed')} <Button type="button" variant="outline" size="sm" onclick={checkEInvoice}>{tx('invoice.pdf.retry')}</Button></p>
		{/if}
	{:else}
		<p class="text-muted-foreground text-sm" role="status" data-testid="invoice-pdf-status">{tx(`invoice.pdf.${status}`)}</p>
		{#if status === 'slow'}
			<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
		{:else if status === 'failed' || status === 'not_started'}
			{#if workspace.can('invoice.document.finalize')}
				<Button working={busy} failed={!!error} type="button" variant="outline" disabled={busy} onclick={create} data-testid="invoice-pdf-create">{tx('invoice.pdf.create')}</Button>
			{:else}
				<p class="text-sm" data-testid="invoice-pdf-who">{tx('invoice.pdf.who')}</p>
				<Button type="button" variant="outline" onclick={again}>{tx('invoice.pdf.retry')}</Button>
			{/if}
		{/if}
	{/if}
</section>
