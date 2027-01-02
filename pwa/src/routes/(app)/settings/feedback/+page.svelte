<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { onMount } from 'svelte';
	import { ApiError, feedbackApi, type FeedbackStatus } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import FormField from '#lib/components/app/FormField.svelte';
	import LoadError from '#lib/components/app/LoadError.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { feedback } from '#lib/feedback.svelte';
	import { errorMessage, t, tx } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';

	// Card E0C68776: where feedback goes. Todolino sends the operator back here with `code` and `state`.
	const isOperator = $derived(session.current?.user.is_operator ?? false);
	let status = $state.raw<FeedbackStatus | null>(null);
	let loadError = $state<string | null>(null);
	let error = $state<string | null>(null);
	let addressError = $state<string | undefined>();
	let address = $state('');
	let project = $state('');
	let busy = $state(false);
	let saved = $state(false);
	let removing = $state(false);
	let removeError = $state<string | null>(null);

	const needsAddress = $derived(!!status && (!status.connected || status.ended));
	const stage = $derived(
		!status?.connected ? 'off' : status.ended ? 'ended' : status.unreachable ? 'unreachable' : status.project ? 'on' : status.projects.length ? 'choose' : 'none'
	);

	function take(next: FeedbackStatus) {
		status = next;
		address = next.address ?? address;
		project = next.project?.id ?? '';
		// the button in the header follows at once
		void feedback.look();
	}

	async function load() {
		loadError = null;
		try {
			take(await feedbackApi.status());
		} catch (e) {
			loadError = errorMessage(e);
		}
	}

	onMount(async () => {
		if (!isOperator) return;
		const { searchParams } = page.url;
		const code = searchParams.get('code');
		const ticket = searchParams.get('state');
		const refused = searchParams.has('error');
		// neither stays in the address bar or the history
		if (code || ticket || refused) await goto('/settings/feedback', { replaceState: true });
		if (code && ticket) {
			try {
				take(await feedbackApi.finish(code, ticket));
				return;
			} catch {
				error = t('fbset.connectFailed');
			}
		} else if (refused) error = t('fbset.connectFailed');
		await load();
	});

	async function connect(event: SubmitEvent) {
		event.preventDefault();
		addressError = undefined;
		error = null;
		busy = true;
		try {
			const { url } = await feedbackApi.connect(address.trim());
			window.location.assign(url);
		} catch (e) {
			busy = false;
			const code = e instanceof ApiError ? e.fieldErrors.find((entry) => entry.field === 'address')?.code : undefined;
			if (code) {
				addressError = tx(`fbset.address.${code}`);
				document.getElementById('feedback-address')?.focus();
			} else error = errorMessage(e);
		}
	}

	async function choose(event: SubmitEvent) {
		event.preventDefault();
		error = null;
		saved = false;
		busy = true;
		try {
			take(await feedbackApi.choose(project));
			saved = true;
		} catch (e) {
			error = errorMessage(e);
		} finally {
			busy = false;
		}
	}

	async function disconnect() {
		removeError = null;
		busy = true;
		try {
			await feedbackApi.disconnect();
			removing = false;
			saved = false;
			await load();
		} catch (e) {
			removeError = errorMessage(e);
		} finally {
			busy = false;
		}
	}
</script>

{#if !isOperator}
	<p class="text-sm" data-testid="feedback-not-operator">{t('fbset.operatorOnly')}</p>
{:else if loadError}
	<LoadError title={t('fbset.loadFailed')} text={loadError} testid="feedback-status-error" onretry={load} />
{:else if !status}
	<div role="status">
		<span class="sr-only">{t('fbset.loading')}</span>
		<div class="bg-muted h-64 animate-pulse rounded-xl motion-reduce:animate-none" aria-hidden="true"></div>
	</div>
{:else}
	<ErrorBanner message={error} />
	<Card.Root>
		<Card.Header><Card.Title><h2 class="panel-title">{t('fbset.title')}</h2></Card.Title></Card.Header>
		<Card.Content>
			<div class="space-y-5">
				<div role="status" class="space-y-1 text-sm" data-testid="feedback-state" data-state={stage}>
					<p class="font-semibold {stage === 'ended' || stage === 'unreachable' ? 'text-destructive' : ''}">{t(`fbset.state.${stage}`)}</p>
					<p>{t(`fbset.stateText.${stage}`, { project: status.project?.name ?? '' })}</p>
				</div>
				{#if stage === 'unreachable'}
					<Button type="button" variant="outline" onclick={load} data-testid="feedback-check">{t('common.retry')}</Button>
				{/if}

				{#if status.connected && !status.ended}
					<p class="text-sm break-words"><span class="text-muted-foreground">{t('fbset.connectedTo')}</span> <span class="font-medium">{status.address}</span></p>
					{#if status.projects.length}
						<form class="space-y-3" onsubmit={choose}>
							<FormField id="feedback-project" label={t('fbset.project')}>
								{#snippet children({ id })}
									<select {id} class="border-input bg-background h-11 w-full max-w-md rounded-md border px-3 text-sm" bind:value={project} onchange={() => (saved = false)} data-testid="feedback-project">
										<option value="" disabled>{t('fbset.projectNone')}</option>
										{#each status?.projects ?? [] as entry (entry.id)}<option value={entry.id}>{entry.name}</option>{/each}
									</select>
								{/snippet}
							</FormField>
							<div class="flex flex-wrap items-center gap-3">
								<Button type="submit" disabled={busy || !project || project === status.project?.id} data-testid="feedback-project-save">{t('fbset.projectSave')}</Button>
								{#if saved}<span role="status" class="text-sm" data-testid="feedback-project-saved">{t('fbset.projectSaved')}</span>{/if}
							</div>
						</form>
					{/if}
				{/if}

				{#if needsAddress}
					<form class="space-y-3" novalidate onsubmit={connect}>
						<FormField id="feedback-address" label={t('fbset.address')} hint={t('fbset.addressHint')} error={addressError} bind:value={address} inputmode="url" autocomplete="off" autocapitalize="none" spellcheck={false} maxlength={300} required testid="feedback-address" />
						<Button type="submit" disabled={busy} data-testid="feedback-connect">{t('fbset.connect')}</Button>
						<p class="text-muted-foreground text-xs">{t('fbset.rights')}</p>
					</form>
				{/if}

				{#if status.connected}
					<div class="border-t pt-4">
						<Button type="button" variant="outline" disabled={busy} onclick={() => (removing = true)} data-testid="feedback-disconnect">{t('fbset.disconnect')}</Button>
					</div>
				{/if}
			</div>
		</Card.Content>
	</Card.Root>
	<ConfirmDialog
		open={removing}
		title={t('fbset.disconnectTitle')}
		confirmLabel={t('fbset.disconnect')}
		cancelLabel={t('common.cancel')}
		destructive
		{busy}
		error={removeError}
		testid="feedback-disconnect-confirm"
		onconfirm={disconnect}
		oncancel={() => (removing = false)}
	>
		<p>{t('fbset.disconnectText')}</p>
	</ConfirmDialog>
{/if}
