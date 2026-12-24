<script lang="ts">
	import { ApiError, tenantApi, type DmsTenantSettings } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { MIB, localNumber, mibFloorText, mibText, parseAmount, text } from '#lib/doc-settings';
	import { formatBytes } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	// Card 22D52A15: document settings of the tenant. The owner changes retention, file size and text recognition within the
	// operator's limits; the storage limit is shown only, the operator sets it.
	// Only fields that were changed are sent, so a stored value that the field shows rounded stays exactly as it is.
	const tenant = $derived(workspace.activeId);
	const canRead = $derived(workspace.can('dms.settings.read'));
	const canManage = $derived(workspace.can('dms.settings.manage'));

	let settings = $state<DmsTenantSettings | null>(null);
	let loading = $state(false);
	let loadError = $state<string | null>(null);
	let saveError = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let saving = $state(false);
	let saved = $state(false);
	/** A shorter retention applies at once to existing documents: asked once before it is saved. */
	let confirmShorter = $state(false);

	let retention = $state<string | number | null>('');
	let maxUploadMiB = $state<string | number | null>('');
	let ocr = $state(true);
	let initial = $state({ retention: '', max: '', ocr: true });

	function fill(s: DmsTenantSettings) {
		settings = s;
		retention = s.own.retention_years === null ? '' : String(s.own.retention_years);
		maxUploadMiB = mibText(s.own.max_upload_bytes);
		ocr = s.ocr_enabled;
		initial = { retention: text(retention), max: text(maxUploadMiB), ocr };
	}

	async function load() {
		if (!tenant || !canRead) return;
		loading = true;
		loadError = null;
		try {
			fill(await tenantApi.dmsSettings(tenant));
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	$effect(() => {
		void tenant;
		void canRead;
		void load();
	});

	/** The years that apply now: the own value, else the operator's. */
	const yearsNow = $derived(settings?.retention_years ?? 0);

	function prepare(event: SubmitEvent) {
		event.preventDefault();
		if (!settings) return;
		saveError = null;
		saved = false;
		fieldErrors = [];
		confirmShorter = false;
		const years = text(retention) === initial.retention ? undefined : parseAmount(retention, 1, { zero: true });
		const mib = text(maxUploadMiB) === initial.max ? undefined : parseAmount(maxUploadMiB, MIB, { decimals: true });
		const bad: { field: string; code: string }[] = [];
		if (years === 'invalid' || years === 'positive') bad.push({ field: 'retention_years', code: years });
		if (mib === 'invalid' || mib === 'positive') bad.push({ field: 'max_upload_bytes', code: mib });
		if (bad.length > 0) {
			fieldErrors = bad;
			return;
		}
		// shorter than today's effective period (an empty field falls back to the operator's value)
		const newYears = years === undefined ? undefined : (years ?? settings.retention_default);
		if (typeof newYears === 'number' && newYears < yearsNow) {
			confirmShorter = true;
			return;
		}
		void save();
	}

	async function save() {
		if (!tenant || !settings) return;
		confirmShorter = false;
		const body: { retention_years?: number | null; max_upload_bytes?: number | null; ocr_enabled?: boolean } = {};
		if (text(retention) !== initial.retention) body.retention_years = parseAmount(retention, 1, { zero: true }) as number | null;
		if (text(maxUploadMiB) !== initial.max) body.max_upload_bytes = parseAmount(maxUploadMiB, MIB, { decimals: true }) as number | null;
		if (settings.ocr_allowed && ocr !== initial.ocr) body.ocr_enabled = ocr;
		if (Object.keys(body).length === 0) {
			saved = true;
			return;
		}
		saving = true;
		try {
			fill(await tenantApi.updateDmsSettings(tenant, body));
			saved = true;
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.length > 0) fieldErrors = e.fieldErrors;
			else saveError = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	const errorsOf = (field: string) => fieldErrors.filter((f) => f.field === field).map((f) => t(`docset.err.${f.code}` as MessageKey));
	const sizes = (bytes: number) => formatBytes(bytes, i18n.locale);
	const limitMiB = (bytes: number) => localNumber(mibFloorText(bytes), i18n.locale) + ' MiB';
</script>

<svelte:head><title>{t('settings.documents')} · {t('app.name')}</title></svelte:head>

{#if workspace.error}
	<!-- the shell reports the failed load -->
{:else if !canRead}
	<Alert.Root data-testid="documents-forbidden"><Alert.Description>{t('error.forbidden')}</Alert.Description></Alert.Root>
{:else}
	<Card.Root data-testid="document-settings">
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('docset.title')}</h2></Card.Title>
			<Card.Description>{t('docset.description', { tenant: workspace.detail?.name ?? '' })}</Card.Description>
		</Card.Header>
		<Card.Content>
			<ErrorBanner message={loadError ?? saveError} />
			{#if loading && !settings}
				<p class="text-muted-foreground text-sm" role="status" data-testid="document-settings-loading">{t('docset.loading')}</p>
			{:else if loadError && !settings}
				<Button type="button" variant="outline" size="sm" onclick={load} data-testid="document-settings-retry">{t('common.retry')}</Button>
			{:else if settings}
				{#if !canManage}
					<p class="bg-muted mb-5 rounded-lg p-3 text-sm" data-testid="docset-readonly">{t('docset.readOnly')}</p>
				{/if}
				<form class="space-y-5" novalidate onsubmit={prepare}>
					<label class="block text-sm">
						<span class="mb-1 block font-medium">{t('docset.retention')}</span>
						<Input class="w-32" type="number" min="0" max="100" bind:value={retention} placeholder={String(settings.retention_default)} disabled={!canManage || confirmShorter} aria-invalid={errorsOf('retention_years').length > 0} data-testid="docset-retention" />
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.retentionHint', { value: settings.retention_default })}</span>
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.retentionEffect')}</span>
						{#each errorsOf('retention_years') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
					</label>

					<label class="block text-sm">
						<span class="mb-1 block font-medium">{t('docset.maxUpload')}</span>
						<Input class="w-32" type="number" min="0" step="any" bind:value={maxUploadMiB} placeholder={localNumber(mibFloorText(settings.max_upload_limit), i18n.locale)} disabled={!canManage || confirmShorter} aria-invalid={errorsOf('max_upload_bytes').length > 0} data-testid="docset-max-upload" />
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.maxUploadHint', { limit: limitMiB(settings.max_upload_limit) })}</span>
						{#each errorsOf('max_upload_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
					</label>

					<div class="text-sm">
						<span class="mb-1 block font-medium">{t('docset.ocr')}</span>
						{#if settings.ocr_allowed}
							<label class="flex min-h-7 items-center gap-2">
								<input type="checkbox" class="size-4" bind:checked={ocr} disabled={!canManage || confirmShorter} data-testid="docset-ocr" />
								<span>{ocr ? t('docset.ocrOn') : t('docset.ocrOff')}</span>
							</label>
						{:else}
							<p class="text-muted-foreground" data-testid="docset-ocr-blocked">{t('docset.ocrBlocked')}</p>
						{/if}
						{#each errorsOf('ocr_enabled') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
					</div>

					<div class="text-sm" data-testid="docset-quota">
						<span class="mb-1 block font-medium">{t('docset.quota')}</span>
						<span>{t('docset.quotaValue', { used: sizes(settings.used_bytes), quota: sizes(settings.quota_bytes) })}</span>
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.quotaHint')}</span>
					</div>

					{#if canManage}
						{#if confirmShorter}
							<div role="alert" class="bg-destructive/10 border-transparent space-y-3 rounded-lg border p-3 text-sm" data-testid="docset-shorter">
								<p>{t('docset.shorterWarning', { from: yearsNow })}</p>
								<div class="flex flex-wrap gap-3">
									<Button type="button" variant="destructive" size="sm" onclick={save} data-testid="docset-shorter-confirm">{t('docset.shorterConfirm')}</Button>
									<Button type="button" variant="outline" size="sm" onclick={() => (confirmShorter = false)} data-testid="docset-shorter-cancel">{t('docset.cancel')}</Button>
								</div>
							</div>
						{/if}
						<div class="flex flex-wrap items-center gap-3">
							<Button working={saving} failed={!!saveError || fieldErrors.length > 0} type="submit" disabled={saving} data-testid="docset-save">{t('docset.save')}</Button>
							{#if saved}<span role="status" class="text-sm" data-testid="docset-saved">{t('docset.saved')}</span>{/if}
						</div>
					{/if}
				</form>
			{/if}
		</Card.Content>
	</Card.Root>
{/if}
