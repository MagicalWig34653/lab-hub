<script lang="ts">
	import { onDestroy } from 'svelte';
	import Check from '@lucide/svelte/icons/check';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import Trash2 from '@lucide/svelte/icons/trash-2';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { ApiError, invoiceLayoutApi, type InvoiceLayout, type InvoiceLayoutFont } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import LeaveGuard, { Leave } from '#lib/components/app/LeaveGuard.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import PdfPreview from './PdfPreview.svelte';
	import { fontKey, importedParams, layoutChanges, layoutProblem, logoProblem, warningTexts, type LayoutForm } from './layouts';

	/** One layout: name, logo and fonts with one "Speichern", the preview next to it, and whether new invoices use it. */
	let { tenant, id }: { tenant: string; id: string } = $props();
	// svelte-ignore state_referenced_locally
	const [tenantId, layoutId] = [tenant, id];

	let layout = $state<InvoiceLayout | null>(null);
	let fonts = $state<InvoiceLayoutFont[]>([]);
	let failed = $state(false);
	let gone = $state(false);
	type Notice = 'imported' | 'saved' | 'used' | 'unused';
	let status = $state<Notice | null>((page.state as { layoutImported?: boolean }).layoutImported ? 'imported' : null);
	const leave = new Leave();
	const canManage = $derived(workspace.can('invoice.master.manage'));
	const params = $derived(layout && importedParams(layout));
	const warnings = $derived(layout ? warningTexts(layout) : []);

	// ---- form: nothing reaches the layout before "Speichern" ----
	let form = $state<LayoutForm>({ name: '', logo: undefined, fonts: {} });
	let picture = $state<{ file: File; url: string } | null>(null);
	const dirty = $derived(!!layout && canManage && (picture !== null || Object.keys(layoutChanges(layout, form)).length > 0));

	function show(l: InvoiceLayout) {
		layout = l;
		dropPicture();
		form = { name: l.name, logo: undefined, fonts: Object.fromEntries((importedParams(l)?.fonts ?? []).map((f) => [fontKey(f.area, f.name), f.sha256 ?? ''])) };
	}
	async function load() {
		failed = false;
		try {
			const [found, own] = await Promise.all([invoiceLayoutApi.get(tenantId, layoutId), invoiceLayoutApi.fonts(tenantId)]);
			fonts = own.items;
			show(found);
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) gone = true;
			else failed = true;
		}
	}
	void load();

	let nameError = $state<string | undefined>();
	let logoError = $state<string | null>(null);
	let failure = $state<string | null>(null);
	let busy = $state(false);
	let logoInput = $state<HTMLInputElement | null>(null);

	function dropPicture() {
		if (picture) URL.revokeObjectURL(picture.url);
		picture = null;
	}
	onDestroy(dropPicture);
	function chooseLogo() {
		const file = logoInput?.files?.[0];
		if (logoInput) logoInput.value = '';
		if (!file) return;
		const problem = logoProblem(file);
		logoError = problem && tx(problem);
		if (problem) return;
		dropPicture();
		picture = { file, url: URL.createObjectURL(file) };
		form.logo = undefined;
	}
	const logoState = $derived(!params?.logo_place ? 'noPlace' : picture ? 'new' : form.logo === null ? 'removed' : params.logo_sha256 ? 'set' : 'none');

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!layout || busy) return;
		failure = null;
		nameError = form.name.trim() && form.name.trim().length <= 100 ? undefined : tx('invoice.layouts.problem.name');
		if (nameError) return void document.getElementById('layout-name')?.focus();
		busy = true;
		try {
			const values = $state.snapshot(form);
			if (picture) {
				try {
					values.logo = (await invoiceLayoutApi.uploadLogo(tenantId, picture.file)).sha256;
				} catch (e) {
					logoError = layoutProblem(e);
					return;
				}
			}
			const patch = layoutChanges(layout, values);
			if (Object.keys(patch).length > 0) show(await invoiceLayoutApi.update(tenantId, layoutId, patch));
			else show(layout);
			status = 'saved';
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) gone = true;
			else failure = tx('invoice.notSaved', { reason: layoutProblem(e) });
		} finally {
			busy = false;
		}
	}

	// ---- layout for new invoices ----
	let choosing = $state(false);
	async function choose(use: boolean) {
		choosing = true;
		failure = null;
		try {
			await invoiceLayoutApi.setDefault(tenantId, use ? layoutId : null);
			layout = { ...layout!, is_default: use };
			status = use ? 'used' : 'unused';
		} catch (e) {
			failure = errorMessage(e);
		} finally {
			choosing = false;
		}
	}

	// ---- own fonts of the company ----
	let fontInput = $state<HTMLInputElement | null>(null);
	let fontBusy = $state(false);
	let fontError = $state<string | null>(null);
	let fontNotice = $state<string | null>(null);
	async function uploadFont() {
		const file = fontInput?.files?.[0];
		if (fontInput) fontInput.value = '';
		if (!file) return;
		fontError = fontNotice = null;
		if (!/\.(ttf|otf)$/i.test(file.name)) return void (fontError = tx('invoice.layouts.problem.fontType'));
		if (file.size > 5 * 1024 * 1024) return void (fontError = tx('invoice.layouts.problem.fontSize'));
		fontBusy = true;
		try {
			const font = await invoiceLayoutApi.uploadFont(tenantId, file);
			fonts = [...fonts.filter((f) => f.sha256 !== font.sha256), font].sort((a, b) => a.label.localeCompare(b.label));
			fontNotice = tx('invoice.layouts.fonts.uploaded', { name: font.label });
		} catch (e) {
			fontError = layoutProblem(e);
		} finally {
			fontBusy = false;
		}
	}
	let removing = $state<InvoiceLayoutFont | null>(null);
	let removeBusy = $state(false);
	let removeError = $state<string | null>(null);
	async function removeFont() {
		const font = removing!;
		removeBusy = true;
		removeError = null;
		try {
			await invoiceLayoutApi.removeFont(tenantId, font.sha256).catch((e) => {
				if (!(e instanceof ApiError && e.status === 404)) throw e;
			});
			fonts = fonts.filter((f) => f.sha256 !== font.sha256);
			fontNotice = null;
			removing = null;
		} catch (e) {
			removeError = e instanceof ApiError && e.status === 409 ? tx('invoice.layouts.fonts.inUse') : errorMessage(e);
		} finally {
			removeBusy = false;
		}
	}

	let deleting = $state(false);
	let deleteBusy = $state(false);
	let deleteError = $state<string | null>(null);
	async function remove() {
		deleteBusy = true;
		deleteError = null;
		const name = layout!.name;
		try {
			await invoiceLayoutApi.remove(tenantId, layoutId);
			leave.free = true;
			await goto('/invoice/layouts', { state: { layoutDeleted: name } });
		} catch (e) {
			if (e instanceof ApiError && e.status === 404) {
				deleting = false;
				gone = true;
			} else deleteError = errorMessage(e);
		} finally {
			deleteBusy = false;
		}
	}
