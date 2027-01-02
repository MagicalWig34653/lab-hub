<script lang="ts">
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import * as Card from '#lib/components/ui/card';
	import { t } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';
	import WebhookSettings from './WebhookSettings.svelte';
	import WebhookLoading from './WebhookLoading.svelte';
</script>

<svelte:head><title>{t('settings.webhooks')} · {t('app.name')}</title></svelte:head>

{#if workspace.activeId && workspace.can('tenant.webhook.read')}
	{#key workspace.activeId}
		<WebhookSettings tenant={workspace.activeId} canManage={workspace.can('tenant.webhook.manage')} />
	{/key}
{:else}
	<PageHeader title={t('settings.webhooks')} lead={t('settings.lead.webhooks')} />
	{#if workspace.loading}
		<WebhookLoading />
	{:else if workspace.error}
		<ErrorBanner message={workspace.error} />
	{:else}
		<Card.Root>
			<Card.Content class="space-y-2 text-sm">
				<p class="font-medium">{t('webhooks.forbidden')}</p>
				<p class="text-muted-foreground">{t('webhooks.askOwner')}</p>
			</Card.Content>
		</Card.Root>
	{/if}
{/if}
