<script lang="ts">
	import { page } from '$app/state';
	import { deviceApi } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import PageHeader from '#lib/components/app/PageHeader.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { errorMessage, t } from '#lib/i18n/index.svelte';
	import { moduleLabel } from '#lib/modules/label';
	import { workspace } from '#lib/workspace.svelte';

	// WP-AB1: a module app opens this page in the system browser (PKCE, RFC 8252). The signed-in user picks the tenant and confirms;
	// the hub issues a one-time code and we send the browser back to the app. The app exchanges code + verifier for its device token.
	// The hub checks every parameter again (redirect_uri scheme, challenge format, module, membership); here we only reject obvious gaps.
	const params = page.url.searchParams;
	const request = {
		module: params.get('module') ?? '',
		code_challenge: params.get('code_challenge') ?? '',
		code_challenge_method: params.get('code_challenge_method') ?? '',
		redirect_uri: params.get('redirect_uri') ?? '',
		device_name: (params.get('device_name') ?? '').trim(),
		state: params.get('state')
	};
	const valid =
		/^[a-z][a-z0-9]{0,31}$/.test(request.module) &&
		/^[A-Za-z0-9_-]{43}$/.test(request.code_challenge) &&
		request.code_challenge_method === 'S256' &&
		request.redirect_uri.length > 0 &&
		request.device_name.length > 0 &&
		request.device_name.length <= 80;

	let tenant = $state(workspace.activeId ?? workspace.memberships[0]?.tenant_id ?? '');
	let phase = $state<'ask' | 'busy' | 'done' | 'denied'>('ask');
	let error = $state<string | null>(null);

	async function allow() {
		phase = 'busy';
		error = null;
		try {
			const code = await deviceApi.createCode({ ...request, code_challenge_method: 'S256', tenant_id: tenant });
			phase = 'done';
			window.location.assign(code.redirect_to);
		} catch (e) {
			error = errorMessage(e);
			phase = 'ask';
		}
	}
</script>

<svelte:head><title>{t('appLogin.title')} · {t('app.name')}</title></svelte:head>

<PageHeader title={t('appLogin.title')} />
<Card.Root class="max-w-xl" data-testid="app-login">
	{#if !valid}
		<Card.Content class="pt-6">
			<p data-testid="app-login-invalid">{t('appLogin.invalid')}</p>
		</Card.Content>
	{:else if phase === 'denied'}
		<Card.Content class="pt-6">
			<p data-testid="app-login-denied">{t('appLogin.denied')}</p>
		</Card.Content>
	{:else if phase === 'done'}
		<Card.Content class="pt-6">
			<p data-testid="app-login-done">{t('appLogin.done')}</p>
		</Card.Content>
	{:else}
		<Card.Header>
			<Card.Title>
				<h2 class="panel-title" data-testid="app-login-lead">
					{t('appLogin.lead', { module: moduleLabel(request.module), device: request.device_name })}
				</h2>
			</Card.Title>
			<Card.Description>{t('appLogin.scope', { module: moduleLabel(request.module) })}</Card.Description>
		</Card.Header>
		<Card.Content class="space-y-4">
			<ErrorBanner message={error} />
			<label class="flex flex-col gap-1 text-sm">
				<span class="font-medium">{t('appLogin.tenant')}</span>
				<select
					class="bg-background text-foreground h-9 rounded-lg border px-2 text-sm"
					bind:value={tenant}
					data-testid="app-login-tenant"
				>
					{#each workspace.memberships as membership (membership.tenant_id)}
						<option value={membership.tenant_id}>{membership.name}</option>
					{/each}
				</select>
			</label>
			<div class="flex flex-wrap gap-2">
				<Button working={phase === 'busy'} failed={!!error} onclick={allow} disabled={phase === 'busy' || !tenant} data-testid="app-login-allow">{t('appLogin.allow')}</Button>
				<Button variant="outline" onclick={() => (phase = 'denied')} data-testid="app-login-deny">{t('appLogin.deny')}</Button>
			</div>
		</Card.Content>
	{/if}
</Card.Root>
