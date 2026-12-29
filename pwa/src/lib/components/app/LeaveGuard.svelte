<script lang="ts" module>
	/** Set by the page right before it leaves on purpose (after saving or deleting). */
	export class Leave {
		free = false;
	}
</script>

<script lang="ts">
	import { beforeNavigate, goto } from '$app/navigation';
	import { t } from '#lib/i18n/index.svelte';
	import ConfirmDialog from './ConfirmDialog.svelte';

	/** Unsaved input is never dropped without asking; closing the tab gets the browser's own question. */
	let { dirty, leave, testid = 'leave' }: { dirty: boolean; leave: Leave; testid?: string } = $props();
	let target = $state<URL | null>(null);

	beforeNavigate((navigation) => {
		if (leave.free || !dirty) return;
		navigation.cancel();
		if (!navigation.willUnload && navigation.to) target = navigation.to.url;
	});
	async function confirm() {
		const url = target!;
		leave.free = true;
		target = null;
		await goto(url);
	}
</script>

<ConfirmDialog open={target !== null} title={t('leave.title')} confirmLabel={t('leave.confirm')} cancelLabel={t('leave.cancel')} destructive {testid} onconfirm={confirm} oncancel={() => (target = null)}>
	<p>{t('leave.text')}</p>
</ConfirmDialog>
