<script lang="ts">
	import { ApiError, tenantApi, type DmsTenantSettings } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { formatBytes } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	// Card 22D52A15: document settings of the tenant. The owner changes retention, file size and text recognition within the
	// operator's limits; the storage limit is shown only, the operator sets it.
	const MIB = 1024 * 1024;

	const tenant = $derived(workspace.activeId);
	const canRead = $derived(workspace.can('dms.settings.read'));
	const canManage = $derived(workspace.can('dms.settings.manage'));

	let settings = $state<DmsTenantSettings | null>(null);
	let loadError = $state<string | null>(null);
	let saveError = $state<string | null>(null);
	let fieldErrors = $state<{ field: string; code: string }[]>([]);
	let saving = $state(false);
	let saved = $state(false);

	let retention = $state<string | number | null>('');
	let maxUploadMiB = $state<string | number | null>('');
	let ocr = $state(true);

	function fill(s: DmsTenantSettings) {
		settings = s;
		retention = s.own.retention_years === null ? '' : String(s.own.retention_years);
		maxUploadMiB = s.own.max_upload_bytes === null ? '' : String(Math.round(s.own.max_upload_bytes / MIB));
		ocr = s.ocr_enabled;
	}

	async function load() {
		if (!tenant || !canRead) return;
		loadError = null;
		try {
			fill(await tenantApi.dmsSettings(tenant));
		} catch (e) {
			loadError = errorMessage(e);
		}
	}
	$effect(() => {
		void tenant;
		void canRead;
		void load();
	});

	/** Empty field = no own value (the operator value applies); anything else must be a whole number. */
	function number(text: string | number | null | undefined): number | null | undefined {
		// `bind:value` on a number input yields a number (or null when empty)
		const trimmed = String(text ?? '').trim();
		if (trimmed === '') return null;
		const n = Number(trimmed);
		return Number.isInteger(n) ? n : undefined;
	}

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (!tenant || !settings) return;
		saveError = null;
		saved = false;
		fieldErrors = [];
		const years = number(retention);
		const mib = number(maxUploadMiB);
		if (years === undefined || mib === undefined) {
			fieldErrors = [...(years === undefined ? [{ field: 'retention_years', code: 'invalid' }] : []), ...(mib === undefined ? [{ field: 'max_upload_bytes', code: 'invalid' }] : [])];
			return;
		}
		const body: { retention_years: number | null; max_upload_bytes: number | null; ocr_enabled?: boolean } = {
			retention_years: years,
			max_upload_bytes: mib === null ? null : mib * MIB
		};
		if (settings.ocr_allowed && ocr !== settings.ocr_enabled) body.ocr_enabled = ocr;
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
</script>

<svelte:head><title>{t('settings.documents')} · {t('app.name')}</title></svelte:head>

{#if !canRead}
	<Alert.Root data-testid="documents-forbidden"><Alert.Description>{t('error.forbidden')}</Alert.Description></Alert.Root>
{:else}
	<Card.Root data-testid="document-settings">
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('docset.title')}</h2></Card.Title>
			<Card.Description>{t('docset.description', { tenant: workspace.detail?.name ?? '' })}</Card.Description>
		</Card.Header>
		<Card.Content>
			<ErrorBanner message={loadError ?? saveError} />
			{#if !settings && !loadError}
				<p class="text-muted-foreground text-sm" data-testid="document-settings-loading">{t('docset.loading')}</p>
			{:else if settings}
				<form class="space-y-5" novalidate onsubmit={save}>
					<label class="block text-sm">
						<span class="mb-1 block font-medium">{t('docset.retention')}</span>
						<Input class="w-32" type="number" min="0" max="100" bind:value={retention} placeholder={String(settings.retention_default)} disabled={!canManage} aria-invalid={errorsOf('retention_years').length > 0} data-testid="docset-retention" />
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.retentionHint', { value: settings.retention_default })}</span>
						{#each errorsOf('retention_years') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
					</label>

					<label class="block text-sm">
						<span class="mb-1 block font-medium">{t('docset.maxUpload')}</span>
						<Input class="w-32" type="number" min="1" bind:value={maxUploadMiB} placeholder={String(Math.round(settings.max_upload_limit / MIB))} disabled={!canManage} aria-invalid={errorsOf('max_upload_bytes').length > 0} data-testid="docset-max-upload" />
						<span class="text-muted-foreground mt-1 block text-xs">{t('docset.maxUploadHint', { limit: sizes(settings.max_upload_limit) })}</span>
						{#each errorsOf('max_upload_bytes') as message (message)}<span role="alert" class="text-destructive mt-1 block text-xs">{message}</span>{/each}
					</label>

					<div class="text-sm">
						<span class="mb-1 block font-medium">{t('docset.ocr')}</span>
						{#if settings.ocr_allowed}
							<label class="flex items-center gap-2">
								<input type="checkbox" class="size-4" bind:checked={ocr} disabled={!canManage} data-testid="docset-ocr" />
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
						<div class="flex flex-wrap items-center gap-3">
							<Button type="submit" disabled={saving} data-testid="docset-save">{t('docset.save')}</Button>
							{#if saved}<span role="status" class="text-sm" data-testid="docset-saved">{t('docset.saved')}</span>{/if}
						</div>
					{/if}
				</form>
			{/if}
		</Card.Content>
	</Card.Root>
{/if}
