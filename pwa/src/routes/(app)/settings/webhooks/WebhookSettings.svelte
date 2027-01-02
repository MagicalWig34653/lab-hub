<script lang="ts">
	import { onMount, tick } from 'svelte';
	import Plus from '@lucide/svelte/icons/plus';
	import { ApiError, webhookApi, type Webhook } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { t } from '#lib/i18n/index.svelte';
	import WebhookDeliveries from './WebhookDeliveries.svelte';
	import WebhookLoading from './WebhookLoading.svelte';
	import { eventLabel } from './webhooks';

	let { tenant, canManage }: { tenant: string; canManage: boolean } = $props();
	let items = $state<Webhook[]>([]);
	let eventTypes = $state<string[]>([]);
	let history = $state<string | null>(null);
	let loading = $state(true);
	let listFailed = $state(false);
	let removed = $state(false);

	let dialog = $state<HTMLDialogElement | null>(null);
	let addressInput = $state<HTMLInputElement | null>(null);
	let eventsFieldset = $state<HTMLFieldSetElement | null>(null);
	let copyButton = $state<HTMLButtonElement | null>(null);
	let connectButton = $state<HTMLButtonElement | null>(null);
	let url = $state('');
	let selected = $state<string[]>([]);
	let creating = $state(false);
	let addressError = $state<string | null>(null);
	let eventError = $state(false);
	let createError = $state<string | null>(null);
	let secret = $state<string | null>(null);
	let copied = $state<'ok' | 'failed' | null>(null);

	let removing = $state<Webhook | null>(null);
	let deleting = $state(false);
	let deleteError = $state<string | null>(null);

	async function load() {
		loading = true;
		listFailed = false;
		try {
			const list = await webhookApi.list(tenant);
			items = list.items;
			eventTypes = list.event_types;
		} catch {
			listFailed = true;
		} finally {
			loading = false;
		}
	}
	onMount(() => void load());

	function openCreate() {
		removed = false;
		url = '';
		selected = [];
		addressError = null;
		eventError = false;
		createError = null;
		dialog?.showModal();
		addressInput?.focus();
	}

	function closeCreate() {
		secret = null;
		copied = null;
		dialog?.close();
	}

	async function create(event: SubmitEvent) {
		event.preventDefault();
		if (creating) return;
		addressError = addressInput?.validity.valid ? null : t('webhooks.addressInvalid');
		eventError = selected.length === 0;
		createError = null;
		if (addressError) {
			addressInput?.focus();
			return;
		}
		if (eventError) {
			eventsFieldset?.querySelector('input')?.focus();
			return;
		}

		creating = true;
		try {
			const result = await webhookApi.create(tenant, { url: url.trim(), event_types: selected });
			secret = result.secret;
			void load();
			await tick();
			copyButton?.focus();
		} catch (error) {
			const field = error instanceof ApiError ? error.fieldErrors.find((entry) => entry.field === 'url') : undefined;
			if (field?.code === 'secret_key_missing') createError = t('webhooks.keyMissing');
			else if (field?.code === 'https_required') addressError = t('webhooks.httpsRequired');
			else if (field?.code === 'target_not_allowed') addressError = t('webhooks.addressBlocked');
			else if (field?.code === 'local_network_blocked') addressError = t('webhooks.localNetworkBlocked');
			else if (field) addressError = t('webhooks.addressInvalid');
			else if (error instanceof ApiError && (error.status === 0 || error.status >= 500)) {
				createError = t('webhooks.createUncertain');
				void load();
			} else createError = t('webhooks.createFailed');
		} finally {
			creating = false;
			if (addressError) {
				await tick();
				addressInput?.focus();
			}
		}
	}

	async function copySecret() {
		const value = secret;
		if (!value) return;
		try {
			await navigator.clipboard.writeText(value);
			if (secret === value) copied = 'ok';
		} catch {
			if (secret === value) copied = 'failed';
		}
	}

	function askDelete(item: Webhook) {
		removed = false;
		deleteError = null;
		removing = item;
	}

	async function remove() {
		if (!removing || deleting) return;
		const id = removing.id;
		deleting = true;
		try {
			await webhookApi.remove(tenant, id);
		} catch {
			// A lost response can follow a successful deletion. Confirm against a fresh list.
			await load();
			if (listFailed || items.some((item) => item.id === id)) {
				deleteError = t('webhooks.removeFailed');
				deleting = false;
				return;
			}
		}
		items = items.filter((item) => item.id !== id);
		if (history === id) history = null;
		removing = null;
		deleting = false;
		removed = true;
		await tick();
		connectButton?.focus();
	}
