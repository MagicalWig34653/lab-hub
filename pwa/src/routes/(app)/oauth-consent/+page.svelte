<script lang="ts">
	import { page } from '$app/state';
	import { oauthApi, type OAuthConsent } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import { workspace } from '#lib/workspace.svelte';

	// Karte 7D0C2DE4: an AI client (MCP) asked for access; /oauth/authorize sent the browser here. The signed-in person picks the tenant and the
	// access and confirms; the hub answers with the address that leads back to the client (code + state). The hub checks every value again.
	const id = page.url.searchParams.get('request') ?? '';
	const valid = /^[0-9a-fA-F-]{36}$/.test(id);

	let consent = $state<OAuthConsent | null>(null);
	let chosen = $state<Record<string, boolean>>({});
	let tenant = $state(workspace.activeId ?? workspace.memberships[0]?.tenant_id ?? '');
	let phase = $state<'loading' | 'ask' | 'busy' | 'done' | 'denied' | 'gone'>('loading');
	let error = $state<string | null>(null);

	async function load() {
		if (!valid) return (phase = 'gone');
		try {
			consent = await oauthApi.request(id);
			chosen = Object.fromEntries(consent.scopes.map((s) => [s.name, s.selected]));
			phase = 'ask';
		} catch {
			phase = 'gone';
		}
	}
	void load();

	const selected = $derived(Object.entries(chosen).filter(([, on]) => on).map(([name]) => name));

	async function decide(approve: boolean) {
		phase = 'busy';
		error = null;
		try {
			const answer = await oauthApi.decide(id, approve ? { approve, tenant_id: tenant, scopes: selected } : { approve });
			phase = approve ? 'done' : 'denied';
			window.location.assign(answer.redirect_to);
		} catch (e) {
			error = errorMessage(e);
			phase = 'ask';
		}
	}
</script>

<svelte:head><title>{t('oauthConsent.title')} · {t('app.name')}</title></svelte:head>

<PageHeader title={t('oauthConsent.title')} />
<Card.Root class="max-w-xl" data-testid="oauth-consent">
	{#if phase === 'loading'}
		<Card.Content class="pt-6"><p class="text-muted-foreground text-sm">{t('common.loading')}</p></Card.Content>
	{:else if phase === 'gone' || !consent}
		<Card.Content class="pt-6"><p data-testid="oauth-gone">{t(valid ? 'oauthConsent.gone' : 'oauthConsent.invalid')}</p></Card.Content>
	{:else if phase === 'done' || phase === 'denied'}
		<Card.Content class="pt-6"><p data-testid="oauth-done">{t('oauthConsent.done')}</p></Card.Content>
	{:else}
		<Card.Header>
			<Card.Title>
				<h2 class="panel-title" data-testid="oauth-lead">{t('oauthConsent.lead', { client: consent.client_name, host: consent.redirect_host })}</h2>
			</Card.Title>
			<Card.Description>{t('oauthConsent.unverified')}</Card.Description>
		</Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={error} />
			<label class="flex flex-col gap-1 text-sm">
				<span class="font-medium">{t('oauthConsent.tenant')}</span>
				<select class="bg-background text-foreground h-9 rounded-lg border px-2 text-sm" bind:value={tenant} data-testid="oauth-tenant">
					{#each workspace.memberships as membership (membership.tenant_id)}
						<option value={membership.tenant_id}>{membership.name}</option>
					{/each}
				</select>
				<span class="text-muted-foreground text-xs">{t('oauthConsent.tenantHint')}</span>
			</label>
			<fieldset class="space-y-2">
				<legend class="mb-1 text-sm font-medium">{t('oauthConsent.scopes')}</legend>
				{#each consent.scopes as scope (scope.name)}
					<label class="flex items-start gap-2 text-sm">
						<input type="checkbox" class="mt-1" bind:checked={chosen[scope.name]} data-testid={`oauth-scope-${scope.name}`} />
						<span>
							<span class="font-mono text-xs">{scope.name}</span>
							<span class="text-muted-foreground block text-xs">{t(!scope.writes ? 'oauthConsent.reads' : scope.instance ? 'oauthConsent.startsBackup' : 'oauthConsent.writes')}</span>
							{#if scope.instance}<span class="text-muted-foreground block text-xs">{t('oauthConsent.instance')}</span>{/if}
							<span class="text-muted-foreground block text-xs">{t('oauthConsent.tools', { tools: scope.tools.join(', ') })}</span>
						</span>
					</label>
				{/each}
			</fieldset>
			{#if consent.scopes.length === 0}<p class="text-sm" role="status" data-testid="oauth-nothing">{t('oauthConsent.nothing')}</p>
			{:else if selected.length === 0}<p class="text-destructive text-xs" role="status">{t('oauthConsent.noScope')}</p>{/if}
			<div class="flex flex-wrap gap-2">
				<Button onclick={() => decide(true)} disabled={phase === 'busy' || !tenant || selected.length === 0} data-testid="oauth-allow">{t('oauthConsent.allow')}</Button>
				<Button variant="outline" onclick={() => decide(false)} disabled={phase === 'busy'} data-testid="oauth-deny">{t('oauthConsent.deny')}</Button>
			</div>
		</Card.Content>
	{/if}
</Card.Root>
