<script lang="ts">
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { authApi, invitationsApi, type InvitationPreview } from '#lib/api/client';
	import AuthCard from '#lib/components/app/AuthCard.svelte';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import { errorMessage, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { HANDLE_PATTERN } from '#lib/validation';
	import { workspace } from '#lib/workspace.svelte';

	// Card 093FA4B6: one page for every one-time link. It says what the link leads to before anybody decides.
	const token = $derived(page.params.token ?? '');

	let preview = $state<InvitationPreview | null>(null);
	let invalid = $state(false);
	let handle = $state('');
	let displayName = $state('');
	let pending = $state(false);
	let error = $state<string | null>(null);

	const user = $derived(session.current?.kind === 'normal' ? session.current.user : null);
	const company = $derived(preview?.company ?? '');
	const person = $derived(preview?.display_name ?? '');
	const role = $derived(preview?.role ? t(`role.${preview.role}` as MessageKey) : '');

	const title = $derived(
		!preview ? t('invite.title') : preview.kind === 'company' ? t('invite.companyTitle', { company }) : user ? t('users.linkFor', { name: person }) : preview.kind === 'account' ? t('invite.accountTitle', { name: person }) : t('invite.loginTitle')
	);
	const description = $derived(
		!preview
			? undefined
			: preview.kind === 'company'
				? t(user ? 'invite.companyJoin' : 'invite.companyText', { role })
				: user
					? t('invite.otherAccount', { name: user.display_name, person })
					: t(preview.kind === 'account' ? 'invite.description' : 'invite.loginText', { name: person })
	);

	onMount(async () => {
		try {
			if (!session.loaded) await session.refresh();
			preview = await authApi.lookupInvitation(token);
			if (preview.kind === 'account') displayName = preview.display_name ?? '';
		} catch (e) {
			invalid = true;
			error = errorMessage(e);
		}
	});

	async function run(action: () => Promise<void>) {
		pending = true;
		error = null;
		try {
			await action();
		} catch (e) {
			error = errorMessage(e);
		} finally {
			pending = false;
		}
	}

	const register = (event: SubmitEvent) => {
		event.preventDefault();
		void run(async () => {
			await session.acceptInvitation(preview?.kind === 'login' ? { invite_token: token } : { invite_token: token, handle, display_name: displayName });
			await goto('/dashboard');
		});
	};

	const join = () =>
		run(async () => {
			const joined = await invitationsApi.join(token);
			await session.refresh();
			await workspace.switchTo(joined.tenant_id);
			await goto('/dashboard');
		});

	const signOut = () => run(async () => {
			await session.logout();
			await workspace.init();
		});
</script>

<AuthCard {title} {description} {error}>
	{#if !preview}
		{#if invalid}
			<Button href={user ? '/dashboard' : '/login'} variant="outline" class="w-full">{t(user ? 'invite.toStart' : 'invite.toLogin')}</Button>
		{:else}
			<div role="status"><span class="sr-only">{t('common.loading')}</span><div class="bg-muted h-24 rounded motion-safe:animate-pulse" aria-hidden="true"></div></div>
		{/if}
	{:else if user && preview.kind === 'company'}
		<div class="space-y-4" data-testid="invite-join">
			<p class="text-sm">{t('invite.signedInAs', { name: user.display_name, handle: user.handle })}</p>
			<Button class="w-full" working={pending} failed={!!error} disabled={pending} onclick={join} data-testid="invite-join-submit">{t('invite.join')}</Button>
			<Button class="w-full" variant="outline" href="/dashboard">{t('invite.notNow')}</Button>
		</div>
	{:else if user}
		<div class="space-y-2" data-testid="invite-other-account">
			<Button class="w-full" working={pending} disabled={pending} onclick={signOut} data-testid="invite-sign-out">{t('invite.signOut')}</Button>
			<Button class="w-full" variant="outline" href="/dashboard">{t('invite.toStart')}</Button>
		</div>
	{:else}
		<form class="space-y-4" onsubmit={register}>
			{#if preview.kind !== 'login'}
				<div class="space-y-2">
					<Label for="invite-handle">{t('invite.handle')}</Label>
					<Input id="invite-handle" autocomplete="username" required pattern={HANDLE_PATTERN} aria-describedby="invite-handle-hint" bind:value={handle} />
					<p id="invite-handle-hint" class="text-muted-foreground text-xs">{t('invite.handleHint')}</p>
				</div>
				<div class="space-y-2">
					<Label for="invite-display-name">{t('invite.displayName')}</Label>
					<Input id="invite-display-name" autocomplete="name" required maxlength={80} bind:value={displayName} />
				</div>
			{/if}
			<Button working={pending} failed={!!error} type="submit" class="w-full" disabled={pending}>{t('invite.submit')}</Button>
		</form>
		{#if preview.kind === 'company'}
			<div class="mt-5 space-y-2 border-t pt-4 text-sm">
				<p>{t('invite.haveAccount')}</p>
				<Button variant="outline" class="w-full" href={`/login?next=${encodeURIComponent(`/invite/${token}`)}`} data-testid="invite-login">{t('invite.signInToJoin')}</Button>
			</div>
		{/if}
	{/if}
</AuthCard>