</script>

<svelte:window onpagehide={() => { if (secret) closeCreate(); }} />

<PageHeader title={t('settings.webhooks')} lead={t('settings.lead.webhooks')}>
	{#snippet actions()}
		{#if canManage && eventTypes.length}
			<Button bind:ref={connectButton} type="button" class="min-h-11" disabled={listFailed} onclick={openCreate}>
				<Plus class="size-4" aria-hidden="true" />{t('webhooks.add')}
			</Button>
		{/if}
	{/snippet}
</PageHeader>

{#if removed}<p class="mb-3 text-sm" role="status">{t('webhooks.removed')}</p>{/if}
{#if listFailed}
	<ErrorBanner message={t('webhooks.loadFailed')} />
	<Button type="button" variant="outline" class="mb-4" onclick={load}>{t('common.retry')}</Button>
{/if}

{#if loading && !items.length}
	<WebhookLoading />
{:else if !listFailed && !items.length}
	<Card.Root>
		<Card.Content class="space-y-1 py-2 text-center text-sm">
			<p class="font-semibold">{t('webhooks.empty')}</p>
			<p class="text-muted-foreground">{t(canManage && !eventTypes.length ? 'webhooks.noEvents' : 'webhooks.emptyHint')}</p>
		</Card.Content>
	</Card.Root>
{:else}
	<ul class="space-y-4">
		{#each items as item (item.id)}
			{@const expanded = history === item.id}
			<li>
				<Card.Root>
					<Card.Content>
						<div class="flex flex-wrap items-center justify-between gap-3">
							<div class="min-w-0 max-w-full">
								<h2 class="panel-title [overflow-wrap:anywhere]">{#each item.url.split(/(?<=[/?&#])/u) as part}{part}<wbr />{/each}</h2>
								<p class="text-muted-foreground mt-1 text-sm">
									{item.event_types.map((type) => t(eventLabel(type), { type })).join(' · ')}
								</p>
							</div>
							<div class="flex flex-wrap gap-2">
								<Button type="button" variant="outline" class="min-h-11" aria-expanded={expanded} aria-controls={`webhook-history-${item.id}`}
									onclick={() => (history = expanded ? null : item.id)}>
									{t(expanded ? 'webhooks.hideHistory' : 'webhooks.showHistory')}
								</Button>
								{#if canManage}
									<Button type="button" variant="outline" class="text-destructive min-h-11"
										aria-label={`${t('webhooks.remove')} · ${item.url}`} onclick={() => askDelete(item)}>
										{t('webhooks.remove')}
									</Button>
								{/if}
							</div>
						</div>
						{#if item.active === false}<p class="text-warning-ink mt-3 text-sm">{t('webhooks.inactive')}</p>{/if}
						<div id={`webhook-history-${item.id}`} hidden={!expanded}>
							{#if expanded}<WebhookDeliveries {tenant} id={item.id} active={item.active !== false} />{/if}
						</div>
					</Card.Content>
				</Card.Root>
			</li>
		{/each}
	</ul>
{/if}

{#if canManage}
	<dialog bind:this={dialog} aria-labelledby="webhook-dialog-title"
		class="bg-card text-foreground m-auto max-h-[calc(100dvh-2rem)] w-[min(32rem,calc(100vw-2rem))] overflow-auto rounded-lg border p-5 shadow-lg backdrop:bg-black/50"
		oncancel={(event) => {
			event.preventDefault();
			if (!creating && !secret) closeCreate();
		}}
		onkeydown={(event) => {
			if ((creating || secret) && event.key === 'Escape') event.preventDefault();
		}}>
		{#if secret}
			<h2 id="webhook-dialog-title" class="panel-title mb-2">{t('webhooks.secretTitle')}</h2>
			<p class="text-muted-foreground mb-2 text-sm">{t('webhooks.secretUse')}</p>
			<p class="text-sm font-semibold">{t('webhooks.secretOnce')}</p>
			<code class="bg-muted my-4 block rounded-lg border p-3 text-sm select-all [overflow-wrap:anywhere]">{secret}</code>
			{#if copied === 'ok'}<p role="status" class="mb-3 text-sm">{t('webhooks.copied')}</p>{/if}
			{#if copied === 'failed'}<p role="alert" class="text-destructive mb-3 text-sm">{t('webhooks.copyFailed')}</p>{/if}
			<div class="flex flex-wrap justify-end gap-2">
				<Button bind:ref={copyButton} type="button" variant="outline" class="min-h-11" onclick={copySecret}>{t('webhooks.copy')}</Button>
				<Button type="button" class="min-h-11" onclick={closeCreate}>{t('webhooks.done')}</Button>
			</div>
		{:else}
			<h2 id="webhook-dialog-title" class="panel-title mb-2">{t('webhooks.add')}</h2>
			<p class="text-muted-foreground mb-4 text-sm">{t('webhooks.share')}</p>
			<form class="space-y-4 text-sm" novalidate onsubmit={create}>
				<div class="space-y-1.5">
					<label class="font-medium" for="webhook-address">{t('webhooks.address')}</label>
					<Input bind:ref={addressInput} bind:value={url} id="webhook-address" type="url" required disabled={creating} oninput={() => (addressError = null)}
						placeholder="https://…" aria-invalid={!!addressError} aria-describedby={addressError ? 'webhook-address-error' : undefined} />
					{#if addressError}<p id="webhook-address-error" role="alert" class="text-destructive">{addressError}</p>{/if}
				</div>
				<fieldset bind:this={eventsFieldset} disabled={creating} aria-describedby={eventError ? 'webhook-events-error' : undefined}>
					<legend class="font-medium">{t('webhooks.events')}</legend>
					{#each eventTypes as type (type)}
						<label class="flex min-h-11 items-center gap-2">
							<input type="checkbox" class="size-4 shrink-0" value={type} bind:group={selected} onchange={() => (eventError = false)} />
							{t(eventLabel(type), { type })}
						</label>
					{/each}
					{#if eventError}<p id="webhook-events-error" role="alert" class="text-destructive">{t('webhooks.eventsRequired')}</p>{/if}
				</fieldset>
				<ErrorBanner message={createError} />
				<div class="flex flex-wrap justify-end gap-2">
					<Button type="button" variant="outline" class="min-h-11" disabled={creating} onclick={closeCreate}>{t('common.cancel')}</Button>
					<Button type="submit" class="min-h-11" disabled={creating} working={creating} failed={!!addressError || !!createError}>{t('webhooks.connect')}</Button>
				</div>
			</form>
		{/if}
	</dialog>

	<ConfirmDialog open={removing !== null} title={t('webhooks.removeTitle')} confirmLabel={t('webhooks.removeConfirm')}
		destructive busy={deleting} error={deleteError} testid="webhook-remove" onconfirm={remove} oncancel={() => (removing = null)}>
		<p class="[overflow-wrap:anywhere]">{t('webhooks.removeText', { url: removing?.url ?? '' })}</p>
	</ConfirmDialog>
{/if}
