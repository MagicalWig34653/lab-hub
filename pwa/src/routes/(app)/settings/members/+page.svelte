<script lang="ts">
	import { page } from '$app/state';
	import { ApiError, tenantApi, type CompanyInvitation, type InvitationCreated, type Member, type Role } from '#lib/api/client';
	import ConfirmDialog from '#lib/components/app/ConfirmDialog.svelte';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import OneTimeLink from '#lib/components/app/OneTimeLink.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import { formatDateTime, invitationLink } from '#lib/format';
	import { errorMessage, i18n, removalError, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { HANDLE_PATTERN } from '#lib/validation';
	import { workspace } from '#lib/workspace.svelte';

	const roles: Role[] = ['owner', 'accountant', 'member', 'tax_advisor', 'customer_viewer'];

	let members = $state<Member[]>([]);
	let error = $state<string | null>(null);
	let loadError = $state<string | null>(null);
	/** The companies page links here with `?invite=owner` right after a company was created. */
	let inviteRole = $state<Role>(page.url.searchParams.get('invite') === 'owner' ? 'owner' : 'member');
	let invitation = $state<{ created: InvitationCreated; link: string } | null>(null);
	let handle = $state('');
	let inviteBusy = $state(false);
	let inviteError = $state<string | null>(null);
	let open = $state<CompanyInvitation[]>([]);
	let withdrawing = $state<string | null>(null);
	let withdrawn = $state(false);
	let removing = $state<Member | null>(null);
	let removeBusy = $state(false);
	let removeError = $state<string | null>(null);

	const canRead = $derived(workspace.can('tenant.member.read'));
	const canInvite = $derived(workspace.can('tenant.member.invite'));
	const canManage = $derived(workspace.can('tenant.member.manage'));

	// Reloads whenever the active tenant (or its permissions) change.
	$effect(() => {
		const tenant = workspace.activeId;
		if (tenant && canRead) void load(tenant);
		if (tenant && canInvite) void loadInvitations(tenant);
	});

	async function load(tenant: string) {
		try {
			const items = (await tenantApi.members(tenant)).items;
			if (tenant === workspace.activeId) (members = items), (loadError = null);
			return items;
		} catch (e) {
			loadError = errorMessage(e);
			return null;
		}
	}

	async function loadInvitations(tenant: string) {
		try {
			const items = (await tenantApi.invitations(tenant)).items;
			if (tenant === workspace.activeId) open = items;
		} catch (e) {
			inviteError = errorMessage(e);
		}
	}

	async function withdraw(item: CompanyInvitation) {
		const tenant = workspace.activeId;
		if (!tenant) return;
		withdrawing = item.id;
		withdrawn = false;
		inviteError = null;
		try {
			await tenantApi.withdrawInvitation(tenant, item.id);
			if (invitation?.created.id.toLowerCase() === item.id.toLowerCase()) invitation = null;
			withdrawn = true;
		} catch (e) {
			inviteError = errorMessage(e);
		}
		await loadInvitations(tenant);
		withdrawing = null;
	}

	async function changeRole(member: Member, role: Role) {
		const tenant = workspace.activeId;
		if (!tenant) return;
		error = null;
		try {
			await tenantApi.changeRole(tenant, member.user_id, role);
		} catch (e) {
			error = errorMessage(e);
		}
		await load(tenant);
	}

	function askRemove(member: Member) {
		removeError = null;
		removing = member;
	}

	async function confirmRemove() {
		const tenant = workspace.activeId;
		const member = removing;
		if (!tenant || !member) return;
		removeBusy = true;
		removeError = null;
		try {
			await tenantApi.removeMember(tenant, member.user_id);
			removing = null;
			await load(tenant);
		} catch (e) {
			// The answer may have been lost after the server did it: the list decides.
			const items = await load(tenant);
			const stillListed = items && items.some((item) => item.user_id === member.user_id);
			if (stillListed === false) removing = null;
			else removeError = removalError(member.display_name, e, stillListed);
		} finally {
			removeBusy = false;
		}
	}

	async function invite(event: SubmitEvent) {
		event.preventDefault();
		const tenant = workspace.activeId;
		if (!tenant) return;
		inviteError = null;
		withdrawn = false;
		inviteBusy = true;
		try {
			const wanted = handle.trim().toLowerCase();
			const created = await tenantApi.invite(tenant, { role: inviteRole, ...(wanted ? { handle: wanted } : {}) });
			invitation = { created, link: invitationLink(created.link, created.token, location.origin) };
			handle = '';
			await loadInvitations(tenant);
		} catch (e) {
			inviteError = e instanceof ApiError && e.code === 'already_member' ? t('invitations.alreadyMember') : errorMessage(e);
		} finally {
			inviteBusy = false;
		}
	}
</script>

<svelte:head><title>{t('settings.members')} · {t('app.name')}</title></svelte:head>

{#if workspace.error}
	<!-- the shell reports the failed load -->
{:else if !canRead}
	<Alert.Root data-testid="members-forbidden"><Alert.Description>{t('error.forbidden')}</Alert.Description></Alert.Root>
{:else}
	<div class="space-y-6">
		<Card.Root>
			<div class="sr-only"><h2>{t('members.title')}</h2></div>
			<Card.Content class="space-y-4">
				<ErrorBanner message={loadError} onRetry={() => workspace.activeId && load(workspace.activeId)} />
<ErrorBanner message={error} />
				<ul class="divide-y" data-testid="member-list">
					{#each members as member (member.user_id)}
						<li class="flex flex-wrap items-center justify-between gap-2 py-2" data-handle={member.handle}>
							<div>
								<div class="font-medium">{member.display_name}</div>
								<div class="text-muted-foreground text-xs">
									{member.handle} · {t('members.since', { date: formatDateTime(member.created_at, i18n.locale) })}
								</div>
							</div>
							<div class="flex items-center gap-2">
								{#if canManage}
									<select
										class="border-input bg-background h-10 rounded-lg border px-2.5 text-sm"
										value={member.role}
										aria-label={t('members.roleOf', { name: member.display_name })}
										onchange={(e) => changeRole(member, e.currentTarget.value as Role)}
									>
										{#each roles as role (role)}
											<option value={role}>{t(`role.${role}` as MessageKey)}</option>
										{/each}
									</select>
									{#if member.user_id !== session.current?.user.id}
										<Button variant="destructive" size="sm" onclick={() => askRemove(member)} aria-label={t('members.removeNamed', { name: member.display_name })}>
											{t('members.remove')}
										</Button>
									{/if}
								{:else}
									<span class="text-sm">{t(`role.${member.role}` as MessageKey)}</span>
								{/if}
							</div>
						</li>
					{/each}
				</ul>
			</Card.Content>
		</Card.Root>

		{#if canInvite}
			<Card.Root>
				<Card.Header>
					<Card.Title><h2 class="panel-title">{t('invitations.title')}</h2></Card.Title>
					<Card.Description>{t('invitations.description')}</Card.Description>
				</Card.Header>
				<Card.Content class="space-y-4">
					<ErrorBanner message={inviteError} />
					<form class="space-y-4" onsubmit={invite}>
						<div class="flex flex-wrap items-start gap-4">
							<div class="w-full max-w-sm space-y-2">
								<Label for="invite-person">{t('invitations.handle')}</Label>
								<Input id="invite-person" autocomplete="off" autocapitalize="none" spellcheck={false} pattern={HANDLE_PATTERN} aria-describedby="invite-person-hint" bind:value={handle} data-testid="invite-person" />
								<p id="invite-person-hint" class="text-muted-foreground text-xs">{t('invitations.handleHint')}</p>
							</div>
							<div class="space-y-2">
								<Label for="invite-role">{t('invitations.role')}</Label>
								<select id="invite-role" class="border-input bg-background h-10 rounded-lg border px-2.5 text-sm" bind:value={inviteRole}>
									{#each roles as role (role)}
										<option value={role}>{t(`role.${role}` as MessageKey)}</option>
									{/each}
								</select>
							</div>
						</div>
						<Button type="submit" class="max-sm:w-full" working={inviteBusy} failed={!!inviteError} disabled={inviteBusy} data-testid="invite-create">{t('invitations.create')}</Button>
					</form>
					{#if invitation}
						<OneTimeLink
							title={invitation.created.handle ? t('invitations.invitedTitle', { handle: invitation.created.handle }) : t('invitations.onceTitle')}
							text={invitation.created.handle ? t('invitations.invitedText') : undefined}
							link={invitation.link}
							expiresAt={invitation.created.expires_at}
						/>
					{/if}
					{#if withdrawn}<p role="status" class="text-sm" data-testid="invitation-withdrawn">{t('invitations.withdrawn')}</p>{/if}
					{#if open.length > 0}
						<div class="border-t pt-4">
							<h3 class="font-semibold">{t('invitations.open')}</h3>
							<ul class="divide-y" data-testid="open-invitations">
								{#each open as item (item.id)}
									<li class="flex flex-wrap items-center justify-between gap-2 py-2" data-testid="open-invitation">
										<div>
											<div class="font-medium">{item.handle ?? t('invitations.linkOnly')}</div>
											<div class="text-muted-foreground text-xs">
												{t(`role.${item.role}` as MessageKey)} · {t('invitations.until', { date: formatDateTime(item.expires_at, i18n.locale) })}
											</div>
										</div>
										<Button variant="outline" class="min-h-11" disabled={withdrawing !== null} working={withdrawing === item.id} onclick={() => withdraw(item)} aria-label={t('invitations.withdrawNamed', { name: item.handle ?? t('invitations.linkOnly') })} data-testid="invitation-withdraw">
											{t('invitations.withdraw')}
										</Button>
									</li>
								{/each}
							</ul>
						</div>
					{/if}
				</Card.Content>
			</Card.Root>
		{/if}
	</div>
{/if}

<ConfirmDialog
	open={removing !== null}
	title={t('members.removeTitle')}
	confirmLabel={t('members.remove')}
	destructive
	busy={removeBusy}
	error={removeError}
	testid="member-remove-dialog"
	onconfirm={confirmRemove}
	oncancel={() => (removing = null)}
>
	<p>{t('members.removeText', { name: removing?.display_name ?? '', tenant: workspace.detail?.name ?? '' })}</p>
</ConfirmDialog>
