<script lang="ts">
	import { onMount } from 'svelte';
	import { webhookApi, type WebhookDelivery } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import { formatDateTime } from '#lib/format';
	import { i18n, t } from '#lib/i18n/index.svelte';
	import { deliveryReason, deliveryStatus, eventLabel } from './webhooks';

	let { tenant, id, active }: { tenant: string; id: string; active: boolean } = $props();
	let items = $state<WebhookDelivery[]>([]);
	let loading = $state(true);
	let failed = $state(false);

	async function load() {
		loading = true;
		failed = false;
		try {
			items = (await webhookApi.deliveries(tenant, id)).items;
		} catch {
			failed = true;
		} finally {
			loading = false;
		}
	}
	onMount(() => void load());
</script>

<div class="mt-5 border-t pt-4" aria-busy={loading}>
	<h3 class="font-semibold">{t('webhooks.history')}</h3>
	{#if loading}
		<span class="sr-only" role="status">{t('common.loading')}</span>
		<div class="bg-muted mt-3 h-12 animate-pulse rounded-lg motion-reduce:animate-none" aria-hidden="true"></div>
	{:else if failed}
		<div class="mt-3"><ErrorBanner message={t('webhooks.historyFailed')} /></div>
		<Button variant="outline" type="button" onclick={load}>{t('common.retry')}</Button>
	{:else if !items.length}
		<p class="text-muted-foreground mt-2 text-sm">{t('webhooks.historyEmpty')}</p>
	{:else}
		<ul class="divide-y">
			{#each items as item (item.id)}
				{@const date = item.delivered_at ?? item.created_at}
				<li class="space-y-1 py-3 last:pb-0 text-sm">
					<div class="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
						<p class="font-medium">{t(eventLabel(item.event_type), { type: item.event_type })}</p>
						<p class="font-semibold" class:text-destructive={item.state === 'failed'} class:text-warning-ink={item.state === 'pending'}>
							{t(item.state === 'pending' && !active ? 'webhooks.state.paused' : deliveryStatus(item))}
						</p>
					</div>
					<p class="text-muted-foreground">
						<time datetime={date}>{formatDateTime(date, i18n.locale)}</time>
						· {t(item.attempts === 0 ? 'webhooks.noAttempts' : item.attempts === 1 ? 'webhooks.oneAttempt' : 'webhooks.attempts', { count: item.attempts })}
						{#if active && item.state === 'pending' && item.last_error && item.next_attempt_at}
							· {t('webhooks.nextAttempt', { date: formatDateTime(item.next_attempt_at, i18n.locale) })}
						{/if}
					</p>
					{#if item.last_error}
						<p class="text-muted-foreground">{t(deliveryReason(item))}</p>
					{/if}
					{#if item.state === 'failed' && item.last_error !== 'creator_left'}
						<p class="text-muted-foreground">{t('webhooks.delivery.checkTarget')}</p>
					{/if}
				</li>
			{/each}
		</ul>
	{/if}
</div>
