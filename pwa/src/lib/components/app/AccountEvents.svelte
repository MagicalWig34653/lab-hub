<script lang="ts">
	import { onMount } from 'svelte';
	import { meApi, type AccountEvent } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import * as Card from '#lib/components/ui/card';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, t, type MessageKey } from '#lib/i18n/index.svelte';

	/** Card 093FA4B6: whatever the operator did to this account, above all a new sign-in link, is visible to its owner. */
	let events = $state<AccountEvent[]>([]);
	let error = $state<string | null>(null);

	async function load() {
		try {
			events = (await meApi.accountEvents()).items;
			error = null;
		} catch (e) {
			error = errorMessage(e);
		}
	}
	onMount(() => void load());
</script>

{#if error || events.length > 0}
	<Card.Root data-testid="account-events">
		<Card.Header>
			<Card.Title><h2 class="panel-title">{t('accountEvents.title')}</h2></Card.Title>
			<Card.Description>{t('accountEvents.text')}</Card.Description>
		</Card.Header>
		<Card.Content>
			<ErrorBanner message={error} onRetry={load} />
			<ul class="divide-y">
				{#each events as event, index (index)}
					<li class="flex flex-wrap items-baseline justify-between gap-x-4 py-2 text-sm">
						<span>{t(`accountEvents.${event.action}` as MessageKey)}</span>
						<span class="text-muted-foreground text-xs">{formatDateTime(event.at, i18n.locale)}</span>
					</li>
				{/each}
			</ul>
		</Card.Content>
	</Card.Root>
{/if}
