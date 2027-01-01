<script lang="ts">
	import { ApiError, invitationsApi, tenantApi, type MyInvitation } from '#lib/api/client';
	import ErrorBanner from '#lib/components/app/ErrorBanner.svelte';
	import { Button } from '#lib/components/ui/button';
	import * as Card from '#lib/components/ui/card';
	import { Input } from '#lib/components/ui/input';
	import { Label } from '#lib/components/ui/label';
	import { errorMessage, t, type MessageKey } from '#lib/i18n/index.svelte';
	import { session } from '#lib/session.svelte';
	import { workspace } from '#lib/workspace.svelte';

	/**
	 * Card 093FA4B6: open invitations for the own account and, as long as somebody belongs to no company, the way to an own one.
	 * With a company and without invitations nothing appears.
	 */
	let { onjoined }: { onjoined: (notice: { kind: 'founded' | 'joined'; name: string }) => void } = $props();

	const user = $derived(session.current?.user);
	const alone = $derived((session.current?.memberships ?? []).length === 0);

	let invitations = $state<MyInvitation[] | null>(null);
	let invitationError = $state<string | null>(null);
	let busy = $state<string | null>(null);
	let declined = $state<string | null>(null);
	let name = $state('');
	let nameError = $state(false);
	let founding = $state(false);
	let foundError = $state<string | null>(null);

	const roleText = (invitation: MyInvitation) => t(`role.${invitation.role}` as MessageKey);

	$effect(() => void load());

	async function load() {
		try {
			invitations = (await invitationsApi.mine()).items;
		} catch (e) {
			// With a company this card is only an extra; without one it is what the page is about.
			invitations = [];
			if (alone) invitationError = errorMessage(e);
		}
	}

	async function open(id: string, kind: 'founded' | 'joined', company: string) {
		onjoined({ kind, name: company });
		await session.refresh();
		await workspace.switchTo(id);
	}

	async function found(event: SubmitEvent) {
		event.preventDefault();
		const wanted = name.trim();
		nameError = wanted.length < 1 || wanted.length > 80;
		if (nameError) return;
		founding = true;
		foundError = null;
		try {
			const company = await tenantApi.create(wanted);
			await open(company.id, 'founded', company.name);
		} catch (e) {
			if (e instanceof ApiError && e.fieldErrors.some((f) => f.field === 'name')) nameError = true;
			else foundError = errorMessage(e);
		} finally {
			founding = false;
		}
	}

	async function accept(invitation: MyInvitation) {
		busy = invitation.id;
		invitationError = declined = null;
		try {
			const joined = await invitationsApi.accept(invitation.id);
			await open(joined.tenant_id, 'joined', joined.name);
		} catch (e) {
			invitationError = errorMessage(e);
			await load();
		} finally {
			busy = null;
		}
	}

	async function decline(invitation: MyInvitation) {
		busy = invitation.id;
		invitationError = declined = null;
		try {
			await invitationsApi.decline(invitation.id);
			declined = invitation.company;
		} catch (e) {
			invitationError = errorMessage(e);
		} finally {
			busy = null;
		}
		await load();
	}
</script>

{#if alone || (invitations && invitations.length > 0) || declined || invitationError}
	<div class="mb-5 grid items-start gap-4 {alone ? 'min-[1101px]:grid-cols-2' : ''}" data-testid="company-start">
		{#if alone}
			<Card.Root data-testid="found-company">
				<Card.Header>
					<Card.Title><h2 class="panel-title">{t('start.foundTitle')}</h2></Card.Title>
					<Card.Description>
						{t(user?.is_operator ? 'start.foundOperator' : user?.may_create_company ? 'start.foundText' : 'start.foundDenied')}
					</Card.Description>
				</Card.Header>
				{#if user?.is_operator}
					<Card.Content><Button href="/settings/companies">{t('start.openCompanies')}</Button></Card.Content>
				{:else if user?.may_create_company}
					<Card.Content class="space-y-4">
						<ErrorBanner message={foundError} />
						<form class="space-y-4" novalidate onsubmit={found}>
							<div class="max-w-sm space-y-2">
								<Label for="found-name">{t('companies.name')}</Label>
								<Input id="found-name" maxlength={80} autocomplete="organization" bind:value={name} oninput={() => (nameError = false)} aria-invalid={nameError} aria-describedby={nameError ? 'found-name-error' : undefined} data-testid="found-name" />
								{#if nameError}<p id="found-name-error" role="alert" class="text-destructive text-sm">{t('companies.nameMissing')}</p>{/if}
							</div>
							<Button type="submit" class="max-sm:w-full" working={founding} failed={!!foundError} disabled={founding} data-testid="found-create">{t('companies.create')}</Button>
						</form>
					</Card.Content>
				{/if}
			</Card.Root>
		{/if}
		<Card.Root data-testid="my-invitations">
			<Card.Header><Card.Title><h2 class="panel-title">{t('start.invitations')}</h2></Card.Title></Card.Header>
			<Card.Content class="space-y-4">
				<ErrorBanner message={invitationError} />
				{#if declined}<p role="status" class="text-sm" data-testid="invitation-declined">{t('start.declined', { company: declined })}</p>{/if}
				{#if !invitations}
					<div role="status"><span class="sr-only">{t('common.loading')}</span><div class="bg-muted h-12 rounded motion-safe:animate-pulse" aria-hidden="true"></div></div>
				{:else if invitations.length > 0}
					<ul class="divide-y">
						{#each invitations as invitation (invitation.id)}
							<li class="flex flex-wrap items-center justify-between gap-3 py-3 first:pt-0 last:pb-0" data-testid="my-invitation">
								<div class="min-w-0 flex-1 basis-60">
									<p class="break-words">{t('start.invites', { company: invitation.company, role: roleText(invitation) })}</p>
									<p class="text-muted-foreground text-xs">{t('start.invitedBy', { name: invitation.invited_by })}</p>
								</div>
								<div class="flex gap-2">
									<Button class="min-h-11" working={busy === invitation.id} disabled={busy !== null} onclick={() => accept(invitation)} aria-label={t('start.acceptNamed', { company: invitation.company })} data-testid="invitation-accept">{t('start.accept')}</Button>
									<Button class="min-h-11" variant="outline" disabled={busy !== null} onclick={() => decline(invitation)} aria-label={t('start.declineNamed', { company: invitation.company })} data-testid="invitation-decline">{t('start.decline')}</Button>
								</div>
							</li>
						{/each}
					</ul>
				{:else if alone}
					<p class="text-muted-foreground text-sm" data-testid="invitations-empty">{t('start.noInvitations', { handle: user?.handle ?? '' })}</p>
				{/if}
			</Card.Content>
		</Card.Root>
	</div>
{/if}
