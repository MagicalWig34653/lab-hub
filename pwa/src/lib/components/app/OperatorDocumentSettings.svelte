<script lang="ts">
	import { ApiError, operatorApi, type DmsOperatorSettings } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { GIB, MIB, gibText, localNumber, mibText, parseAmount, text } from '#lib/doc-settings';
	import { formatBytes } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { onMount } from 'svelte';

	// Card 22D52A15: the four former environment variables DMS_OCR_ENABLED, DMS_MAX_UPLOAD_BYTES, DMS_TENANT_QUOTA_BYTES and
	// DMS_DEFAULT_RETENTION_YEARS, now set here by the operator. Empty field = program default.
	// Only fields the operator changed are sent, so a stored value that the field shows rounded stays exactly as it is.
	let { class: className = '' }: { class?: string } = $props();

	let settings = $state<DmsOperatorSettings | null>(null);
	let loading = $state(true);
	let loadError = $state<string | null>(null);
	let error = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let saving = $state(false);
	let saved = $state(false);
	let quotaSaved = $state<string | null>(null);
	let rowErrors = $state<Record<string, string>>({});
	/** A shorter default retention reaches the existing documents of all tenants without an own value: asked once before it is saved. */
	let confirmShorter = $state(false);
	const yearsNow = $derived(settings ? (settings.default_retention_years ?? settings.defaults.default_retention_years) : 0);

	let ocr = $state(true);
	let maxUploadMiB = $state<string | number | null>('');
	let quotaGiB = $state<string | number | null>('');
	let retention = $state<string | number | null>('');
	let tenantQuota = $state<Record<string, string | number | null>>({});
	/** Texts as filled from the server; a field differs from this only when the operator typed in it. */
	let initial = $state({ ocr: true, max: '', quota: '', retention: '' });
	let tenantInitial = $state<Record<string, string>>({});

	const sizes = (bytes: number) => formatBytes(bytes, i18n.locale);

	function fillForm(s: DmsOperatorSettings) {
		ocr = s.ocr_enabled ?? s.defaults.ocr_enabled;
		maxUploadMiB = mibText(s.max_upload_bytes);
		quotaGiB = gibText(s.default_quota_bytes);
		retention = s.default_retention_years === null ? '' : String(s.default_retention_years);
		initial = { ocr, max: text(maxUploadMiB), quota: text(quotaGiB), retention: text(retention) };
	}

	/** Refreshes the tenant rows; what the operator typed into other rows and has not saved stays (`justSaved` is replaced). */
	function fillTenants(s: DmsOperatorSettings, justSaved?: string) {
		const nextText = { ...tenantQuota };
		const nextInitial: Record<string, string> = {};
		for (const row of s.tenants) {
			const fresh = gibText(row.quota_bytes);
			const dirty = row.id in tenantInitial && text(nextText[row.id]) !== tenantInitial[row.id];
			if (row.id === justSaved || !dirty) nextText[row.id] = fresh;
			nextInitial[row.id] = fresh;
		}
		tenantQuota = nextText;
		tenantInitial = nextInitial;
	}

	async function load() {
		loading = true;
		loadError = null;
		try {
			const s = await operatorApi.dmsSettings();
			settings = s;
			fillForm(s);
			fillTenants(s);
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loading = false;
		}
	}
	onMount(load);

	async function save(event?: SubmitEvent) {
		event?.preventDefault();
		if (!settings) return;
		const confirmed = event === undefined;
		confirmShorter = false;
		error = null;
		saved = false;
		fieldErrors = [];
		const body: { ocr_enabled?: boolean; max_upload_bytes?: number | null; default_quota_bytes?: number | null; default_retention_years?: number | null } = {};
		const bad: { field: string; code: string }[] = [];
		const take = (field: string, current: string | number | null, was: string, factor: number, options: { decimals?: boolean; zero?: boolean }) => {
			if (text(current) === was) return undefined;
			const amount = parseAmount(current, factor, options);
			if (amount === 'invalid' || amount === 'positive') bad.push({ field, code: amount });
			return amount;
		};
		const upload = take('max_upload_bytes', maxUploadMiB, initial.max, MIB, { decimals: true });
		const quota = take('default_quota_bytes', quotaGiB, initial.quota, GIB, { decimals: true });
		const years = take('default_retention_years', retention, initial.retention, 1, { zero: true });
		if (bad.length > 0) {
			fieldErrors = bad;
			return;
		}
		// shorter than today's effective default (an empty field falls back to the program default)
		const newYears = years === undefined ? undefined : (years ?? settings.defaults.default_retention_years);
		if (!confirmed && typeof newYears === 'number' && newYears < yearsNow) {
			confirmShorter = true;
			return;
		}
		if (upload !== undefined) body.max_upload_bytes = upload as number | null;
		if (quota !== undefined) body.default_quota_bytes = quota as number | null;
		if (years !== undefined) body.default_retention_years = years as number | null;
		if (ocr !== initial.ocr) body.ocr_enabled = ocr;
		if (Object.keys(body).length === 0) {
			saved = true;
			return;
		}
		saving = true;
		try {
			const s = await operatorApi.updateDmsSettings(body);
			settings = s;
			fillForm(s);
			fillTenants(s);
			saved = true;
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.length > 0) fieldErrors = e.fieldErrors;
			else error = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	async function saveQuota(id: string) {
		quotaSaved = null;
		rowErrors = { ...rowErrors, [id]: '' };
		fieldErrors = fieldErrors.filter((f) => f.field !== `quota:${id}`);
		const value = parseAmount(tenantQuota[id], GIB, { decimals: true });
		if (value === 'invalid' || value === 'positive') {
			fieldErrors = [...fieldErrors, { field: `quota:${id}`, code: value }];
			return;
		}
		try {
			await operatorApi.setTenantQuota(id, value);
			const s = await operatorApi.dmsSettings();
			settings = s;
			fillTenants(s, id);
			quotaSaved = id;
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.length > 0) fieldErrors = [...fieldErrors, ...e.fieldErrors.map((f) => ({ ...f, field: `quota:${id}` }))];
			else rowErrors = { ...rowErrors, [id]: errorMessage(e) };
		}
	}

	const errorsOf = (field: string) => fieldErrors.filter((f) => f.field === field).map((f) => t(`docset.err.${f.code}` as MessageKey));
