<script lang="ts">
	import { onMount } from 'svelte';
	import { meApi, type PasskeyInfo } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import RecoveryCodes from '#lib/components/app/RecoveryCodes.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import AccountEvents from '#lib/components/app/AccountEvents.svelte';
	import { formatDateTime } from '#lib/format';
	import { errorMessage, i18n, removalError, t } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';

	let passkeys = $state<PasskeyInfo[]>([]);
	let name = $state('');
	let pending = $state(false);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	let removing = $state<PasskeyInfo | null>(null);
	let removeBusy = $state(false);
	let removeError = $state<string | null>(null);

	async function load() {
		try {
			passkeys = (await meApi.passkeys()).items;
			loadError = null;
			return passkeys;
		} catch (e) {
			loadError = errorMessage(e);
			return null;
		}
	}
	onMount(() => void load());

	async function add(event: SubmitEvent) {
		event.preventDefault();
		pending = true;
		error = null;
		try {
			await session.addPasskey(name.trim() || t('passkeys.defaultName'));
			name = '';
			await load();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			pending = false;
		}
	}

	function askRemove(passkey: PasskeyInfo) {
		removeError = null;
		removing = passkey;
	}

	async function confirmRemove() {
		const passkey = removing;
		if (!passkey) return;
		removeBusy = true;
		removeError = null;
		try {
			await meApi.revokePasskey(passkey.id);
			removing = null;
			await load();
		} catch (e) {
			// The answer may have been lost after the server did it: the list decides.
			const items = await load();
			const stillListed = items && items.some((item) => item.id === passkey.id);
			if (stillListed === false) removing = null;
			else removeError = removalError(t('removal.passkey', { name: passkey.name }), e, stillListed);
		} finally {
			removeBusy = false;
		}
	}
</script>

<svelte:head><title>{t('settings.security')} · {t('app.name')}</title></svelte:head>

<div class="space-y-6">
	<Card.Root>
		<Card.Header><Card.Title><h2 class="panel-title">{t('passkeys.title')}</h2></Card.Title></Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={loadError} onRetry={load} />
<ErrorBanner message={error} />
			<ul class="divide-y" data-testid="passkey-list">
				{#each passkeys as passkey (passkey.id)}
					<li class="flex flex-wrap items-center justify-between gap-2 py-2">
						<div>
							<div class="font-medium">{passkey.name}</div>
							<div class="text-muted-foreground text-xs">
								{t('passkeys.created', { date: formatDateTime(passkey.created_at, i18n.locale) })}
								·
								{passkey.last_used_at
									? t('passkeys.lastUsed', { date: formatDateTime(passkey.last_used_at, i18n.locale) })
									: t('passkeys.neverUsed')}
							</div>
						</div>
						<Button
							variant="destructive"
							size="sm"
							disabled={passkeys.length <= 1}
							onclick={() => askRemove(passkey)}
							aria-label={t('passkeys.removeNamed', { name: passkey.name })}
						>
							{t('passkeys.remove')}
						</Button>
					</li>
				{/each}
			</ul>
			{#if passkeys.length === 1}
				<p class="text-muted-foreground text-xs">{t('passkeys.lastHint')}</p>
			{/if}
			<form class="flex flex-wrap items-end gap-2" onsubmit={add}>
				<div class="space-y-2">
					<Label for="passkey-name">{t('passkeys.name')}</Label>
					<Input id="passkey-name" maxlength={80} bind:value={name} />
				</div>
				<Button working={pending} failed={!!error} type="submit" disabled={pending} data-testid="passkey-add">{t('passkeys.add')}</Button>
			</form>
		</Card.Content>
	</Card.Root>

	<RecoveryCodes />
	<AccountEvents />
</div>

<ConfirmDialog
	open={removing !== null}
	title={t('passkeys.removeTitle')}
	confirmLabel={t('passkeys.remove')}
	destructive
	busy={removeBusy}
	error={removeError}
	testid="passkey-remove-dialog"
	onconfirm={confirmRemove}
	oncancel={() => (removing = null)}
>
	<p>{t('passkeys.removeText', { name: removing?.name ?? '' })}</p>
</ConfirmDialog>