</script>

<PageHeader title={layout?.name ?? tx('invoice.layouts.title')} lead={params ? tx('invoice.layouts.formLead') : undefined} testid={layout ? 'layout-title' : undefined}>
	{#snippet actions()}
		{#if !gone}<Button href="/invoice/layouts" variant="outline" data-testid="layout-back">{tx('invoice.layouts.toList')}</Button>{/if}
		{#if layout && !layout.is_default && canManage && !gone}
			<Button type="button" working={choosing} failed={!!failure} disabled={choosing || busy} onclick={() => choose(true)} data-testid="layout-use">{tx('invoice.layouts.use')}</Button>
		{/if}
	{/snippet}
</PageHeader>

{#if gone}
	<div class="panel max-w-2xl space-y-3" role="alert" data-testid="layout-gone">
		<p>{tx('invoice.layouts.gone')}</p>
		<Button href="/invoice/layouts" onclick={() => (leave.free = true)}>{tx('invoice.layouts.toList')}</Button>
	</div>
{:else if failed}
	<LoadError title={tx('invoice.layouts.loadErrorOne')} text={tx('invoice.retryText')} testid="layout-error" onretry={load} />
{:else if !layout}
	<div class="grid items-start gap-5 lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]" aria-busy="true" data-testid="layout-loading">
		<p class="sr-only" role="status">{tx('common.loading')}</p>
		<div class="space-y-5" aria-hidden="true">
			{#each [1, 2, 3] as row (row)}<div class="panel space-y-3"><div class="bg-muted h-5 w-1/3 animate-pulse rounded"></div><div class="bg-muted h-10 animate-pulse rounded-lg"></div></div>{/each}
		</div>
		<div class="panel space-y-3 max-lg:order-first" aria-hidden="true"><div class="bg-muted h-5 w-1/3 animate-pulse rounded"></div><div class="bg-muted aspect-[210/297] animate-pulse rounded-lg"></div></div>
	</div>
{:else}
	<ErrorBanner message={failure} />
	{#if status && !(status === 'saved' && dirty)}
		<p class="mb-4 max-w-3xl text-sm font-medium" role="status" data-testid="layout-status">
			{status === 'saved' ? `${tx('invoice.saved')} ${layout.is_default ? tx('invoice.layouts.savedInUse') : ''}` : tx(`invoice.layouts.${status}`)}
		</p>
	{/if}
	{#if layout.is_default}
		<div class="mb-5 flex flex-wrap items-center gap-3 text-sm" data-testid="layout-default">
			<span class="bg-muted inline-flex items-center gap-1 rounded-full px-2.5 py-1 font-semibold"><Check class="size-4" aria-hidden="true" />{tx('invoice.layouts.inUse')}</span>
			{#if canManage}<Button type="button" variant="outline" disabled={choosing || busy} onclick={() => choose(false)} data-testid="layout-unuse">{tx('invoice.layouts.unuse')}</Button>{/if}
		</div>
	{/if}
	{#if !canManage}<p class="text-muted-foreground mb-4 text-sm" data-testid="layout-readonly">{tx('invoice.layouts.readonly')}</p>{/if}
	{#if warnings.length > 0}
		<div class="bg-warning text-warning-foreground mb-5 flex max-w-3xl items-start gap-2 rounded-lg px-3 py-2.5 text-sm" data-testid="layout-warnings">
			<TriangleAlert class="mt-0.5 size-4 shrink-0" aria-hidden="true" />
			<div class="min-w-0 [overflow-wrap:anywhere]">
				<p class="font-semibold">{tx('invoice.layouts.warnings')}</p>
				<ul class="space-y-1">{#each warnings as w (w.key)}<li>{tx(w.key, w.values)}</li>{/each}</ul>
			</div>
		</div>
	{/if}

	<div class="grid items-start gap-5 lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]">
		<div class="space-y-5">
			<form class="space-y-5" onsubmit={save} novalidate data-testid="layout-form">
				<section class="panel space-y-4">
					<FormField id="layout-name" label={tx('invoice.layouts.name')} bind:value={form.name} error={nameError} required readonly={!canManage} autocomplete="off" testid="layout-name" />
				</section>

				{#if params}
					<section class="panel space-y-3" aria-labelledby="layout-logo-title">
						<h2 id="layout-logo-title" class="panel-title">{tx('invoice.layouts.logo')}</h2>
						{#if picture}
							<!-- white like the paper it is printed on -->
							<div class="rounded-lg border bg-white p-3"><img src={picture.url} alt={tx('invoice.layouts.logo.new')} class="mx-auto max-h-32 max-w-full object-contain" data-testid="layout-logo-image" /></div>
						{/if}
						<p class="text-sm" data-testid="layout-logo-state">{tx(`invoice.layouts.logo.${logoState}`)}</p>
						{#if canManage && params.logo_place}
							<input bind:this={logoInput} type="file" accept="image/png,image/jpeg" class="hidden" onchange={chooseLogo} data-testid="layout-logo-file" />
							<div class="flex flex-wrap gap-2">
								<Button type="button" variant="outline" disabled={busy} onclick={() => logoInput?.click()} data-testid="layout-logo-choose">{tx(logoState === 'none' ? 'invoice.layouts.logo.choose' : 'invoice.layouts.logo.change')}</Button>
								{#if logoState === 'set'}
									<Button type="button" variant="ghost" disabled={busy} onclick={() => (form.logo = null)} data-testid="layout-logo-remove">{tx('invoice.layouts.logo.remove')}</Button>
								{:else if logoState === 'removed'}
									<Button type="button" variant="ghost" disabled={busy} onclick={() => (form.logo = undefined)} data-testid="layout-logo-undo">{tx('invoice.layouts.logo.undo')}</Button>
								{/if}
							</div>
							<p class="text-muted-foreground text-xs">{tx('invoice.layouts.logo.hint')}</p>
							{#if logoError}<p role="alert" class="text-destructive text-sm" data-testid="layout-logo-error">{logoError}</p>{/if}
						{/if}
					</section>

					<details class="group panel" data-testid="layout-fonts">
						<summary class="focus-visible:ring-ring/50 -m-1 flex min-h-10 cursor-pointer list-none items-center justify-between gap-2 rounded-md p-1 focus-visible:ring-3 [&::-webkit-details-marker]:hidden">
							<span class="panel-title">{tx('invoice.layouts.fonts')}</span><ChevronDown class="size-4 shrink-0 transition-transform group-open:rotate-180" aria-hidden="true" />
						</summary>
						<div class="mt-3 space-y-4 text-sm">
							<p class="text-muted-foreground">{tx('invoice.layouts.fonts.text')}</p>
							{#each params.fonts as use, i (fontKey(use.area, use.name))}
								<div>
									<label class="mb-1 block" for={`layout-font-${i}`}><span class="font-medium">{tx(`invoice.layouts.fonts.${use.area}`)}:</span> <span class="[overflow-wrap:anywhere]">{use.name}</span></label>
									{#if canManage && fonts.length > 0}
										<select id={`layout-font-${i}`} bind:value={form.fonts[fontKey(use.area, use.name)]} disabled={busy} class="border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm" data-testid="layout-font-select">
											<option value="">{tx('invoice.layouts.fonts.substitute', { font: use.substitute })}</option>
											{#each fonts as font (font.sha256)}<option value={font.sha256}>{font.label}</option>{/each}
										</select>
									{:else}
										<p class="text-muted-foreground" id={`layout-font-${i}`}>{tx('invoice.layouts.fonts.printed', { font: use.label ?? use.substitute })}</p>
									{/if}
								</div>
							{/each}
							{#if canManage}
								<div class="space-y-3 border-t pt-4">
									<h3 class="font-semibold">{tx('invoice.layouts.fonts.own')}</h3>
									{#if fonts.length > 0}
										<ul class="divide-y">
											{#each fonts as font (font.sha256)}
												<li class="flex min-h-11 items-center justify-between gap-2">
													<span class="min-w-0 [overflow-wrap:anywhere]">{font.label}</span>
													<Button type="button" variant="ghost" size="icon" aria-label={tx('invoice.layouts.fonts.delete', { name: font.label })} onclick={() => ((removeError = null), (removing = font))} data-testid="layout-font-delete"><Trash2 aria-hidden="true" /></Button>
												</li>
											{/each}
										</ul>
									{/if}
									<input bind:this={fontInput} type="file" accept=".ttf,.otf" class="hidden" onchange={uploadFont} data-testid="layout-font-file" />
									<Button type="button" variant="outline" working={fontBusy} failed={!!fontError} disabled={fontBusy} onclick={() => fontInput?.click()} data-testid="layout-font-upload">{tx('invoice.layouts.fonts.upload')}</Button>
									{#if fontError}<p role="alert" class="text-destructive" data-testid="layout-font-error">{fontError}</p>{/if}
									{#if fontNotice}<p role="status" class="font-medium" data-testid="layout-font-notice">{fontNotice}</p>{/if}
									<p class="text-muted-foreground text-xs">{tx('invoice.layouts.fonts.ownHint')}</p>
								</div>
							{/if}
						</div>
					</details>
				{/if}

				{#if canManage}<Button type="submit" class="max-sm:w-full" variant={dirty ? 'default' : 'outline'} working={busy} failed={!!failure || !!logoError} disabled={busy} data-testid="layout-save">{tx('invoice.layouts.save')}</Button>{/if}
			</form>

			{#if params || canManage}
				<div class="flex flex-wrap gap-2 border-t pt-5">
					{#if params}<Button href={invoiceLayoutApi.exportUrl(tenantId, layoutId)} download="" variant="outline" class="max-sm:w-full" data-testid="layout-export">{tx('invoice.layouts.export')}</Button>{/if}
					{#if canManage}<Button type="button" variant="outline" class="text-destructive max-sm:w-full" disabled={busy} onclick={() => ((deleteError = null), (deleting = true))} data-testid="layout-delete">{tx('invoice.layouts.delete')}</Button>{/if}
				</div>
			{/if}
		</div>
		<!-- phone: the preview comes first, it is what people look for -->
		<div class="max-lg:order-first">{#key layout.version_id}<PdfPreview
			tenant={tenantId}
			ask={() => invoiceLayoutApi.preview(tenantId, layoutId)}
			text={tx('invoice.layouts.preview.text')}
			frame={tx('invoice.layouts.preview.frame', { name: layout.name })}
			testid="layout-preview"
		/>{/key}</div>
	</div>
{/if}

<LeaveGuard {dirty} {leave} />
<ConfirmDialog
	open={removing !== null}
	title={tx('invoice.layouts.fonts.deleteTitle', { name: removing?.label ?? '' })}
	confirmLabel={tx('invoice.layouts.fonts.deleteConfirm')}
	destructive
	emphasis="cancel"
	busy={removeBusy}
	error={removeError}
	testid="layout-font-dialog"
	onconfirm={removeFont}
	oncancel={() => (removing = null)}
>
	<p>{tx('invoice.layouts.fonts.deleteText')}</p>
</ConfirmDialog>
<ConfirmDialog
	open={deleting}
	title={tx('invoice.layouts.delete.title', { name: layout?.name ?? '' })}
	confirmLabel={tx('invoice.layouts.delete')}
	destructive
	emphasis="cancel"
	busy={deleteBusy}
	error={deleteError}
	testid="layout-delete-dialog"
	onconfirm={remove}
	oncancel={() => (deleting = false)}
>
	<p class="font-semibold">{tx(params ? 'invoice.layouts.delete.warning' : 'invoice.layouts.delete.warningOnly')}</p>
	<p>{tx(layout?.is_default ? 'invoice.layouts.delete.textInUse' : 'invoice.layouts.delete.text')}</p>
</ConfirmDialog>
