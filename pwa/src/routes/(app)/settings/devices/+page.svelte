<script lang="ts">
	import { onMount } from 'svelte';
	import { deviceApi, type Device } from '#lib/api/client';
	import ConnectedClients from '#lib/components/app/ConnectedClients.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, t } from '#lib/i18n/index.svelte';
	import { moduleLabel } from '#lib/modules/label';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';

	// WP-AB1: apps signed in with a device token (one per app and device, bound to a module and a tenant).
	let devices = $state<Device[]>([]);
	let loaded = $state(false);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	let confirming = $state<string | null>(null);
	const canReachClientList = $derived(workspace.moduleEffective('dms')
		? workspace.can('dms.document.create')
		: session.current?.user.is_operator);

	async function load() {
		try {
			devices = (await deviceApi.list()).items;
			loadError = null;
		} catch (e) {
			loadError = errorMessage(e);
		} finally {
			loaded = true;
		}
	}
	onMount(() => void load());

	async function revoke(id: string) {
		if (confirming !== id) {
			confirming = id;
			return;
		}
		error = null;
		try {
			await deviceApi.revoke(id);
			confirming = null;
			await load();
		} catch (e) {
			error = errorMessage(e);
		}
	}
</script>

<svelte:head><title>{t('settings.devices')} · {t('app.name')}</title></svelte:head>

<Card.Root>
	<Card.Header>
		<Card.Title><h2 class="panel-title">{t('devices.title')}</h2></Card.Title>
		<Card.Description>{t('devices.description')}</Card.Description>
	</Card.Header>
	<Card.Content class="space-y-4">
		<ErrorBanner message={loadError} onRetry={load} />
<ErrorBanner message={error} />
		{#if loaded && devices.length === 0 && !error && !loadError}
			<p class="text-muted-foreground text-sm" data-testid="device-empty">{t('devices.empty')}</p>
		{/if}
		<ul class="divide-y" data-testid="device-list">
			{#each devices as item (item.id)}
				<li class="flex flex-wrap items-center justify-between gap-2 py-2" data-testid="device-item" data-module={item.module}>
					<div class="min-w-0">
						<div class="truncate font-medium">{item.device_name}</div>
						<div class="text-muted-foreground text-xs">
							{t('devices.scope', { module: moduleLabel(item.module), tenant: item.tenant_name })}
						</div>
						<div class="text-muted-foreground text-xs">
							{t('devices.since', { date: formatDateTime(item.created_at, i18n.locale) })}
							·
							{item.last_used_at ? t('devices.lastUsed', { date: formatDateTime(item.last_used_at, i18n.locale) }) : t('devices.neverUsed')}
							·
							{t('devices.expires', { date: formatDateTime(item.expires_at, i18n.locale) })}
						</div>
					</div>
					<div class="flex items-center gap-2">
						{#if confirming === item.id}
							<Button variant="outline" size="sm" onclick={() => (confirming = null)}>{t('common.cancel')}</Button>
						{/if}
						<Button
							variant={confirming === item.id ? 'destructive' : 'outline'}
							size="sm"
							onclick={() => revoke(item.id)}
							data-testid="device-revoke"
						>
							{confirming === item.id ? t('devices.revokeConfirm') : t('devices.revoke')}
						</Button>
					</div>
				</li>
			{/each}
		</ul>
	</Card.Content>
</Card.Root>

{#if !workspace.loading && !canReachClientList}
	<ConnectedClients />
{/if}
