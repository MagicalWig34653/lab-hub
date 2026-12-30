<script lang="ts">
	import './layout.css';
	import { onMount } from 'svelte';
	import UpdateNotice from '#lib/components/app/UpdateNotice.svelte';
	import OfflineScreen from '#lib/components/app/OfflineScreen.svelte';
	import { OFFLINE_MARKER } from '#lib/pwa/core';
	import { theme } from '#lib/theme/theme.svelte';
	import { i18n } from '#lib/i18n/index.svelte';

	let { children } = $props();

	// The service worker marks the shell it serves without network. Looked at once: losing the network later
	// must not throw away what somebody is typing.
	const startedOffline = !!document.querySelector(OFFLINE_MARKER);

	onMount(() => {
		document.getElementById('boot')?.remove();
		return theme.init();
	});

	$effect(() => {
		document.documentElement.lang = i18n.locale;
	});
</script>

{#if startedOffline}
	<OfflineScreen />
{:else}
	{@render children()}
{/if}
<UpdateNotice />
