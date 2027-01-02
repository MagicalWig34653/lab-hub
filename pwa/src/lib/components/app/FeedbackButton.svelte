<script lang="ts">
	import { page } from '$app/state';
	import MessageSquareText from '@lucide/svelte/icons/message-square-text';
	import { untrack } from 'svelte';
	import { Button } from '#lib/components/ui/button';
	import { feedback } from '#lib/feedback.svelte';
	import { t } from '#lib/i18n/index.svelte';
	import FeedbackSheet from './FeedbackSheet.svelte';

	/** Card E0C68776: on every page in the header, only where the operator has connected Todolino. On a phone only the symbol: the company name keeps its room. */
	let { user }: { user: string } = $props();

	$effect(() => {
		const owner = user;
		untrack(() => {
			if (feedback.owner && feedback.owner !== owner) feedback.forget();
			void feedback.look();
		});
	});
</script>

{#if feedback.ready}
	<Button
		variant="ghost"
		class="h-11 min-w-11 shrink-0 gap-2 text-sm max-sm:w-11 max-sm:px-0"
		aria-label={t('feedback.open')}
		title={t('feedback.open')}
		onclick={() => feedback.begin(user, t('feedback.missingInPicture'))}
		data-testid="feedback-open"
	>
		<MessageSquareText class="size-[18px]" aria-hidden="true" /><span class="max-sm:hidden">{t('feedback.open')}</span>
	</Button>
{/if}
{#if feedback.open && feedback.owner === user}
	<FeedbackSheet path={page.url.pathname} />
{/if}
