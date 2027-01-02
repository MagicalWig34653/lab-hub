<script lang="ts">
	import Check from '@lucide/svelte/icons/check';
	import { invoiceLayoutApi, type InvoiceStandardLayout } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import LayoutSkeleton from './LayoutSkeleton.svelte';
	import LogoField, { type ChosenPicture } from './LogoField.svelte';
	import PdfPreview from './PdfPreview.svelte';
	import { layoutProblem } from './layouts';

	/** The standard layout: its logo with one "Speichern" and the preview next to it. No layout file needed. */
	let { tenant }: { tenant: string } = $props();
	// svelte-ignore state_referenced_locally
	const tenantId = tenant;

	let layout = $state<InvoiceStandardLayout | null>(null);
	let failed = $state(false);
	let status = $state<'saved' | 'unused' | null>(null);
	const leave = new Leave();
	const canManage = $derived(workspace.can('invoice.master.manage'));

	let logo = $state<string | null | undefined>();
	let picture = $state<ChosenPicture | null>(null);
	let refused = $state(false);
	let field = $state<ReturnType<typeof LogoField> | null>(null);
	const dirty = $derived(!!layout && canManage && (picture !== null || logo !== undefined));

	async function load() {
		failed = false;
		try {
			layout = await invoiceLayoutApi.standard(tenantId);
		} catch {
			failed = true;
		}
	}
	void load();

	let busy = $state(false);
	let failure = $state<string | null>(null);
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!layout || busy) return;
		failure = null;
		busy = true;
		try {
			const wanted = await field!.store();
			if (wanted === false) return;
			if (wanted !== undefined) layout = await invoiceLayoutApi.setStandardLogo(tenantId, wanted);
			field?.clear();
			logo = undefined;
			status = 'saved';
		} catch (e) {
			failure = tx('invoice.notSaved', { reason: layoutProblem(e) });
		} finally {
			busy = false;
		}
	}

	let choosing = $state(false);
	async function use() {
		choosing = true;
		failure = null;
		try {
			await invoiceLayoutApi.setDefault(tenantId, null);
			layout = { ...layout!, is_default: true };
			status = 'unused';
		} catch (e) {
			failure = errorMessage(e);
		} finally {
			choosing = false;
		}
	}
</script>

<PageHeader title={tx('invoice.layouts.standard')} lead={tx('invoice.layouts.standardLead')} testid="layout-title">
	{#snippet actions()}
		<Button href="/invoice/layouts" variant="outline" data-testid="layout-back">{tx('invoice.layouts.toList')}</Button>
		{#if layout && !layout.is_default && canManage}
			<Button type="button" working={choosing} disabled={choosing || busy} onclick={use} data-testid="layout-use">{tx('invoice.layouts.use')}</Button>
		{/if}
	{/snippet}
</PageHeader>

{#if failed}
	<LoadError title={tx('invoice.layouts.loadErrorOne')} text={tx('invoice.retryText')} testid="layout-error" onretry={load} />
{:else if !layout}
	<LayoutSkeleton rows={1} />
{:else}
	<ErrorBanner message={failure} />
	{#if status && !(status === 'saved' && dirty)}
		<p class="mb-4 max-w-3xl text-sm font-medium" role="status" data-testid="layout-status">{status === 'saved' ? `${tx('invoice.saved')} ${tx('invoice.layouts.standardSaved')}` : tx('invoice.layouts.unused')}</p>
	{/if}
	{#if layout.is_default}
		<p class="mb-5 text-sm" data-testid="layout-default"><span class="bg-muted inline-flex items-center gap-1 rounded-full px-2.5 py-1 font-semibold"><Check class="size-4" aria-hidden="true" />{tx('invoice.layouts.inUse')}</span></p>
	{:else}
		<p class="mb-5 max-w-3xl text-sm" data-testid="layout-other">{tx('invoice.layouts.standardOther')}</p>
	{/if}
	{#if !canManage}<p class="text-muted-foreground mb-4 text-sm" data-testid="layout-readonly">{tx('invoice.layouts.readonly')}</p>{/if}

	<div class="grid items-start gap-5 lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]">
		<form class="space-y-5" onsubmit={save} novalidate data-testid="layout-form">
			<LogoField bind:this={field} tenant={tenantId} stored={layout.logo_sha256} {canManage} {busy} none={tx('invoice.layouts.logo.noneStandard')} bind:value={logo} bind:picture bind:failed={refused} />
			{#if canManage}<Button type="submit" class="max-sm:w-full" variant={dirty ? 'default' : 'outline'} working={busy} failed={!!failure || refused} disabled={busy || !dirty} data-testid="layout-save">{tx('invoice.layouts.save')}</Button>{/if}
		</form>
		<div>{#key layout.version}<PdfPreview
			{tenant}
			ask={() => invoiceLayoutApi.previewStandard(tenantId)}
			text={tx('invoice.layouts.preview.text')}
			note={dirty ? tx('invoice.layouts.preview.stored') : null}
			frame={tx('invoice.layouts.preview.frame', { name: tx('invoice.layouts.standard') })}
			testid="layout-preview"
		/>{/key}</div>
	</div>
{/if}

<LeaveGuard {dirty} {leave} />
