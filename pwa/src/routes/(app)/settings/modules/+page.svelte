<script lang="ts">
	import { operatorApi, tenantApi, type InstalledModule } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import OperatorDocumentSettings from '#lib/components/app/OperatorDocumentSettings.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import { moduleAbout, moduleLabel } from '#lib/modules/label';
	import { registry } from '#lib/modules/registry';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import { onMount } from 'svelte';

	let error = $state<string | null>(null);
	let busy = $state<string | null>(null);

	const canManage = $derived(workspace.can('tenant.module.manage'));
	const items = $derived(workspace.modules?.items ?? []);
	const label = moduleLabel;
	const hasManifest = (key: string) => registry.some((m) => m.key === key);

	// Operator part (WP-ST5): switches a module for the whole installation; the backend enforces the operator right.
	const isOperator = $derived(session.current?.user.is_operator ?? false);
	let installation = $state<InstalledModule[]>([]);
	let installationError = $state<string | null>(null);
	let installationBusy = $state(false);
	let confirmKey = $state<string | null>(null);

	async function loadInstallation() {
		try {
			installation = (await operatorApi.modules()).items;
		} catch (e) {
			installationError = errorMessage(e);
		}
	}
	onMount(() => {
		if (isOperator) void loadInstallation();
	});

	async function setInstalled(key: string, enabled: boolean) {
		installationBusy = true;
		installationError = null;
		try {
			await operatorApi.setInstalled(key, enabled);
		} catch (e) {
			installationError = errorMessage(e);
		} finally {
			confirmKey = null;
			await Promise.all([loadInstallation(), workspace.refreshModules()]);
			installationBusy = false;
		}
	}

	async function toggle(key: string, enabled: boolean) {
		const tenant = workspace.activeId;
		if (!tenant) return;
		busy = key;
		error = null;
		try {
			await tenantApi.setModule(tenant, key, enabled);
		} catch (e) {
			error = errorMessage(e);
		} finally {
			// Always re-read: a conflict (module_requires, module_required_by) means the shown state may be stale.
			await workspace.refreshModules();
			busy = null;
		}
	}
</script>

<svelte:head><title>{t('settings.modules')} · {t('app.name')}</title></svelte:head>

{#if workspace.error}
	<!-- the shell reports the failed load -->
{:else if !canManage && !isOperator}
	<Alert.Root data-testid="modules-forbidden"><Alert.Description>{t('error.forbidden')}</Alert.Description></Alert.Root>
{:else if canManage}
	<Card.Root>
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('modules.title')}</h2></Card.Title>
			<Card.Description>{t('modules.description', { tenant: workspace.detail?.name ?? '' })}</Card.Description>
		</Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={error} />
			{#if items.length === 0}
				<p class="text-muted-foreground text-sm">{t('modules.none')}</p>
			{/if}
			<ul class="divide-y" data-testid="module-list">
				{#each items as item (item.key)}
					<li class="flex flex-wrap items-center justify-between gap-2 py-3" data-module={item.key} data-enabled={item.enabled}>
						<div class="min-w-0 flex-1 basis-60">
							<div class="font-medium">{label(item.key)}</div>
							{#if moduleAbout(item.key)}<p class="text-sm">{moduleAbout(item.key)}</p>{/if}
							<div class="text-muted-foreground text-xs">
								{#if !item.installed}
									{t('modules.notInstalled')}
								{:else if item.effective}
									{t('modules.stateOn')}
								{:else if item.enabled}
									{t('modules.stateWaiting')}
								{:else}
									{t('modules.stateOff')}
								{/if}
								{#if item.requires.length > 0}· {t('modules.requires', { modules: item.requires.map(label).join(', ') })}{/if}
								{#if !hasManifest(item.key)}· {t('modules.apiOnly')}{/if}
							</div>
						</div>
						<Button
							variant={item.enabled ? 'outline' : 'default'}
							size="sm"
							disabled={busy !== null || !item.installed}
							aria-pressed={item.enabled}
							onclick={() => toggle(item.key, !item.enabled)}
							data-testid={`module-toggle-${item.key}`}
						>
							{item.enabled ? t('modules.disable') : t('modules.enable')}
						</Button>
					</li>
				{/each}
			</ul>
			{#if workspace.navigation.unavailable.length > 0}
				<p class="text-muted-foreground text-sm" data-testid="modules-api-only">
					{t('modules.apiOnlyList', { modules: workspace.navigation.unavailable.join(', ') })}
				</p>
			{/if}
		</Card.Content>
	</Card.Root>
{/if}

{#if isOperator}
	<Card.Root class={canManage ? 'mt-4' : ''} data-testid="installation-modules">
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('installation.title')}</h2></Card.Title>
			<Card.Description>{t('installation.description')}</Card.Description>
		</Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={installationError} />
			<ul class="divide-y">
				{#each installation as item (item.key)}
					<li class="flex flex-wrap items-center justify-between gap-2 py-3" data-installation={item.key}>
						<div class="min-w-0 flex-1 basis-60">
							<div class="font-medium">{label(item.key)}</div>
							{#if moduleAbout(item.key)}<p class="text-sm">{moduleAbout(item.key)}</p>{/if}
							<div class="text-muted-foreground text-xs">{item.installed ? t('installation.on') : t('installation.off')}</div>
						</div>
						<Button
							variant={item.installed ? 'outline' : 'default'}
							size="sm"
							disabled={installationBusy}
							aria-pressed={item.installed}
							onclick={() => (item.installed ? (confirmKey = item.key) : setInstalled(item.key, true))}
							data-testid={`installation-toggle-${item.key}`}
						>
							{item.installed ? t('modules.disable') : t('modules.enable')}
						</Button>
					</li>
				{/each}
			</ul>
		</Card.Content>
	</Card.Root>

	<OperatorDocumentSettings class="mt-4" />

	<ConfirmDialog
		open={confirmKey !== null}
		title={t('installation.confirmTitle', { module: confirmKey ? label(confirmKey) : '' })}
		confirmLabel={t('modules.disable')}
		busy={installationBusy}
		destructive
		testid="installation-confirm"
		onconfirm={() => confirmKey && setInstalled(confirmKey, false)}
		oncancel={() => (confirmKey = null)}
	>
		<p>{t('installation.confirmText')}</p>
	</ConfirmDialog>
{/if}