</script>

<Card.Root class={className} data-testid="installation-documents">
	<Card.Header>
		<Card.Title><h2 class="panel-title">{t('docop.title')}</h2></Card.Title>
		<Card.Description>{t('docop.description')}</Card.Description>
	</Card.Header>
	<Card.Content class="space-y-5">
		<ErrorBanner message={error ?? loadError} />
		{#if loading}
			<p class="text-muted-foreground text-sm" role="status" data-testid="docop-loading">{t('docop.loading')}</p>
		{:else if loadError}
			<Button type="button" variant="outline" size="sm" onclick={load} data-testid="docop-retry">{t('common.retry')}</Button>
		{:else if settings}
			{#if settings.env_import.names.length > 0}
				<p class="bg-muted rounded-lg p-3 text-sm" data-testid="docop-env-imported">{t('docop.envImported', { names: settings.env_import.names.join(', ') })}</p>
			{/if}
			<form class="space-y-5" novalidate onsubmit={save}>
				<div class="text-sm">
					<span class="mb-1 block font-medium">{t('docop.ocr')}</span>
					<label class="flex min-h-7 items-center gap-2">
						<input type="checkbox" class="size-4" bind:checked={ocr} disabled={confirmShorter} data-testid="docop-ocr" />
						<span>{ocr ? t('docop.ocrOn') : t('docop.ocrOff')}</span>
					</label>
				</div>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.maxUpload')}</span>
					<Input class="w-32" type="number" min="0" step="any" bind:value={maxUploadMiB} placeholder={localNumber(mibText(settings.defaults.max_upload_bytes), i18n.locale)} disabled={confirmShorter} aria-invalid={errorsOf('max_upload_bytes').length > 0} data-testid="docop-max-upload" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: sizes(settings.defaults.max_upload_bytes) })}</span>
					{#each errorsOf('max_upload_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.quota')}</span>
					<Input class="w-32" type="number" min="0" step="any" bind:value={quotaGiB} placeholder={localNumber(gibText(settings.defaults.default_quota_bytes), i18n.locale)} disabled={confirmShorter} aria-invalid={errorsOf('default_quota_bytes').length > 0} data-testid="docop-quota" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: sizes(settings.defaults.default_quota_bytes) })}</span>
					{#each errorsOf('default_quota_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.retention')}</span>
					<Input class="w-32" type="number" min="0" max="100" bind:value={retention} placeholder={String(settings.defaults.default_retention_years)} disabled={confirmShorter} aria-invalid={errorsOf('default_retention_years').length > 0} data-testid="docop-retention" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: settings.defaults.default_retention_years })} {t('docop.retentionEffect')}</span>
					{#each errorsOf('default_retention_years') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				{#if confirmShorter}
					<div role="alert" class="bg-destructive/10 border-transparent space-y-3 rounded-lg border p-3 text-sm" data-testid="docop-shorter">
						<p>{t('docop.shorterWarning', { from: yearsNow })}</p>
						<div class="flex flex-wrap gap-3">
							<Button type="button" variant="destructive" size="sm" onclick={() => save()} data-testid="docop-shorter-confirm">{t('docop.shorterConfirm')}</Button>
							<Button type="button" variant="outline" size="sm" onclick={() => (confirmShorter = false)} data-testid="docop-shorter-cancel">{t('docset.cancel')}</Button>
						</div>
					</div>
				{/if}
				<div class="flex flex-wrap items-center gap-3">
					<Button working={saving} failed={!!error || fieldErrors.length > 0} type="submit" disabled={saving} data-testid="docop-save">{t('docop.save')}</Button>
					{#if saved}<span role="status" class="text-sm" data-testid="docop-saved">{t('docop.saved')}</span>{/if}
				</div>
			</form>

			{#if settings.tenants.length > 0}
				<div>
					<h3 class="text-sm font-medium">{t('docop.tenants')}</h3>
					<p class="text-muted-foreground mb-2 text-xs">{t('docop.tenantsHint')}</p>
					<ul class="divide-y" data-testid="docop-tenants">
						{#each settings.tenants as row (row.id)}
							<li class="flex flex-wrap items-end justify-between gap-3 py-3" data-tenant={row.id}>
								<label class="block text-sm">
									<span class="mb-1 block">{t('docop.tenantQuota', { tenant: row.name })}</span>
									<Input class="w-32" type="number" min="0" step="any" bind:value={tenantQuota[row.id]} placeholder={gibText(settings.default_quota_bytes ?? settings.defaults.default_quota_bytes)} aria-invalid={errorsOf(`quota:${row.id}`).length > 0} data-testid={`docop-tenant-quota-${row.id}`} />
									<span class="text-muted-foreground mt-1 block text-xs">
										{t('docop.tenantDefault', { value: sizes(settings.default_quota_bytes ?? settings.defaults.default_quota_bytes) })}
										· {t('docop.tenantUsed', { used: sizes(row.used_bytes) })}
									</span>
									{#each errorsOf(`quota:${row.id}`) as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs" data-testid={`docop-tenant-error-${row.id}`}>{message}</span>{/each}
									{#if rowErrors[row.id]}<span role="alert" class="text-destructive mt-1 block text-xs">{rowErrors[row.id]}</span>{/if}
								</label>
								<div class="flex items-center gap-3">
									<Button type="button" variant="outline" size="sm" onclick={() => saveQuota(row.id)} data-testid={`docop-tenant-save-${row.id}`}>{t('docop.saveQuota')}</Button>
									{#if quotaSaved === row.id}<span role="status" class="text-sm" data-testid={`docop-tenant-saved-${row.id}`}>{t('docop.saved')}</span>{/if}
								</div>
							</li>
						{/each}
					</ul>
				</div>
			{/if}
		{/if}
	</Card.Content>
</Card.Root>
