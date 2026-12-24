<script lang="ts">
	import { onMount } from 'svelte';
	import { checkApiVersion } from '#lib/api/api-version';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { t } from '#lib/i18n/index.svelte';
	import { shouldAnnounceUpdate } from '#lib/pwa/core';

	// One notice for both reasons to reload: the server speaks another API version (WP-ST5) or a new interface is waiting (WP-F3).
	let mismatch = $state(false);
	let outdated = $state(false); // a new worker waits and this page runs an older build than the server
	let waiting: ServiceWorker | null = null;
	let dismissed = $state(false);
	let registration: ServiceWorkerRegistration | undefined;
	let reloadRequested = false;

	// At start and when the tab becomes visible again (the server may have been updated meanwhile).
	onMount(() => {
		const check = async () => {
			if (document.visibilityState !== 'visible') return;
			registration?.update().catch(() => {}); // offline: nothing to announce
			void compare(); // the server may have moved on while the worker was waiting
			const state = await checkApiVersion();
			if (state !== 'unknown') mismatch = state === 'mismatch';
		};
		void check();
		void register();
		document.addEventListener('visibilitychange', check);
		return () => document.removeEventListener('visibilitychange', check);
	});

	async function register() {
		if (!('serviceWorker' in navigator) || import.meta.env.DEV) return;
		// only a click on the button reloads; never while somebody is typing
		navigator.serviceWorker.addEventListener('controllerchange', () => reloadRequested && location.reload());
		try {
			registration = await navigator.serviceWorker.register('/service-worker.js');
		} catch {
			return; // the app works without it
		}
		const current = registration;
		const announce = (worker: ServiceWorker | null) => {
			// without a controller this is the first installation, not an update
			if (worker && navigator.serviceWorker.controller) {
				waiting = worker;
				dismissed = false;
				void compare();
			}
		};
		announce(current.waiting);
		current.addEventListener('updatefound', () => {
			const worker = current.installing;
			worker?.addEventListener('statechange', () => worker.state === 'installed' && announce(worker));
		});
	}

	async function compare() {
		if (!waiting) return;
		let deployed;
		try {
			deployed = await (await fetch('/version.json', { cache: 'no-store' })).json();
		} catch {
			deployed = undefined;
		}
		outdated = shouldAnnounceUpdate({ revision: __APP_REVISION__, buildDate: __APP_BUILD_DATE__ }, deployed);
	}

	function reload() {
		// `redundant`/`activated`: another tab already switched, a plain reload is enough
		if (waiting?.state === 'installed') {
			reloadRequested = true;
			waiting.postMessage({ type: 'SKIP_WAITING' });
		} else location.reload();
	}
</script>

{#if (mismatch || outdated) && !dismissed}
	<!-- Floats above shell and sign-in pages alike, so neither layout has to make room for it. -->
	<div role="status" class="bg-background fixed inset-x-4 bottom-4 max-md:bottom-18 z-50 mx-auto max-w-xl rounded-lg shadow-lg" data-testid="update-notice">
		<Alert.Root>
			<Alert.Description>
				<p>{mismatch ? t('version.mismatch') : t('update.available')}</p>
				<div class="mt-2 flex gap-2">
					<Button size="sm" onclick={reload}>{t('version.reload')}</Button>
					{#if !mismatch}
						<Button variant="ghost" size="sm" onclick={() => (dismissed = true)}>{t('update.later')}</Button>
					{/if}
				</div>
			</Alert.Description>
		</Alert.Root>
	</div>
{/if}
