<script lang="ts">
	import { ApiError, operatorApi, type DmsOperatorSettings } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { formatBytes } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { onMount } from 'svelte';

	// Card 22D52A15: the four former environment variables DMS_OCR_ENABLED, DMS_MAX_UPLOAD_BYTES, DMS_TENANT_QUOTA_BYTES and
	// DMS_DEFAULT_RETENTION_YEARS, now set here by the operator. Empty field = program default.
	let { class: className = '' }: { class?: string } = $props();

	const MIB = 1024 * 1024;
	const GIB = 1024 * MIB;

	let settings = $state<DmsOperatorSettings | null>(null);
	let error = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let saving = $state(false);
	let saved = $state(false);
	let quotaSaved = $state<string | null>(null);

	let ocr = $state(true);
	let maxUploadMiB = $state<string | number | null>('');
	let quotaGiB = $state<string | number | null>('');
	let retention = $state<string | number | null>('');
	let tenantQuota = $state<Record<string, string | number | null>>({});

	const gib = (bytes: number | null) => (bytes === null ? '' : String(Math.round((bytes / GIB) * 100) / 100));
	const sizes = (bytes: number) => formatBytes(bytes, i18n.locale);

	function fill(s: DmsOperatorSettings) {
		settings = s;
		ocr = s.ocr_enabled ?? s.defaults.ocr_enabled;
		maxUploadMiB = s.max_upload_bytes === null ? '' : String(Math.round(s.max_upload_bytes / MIB));
		quotaGiB = gib(s.default_quota_bytes);
		retention = s.default_retention_years === null ? '' : String(s.default_retention_years);
		tenantQuota = Object.fromEntries(s.tenants.map((row) => [row.id, gib(row.quota_bytes)]));
	}

	onMount(async () => {
		try {
			fill(await operatorApi.dmsSettings());
		} catch (e) {
			error = errorMessage(e);
		}
	});

	/** Empty = default (null); a number; `undefined` = not a valid number. */
	function parse(text: string | number | null | undefined, factor: number, decimals = false): number | null | undefined {
		// `bind:value` on a number input yields a number (or null when empty)
		const trimmed = String(text ?? '').trim().replace(',', '.');
		if (trimmed === '') return null;
		const n = Number(trimmed);
		if (!Number.isFinite(n) || n < 0 || (!decimals && !Number.isInteger(n))) return undefined;
		return Math.round(n * factor);
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!settings) return;
		error = null;
		saved = false;
		fieldErrors = [];
		const upload = parse(maxUploadMiB, MIB);
		const quota = parse(quotaGiB, GIB, true);
		const years = parse(retention, 1);
		const bad = [upload === undefined && 'max_upload_bytes', quota === undefined && 'default_quota_bytes', years === undefined && 'default_retention_years'].filter(Boolean) as string[];
		if (bad.length > 0) {
			fieldErrors = bad.map((field) => ({ field, code: 'invalid' }));
			return;
		}
		saving = true;
		try {
			fill(
				await operatorApi.updateDmsSettings({
					ocr_enabled: ocr === settings.defaults.ocr_enabled && settings.ocr_enabled === null ? null : ocr,
					max_upload_bytes: upload as number | null,
					default_quota_bytes: quota as number | null,
					default_retention_years: years as number | null
				})
			);
			saved = true;
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.length > 0) fieldErrors = e.fieldErrors;
			else error = errorMessage(e);
		} finally {
			saving = false;
		}
	}

	async function saveQuota(id: string) {
		error = null;
		quotaSaved = null;
		const value = parse(tenantQuota[id], GIB, true);
		if (value === undefined) {
			fieldErrors = [{ field: `quota:${id}`, code: 'invalid' }];
			return;
		}
		fieldErrors = [];
		try {
			await operatorApi.setTenantQuota(id, value);
			fill(await operatorApi.dmsSettings());
			quotaSaved = id;
		} catch (e) {
			error = errorMessage(e);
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
		<ErrorBanner message={error} />
		{#if settings}
			{#if settings.env_import.names.length > 0}
				<p class="bg-muted rounded-lg p-3 text-sm" data-testid="docop-env-imported">{t('docop.envImported', { names: settings.env_import.names.join(', ') })}</p>
			{/if}
			<form class="space-y-5" novalidate onsubmit={save}>
				<div class="text-sm">
					<span class="mb-1 block font-medium">{t('docop.ocr')}</span>
					<label class="flex items-center gap-2">
						<input type="checkbox" class="size-4" bind:checked={ocr} data-testid="docop-ocr" />
						<span>{ocr ? t('docop.ocrOn') : t('docop.ocrOff')}</span>
					</label>
				</div>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.maxUpload')}</span>
					<Input class="w-32" type="number" min="1" bind:value={maxUploadMiB} placeholder={String(Math.round(settings.defaults.max_upload_bytes / MIB))} aria-invalid={errorsOf('max_upload_bytes').length > 0} data-testid="docop-max-upload" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: sizes(settings.defaults.max_upload_bytes) })}</span>
					{#each errorsOf('max_upload_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.quota')}</span>
					<Input class="w-32" type="number" min="0" step="any" bind:value={quotaGiB} placeholder={gib(settings.defaults.default_quota_bytes)} aria-invalid={errorsOf('default_quota_bytes').length > 0} data-testid="docop-quota" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: sizes(settings.defaults.default_quota_bytes) })}</span>
					{#each errorsOf('default_quota_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				<label class="block text-sm">
					<span class="mb-1 block font-medium">{t('docop.retention')}</span>
					<Input class="w-32" type="number" min="0" max="100" bind:value={retention} placeholder={String(settings.defaults.default_retention_years)} aria-invalid={errorsOf('default_retention_years').length > 0} data-testid="docop-retention" />
					<span class="text-muted-foreground mt-1 block text-xs">{t('docop.default', { value: settings.defaults.default_retention_years })}</span>
					{#each errorsOf('default_retention_years') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
				</label>
				<div class="flex flex-wrap items-center gap-3">
					<Button type="submit" disabled={saving} data-testid="docop-save">{t('docop.save')}</Button>
					{#if saved}<span role="status" class="text-sm" data-testid="docop-saved">{t('docop.saved')}</span>{/if}
				</div>
			</form>

			{#if settings.tenants.length > 0}
				<div>
					<h3 class="mb-2 text-sm font-medium">{t('docop.tenants')}</h3>
					<ul class="divide-y" data-testid="docop-tenants">
						{#each settings.tenants as row (row.id)}
							<li class="flex flex-wrap items-end justify-between gap-3 py-3" data-tenant={row.id}>
								<label class="block text-sm">
									<span class="mb-1 block">{t('docop.tenantQuota', { tenant: row.name })}</span>
									<Input class="w-32" type="number" min="0" step="any" bind:value={tenantQuota[row.id]} placeholder={gib(settings.default_quota_bytes ?? settings.defaults.default_quota_bytes)} aria-invalid={errorsOf(`quota:${row.id}`).length > 0} data-testid={`docop-tenant-quota-${row.id}`} />
									<span class="text-muted-foreground mt-1 block text-xs">
										{t('docop.tenantDefault', { value: sizes(settings.default_quota_bytes ?? settings.defaults.default_quota_bytes) })}
										· {t('docop.tenantUsed', { used: sizes(row.used_bytes) })}
									</span>
									{#each errorsOf(`quota:${row.id}`) as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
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
