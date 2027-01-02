<script lang="ts">
	import { glide } from '#lib/motion/glide';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { onMount, tick, untrack } from 'svelte';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import LogOut from '@lucide/svelte/icons/log-out';
	import MenuIcon from '@lucide/svelte/icons/menu';
	import Palette from '@lucide/svelte/icons/palette';
	import SettingsIcon from '@lucide/svelte/icons/settings';
	import XIcon from '@lucide/svelte/icons/x';
	import UserRound from '@lucide/svelte/icons/user-round';
	import BackupWarning from '#lib/components/app/BackupWarning.svelte';
	import LanguageSwitch from '#lib/components/app/LanguageSwitch.svelte';
	import * as Alert from '#lib/components/ui/alert';
	import { Button } from '#lib/components/ui/button';
	import { t, tx } from '#lib/i18n/index.svelte';
	import { coreSettings, coreStart } from '#lib/core-nav';
	import { registry } from '#lib/modules/registry';
	import { activeGroupId, activeItem, buildSidebar, nextFocusIndex, openGroupIds, toggleChoice, type SidebarItem } from '#lib/modules/sidebar';
	import { session } from '#lib/session.svelte';
	import { theme } from '#lib/theme/theme.svelte';
	import { workspace } from '#lib/workspace.svelte';

	let { children } = $props();

	// The session can vanish while the page is open (revoked on another device): leave quietly.
	$effect(() => {
		if (session.loaded && !session.current) {
			workspace.reset();
			theme.detach();
			void goto(`/login?next=${encodeURIComponent(page.url.pathname + page.url.search)}`);
		}
	});

	// The accent colour belongs to the account (WP-ST7): load it for the signed-in user.
	const userId = $derived(session.current && !session.isRecovery ? session.current.user.id : null);
	$effect(() => {
		const user = userId;
		if (user) untrack(() => void theme.attach(user));
	});

	// Module changes made elsewhere apply when the tab becomes visible again (AK-F2-2, no rebuild).
	onMount(() => {
		const onVisible = () => {
			if (document.visibilityState === 'visible') void workspace.refreshModules();
		};
		document.addEventListener('visibilitychange', onVisible);
		return () => document.removeEventListener('visibilitychange', onVisible);
	});

	async function logout() {
		await session.logout();
		theme.detach();
		workspace.reset();
		await goto('/login');
	}

	function onTenantChange(event: Event) {
		void workspace.switchTo((event.currentTarget as HTMLSelectElement).value);
	}

	// --- sidebar: groups from the core and the module manifests (permission dependent), open state remembered per browser ---
	const groups = $derived(
		buildSidebar({
			resolved: workspace.navigation,
			manifests: registry,
			can: (permission) => workspace.can(permission),
			core: { start: coreStart, settings: coreSettings((permission) => workspace.can(permission), session.current?.user.is_operator ?? false) }
		})
	);
	// docs blue and invoices green: only the groups of those two modules carry a small mark, not their admin groups
	const moduleMark = (id: string) => (id === 'dms.documents' ? 'dms' : id.startsWith('invoice.') && !id.endsWith('.admin') ? 'invoice' : undefined);
	const OPEN_KEY = 'lh.nav.open';
	function readChoices(): Map<string, boolean> {
		try {
			const raw = localStorage.getItem(OPEN_KEY);
			return new Map(Object.entries(raw ? (JSON.parse(raw) as Record<string, boolean>) : {}));
		} catch {
			return new Map();
		}
	}
	function writeChoices(value: Map<string, boolean>) {
		try {
			localStorage.setItem(OPEN_KEY, JSON.stringify(Object.fromEntries(value)));
		} catch {
			// the open state is only a convenience
		}
	}
	let choices = $state<Map<string, boolean>>(new Map());
	onMount(() => (choices = readChoices()));
	const activeId = $derived(activeGroupId(groups, page.url.pathname));
	const currentItem = $derived(activeItem(groups, page.url.pathname));
	// Below lg the settings list is always open (its section header is hidden there): the header shortcuts are hidden too,
	// so the menu is the way to "Darstellung" and the other settings pages.
	const open = $derived.by(() => {
		const ids = openGroupIds(groups, choices, activeId);
		if (mobile) ids.add('settings');
		return ids;
	});
	// Breadcrumbs in the header: group (if any) and the current page.
	const crumbGroup = $derived(groups.find((g) => g.id === activeId)?.labelKey ?? null);
	// A long sidebar scrolls the current entry into view (it can sit below the fold, e.g. in the settings group at the end).
	const showCurrent = () => navEl?.querySelector('[aria-current="page"]')?.scrollIntoView({ block: 'nearest' });
	$effect(() => {
		void page.url.pathname;
		void groups;
		void open;
		// again once the fonts are there: a label that wraps only then moves the entry out of sight
		void tick().then(showCurrent).then(() => document.fonts?.ready).then(showCurrent);
	});
	function toggle(id: string) {
		choices = toggleChoice(choices, id, open.has(id));
		writeChoices(choices);
	}

	let drawer = $state(false);
	/** the menu group the user just opened: its entries unfold */
	let unfolded = $state<string | null>(null);
	let mobile = $state(false);
	let navEl = $state<HTMLElement | null>(null);

	// The open drawer takes the focus and the page behind it is inert; closing it gives the focus back to the menu button.
	async function openDrawer() {
		drawer = true;
		await tick();
		document.querySelector<HTMLElement>('[data-testid="menu-close"]')?.focus();
	}
	// The footer button "Einstellungen" brings the settings list into view (it sits below open module groups), it does not navigate.
	function showSettings() {
		const list = document.getElementById('nav-group-settings');
		list?.scrollIntoView({ block: 'end', behavior: 'smooth' });
		list?.querySelector<HTMLElement>('a')?.focus({ preventScroll: true });
	}
	async function closeDrawer() {
		drawer = false;
		await tick();
		document.querySelector<HTMLElement>('[data-testid="menu-toggle"]')?.focus();
	}

	onMount(() => {
		const media = window.matchMedia('(max-width: 1023px)');
		const update = () => {
			mobile = media.matches;
			if (!mobile) drawer = false;
		};
		update();
		media.addEventListener('change', update);
		const onKey = (event: KeyboardEvent) => {
			if (event.key === 'Escape' && drawer) void closeDrawer();
		};
		window.addEventListener('keydown', onKey);
		return () => {
			media.removeEventListener('change', update);
			window.removeEventListener('keydown', onKey);
		};
	});

	// A new page comes into focus like under a microscope (catalogs/motion/lab.md); off with reduced motion.
	let mainEl = $state<HTMLElement | null>(null);
	$effect(() => {
		void page.url.pathname;
		if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
		untrack(() => mainEl?.animate?.([{ filter: 'blur(4px)' }, { filter: 'none' }], { duration: 220, easing: 'cubic-bezier(.22,.8,.26,1)' }));
	});

	// A navigation closes the drawer.
	$effect(() => {
		void page.url.pathname;
		untrack(() => (drawer = false));
	});

	function navKeydown(event: KeyboardEvent) {
		if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key) || !navEl) return;
		const items = [...navEl.querySelectorAll<HTMLElement>('[data-nav-item]')];
		const index = nextFocusIndex(items.length, items.indexOf(document.activeElement as HTMLElement), event.key);
		if (index < 0) return;
		event.preventDefault();
		items[index].focus();
	}
</script>

<a
	href="#main"
	class="bg-background focus:border-ring sr-only rounded-md p-2 focus:not-sr-only focus:absolute focus:top-2 focus:left-2 focus:border"
>
	{t('shell.skipToContent')}
</a>

{#if !session.isRecovery}
	<!-- Sidebar (WP-F4c, redesign WP-ST7): 256 px glass frame with grouped, collapsible sections; below lg a drawer. -->
	<aside
		id="app-sidebar"
		class="glass-sidebar fixed inset-y-0 left-0 z-40 flex w-64 flex-col border-r transition-transform duration-[220ms] lg:inset-y-3 lg:left-3 lg:w-61 lg:rounded-[20px] lg:border lg:shadow-(--shadow-card) motion-reduce:transition-none max-lg:shadow-xl {drawer ? 'translate-x-0' : 'max-lg:invisible max-lg:-translate-x-full'}"
		inert={mobile && !drawer}
		data-testid="sidebar"
	>
		<div class="mx-3 flex h-[60px] shrink-0 items-center gap-2 max-lg:mx-2 max-lg:gap-1">
			<a href="/dashboard" class="flex min-w-0 flex-1 items-center gap-2.5 self-stretch rounded-lg px-2 text-[17px] font-semibold tracking-tight whitespace-nowrap max-lg:gap-2 max-lg:px-1">
				<img src="/icons/icon.svg" alt="" width="34" height="34" class="size-[34px] shrink-0" data-testid="brand-mark" />
				{t('app.name')}
			</a>
			<Button variant="ghost" size="sm" class="h-11 shrink-0 gap-1 px-2 lg:hidden" onclick={closeDrawer} data-testid="menu-close">
				<XIcon class="size-[18px]" aria-hidden="true" />{t('shell.close')}
			</Button>
		</div>
		<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
		<nav use:glide={'[aria-current="page"]'} aria-label={t('shell.navigation')} class="flex min-h-0 flex-1 flex-col overflow-y-auto px-3 pb-3" bind:this={navEl} onkeydown={navKeydown}>
			{#each groups as group (group.id)}
				{#if group.labelKey}
					{@const isOpen = open.has(group.id)}
					<div data-module={moduleMark(group.id)} class="mt-3 shrink-0 first:mt-0 {group.id === 'settings' ? 'mt-auto border-t pt-2' : ''}">
						<button
							type="button"
							data-nav-item
							class="text-muted-foreground hover:text-foreground flex w-full items-center justify-between rounded-md px-3 py-1.5 text-left text-[11px] font-semibold tracking-[0.06em] uppercase max-lg:min-h-10 {group.id === 'settings' ? 'max-lg:hidden' : ''}"
							aria-expanded={isOpen}
							aria-controls={`nav-group-${group.id}`}
							onclick={() => {
								unfolded = group.id;
								toggle(group.id);
							}}
							data-testid={group.toggleTestId ?? `nav-group-${group.id}`}
						>
							<span>{tx(group.labelKey)}</span>
							<ChevronDown class="size-3.5 transition-transform motion-reduce:transition-none {isOpen ? 'rotate-180' : ''}" aria-hidden="true" />
						</button>
						<ul id={`nav-group-${group.id}`} class="mt-0.5 space-y-0.5 {unfolded === group.id ? 'unfolding' : ''}" hidden={!isOpen}>
							{#each group.items as item (item.id)}
								{@render link(item, isOpen)}
							{/each}
						</ul>
					</div>
				{:else}
					<ul class="mb-1 shrink-0 space-y-0.5">
						{#each group.items as item (item.id)}
							{@render link(item, true)}
						{/each}
					</ul>
				{/if}
				{#if group.panel && (!group.labelKey || open.has(group.id))}<div class="shrink-0">{#await group.panel() then panel}<panel.default onready={() => void tick().then(showCurrent)} />{/await}</div>{/if}
			{/each}
		</nav>
		<div class="grid shrink-0 gap-2 border-t p-3 lg:hidden">
			<Button variant="outline" onclick={showSettings} aria-controls="nav-group-settings" data-testid="drawer-settings"><SettingsIcon class="size-4" aria-hidden="true" />{t('nav.settings')}</Button>
			<Button variant="outline" onclick={logout} data-testid="drawer-logout"><LogOut class="size-4" aria-hidden="true" />{t('shell.logout')}</Button>
		</div>
	</aside>
	{#if drawer}
		<button type="button" class="fixed inset-0 z-30 bg-black/30 backdrop-blur-[2px] lg:hidden" aria-label={t('shell.closeMenu')} tabindex="-1" onclick={closeDrawer}></button>
	{/if}
{/if}

{#snippet link(item: SidebarItem, tabbable: boolean)}
	{@const Icon = item.icon}
	{@const active = currentItem === item}
	<li>
		<a
			href={item.path}
			data-nav-item={tabbable ? '' : undefined}
			tabindex={tabbable ? undefined : -1}
			class="flex min-h-[38px] items-center gap-3 rounded-lg px-3 py-1.5 lg:gap-2.5 lg:px-2.5 text-sm font-medium max-lg:min-h-11 {active ? 'nav-active font-semibold' : 'text-muted-foreground hover:bg-muted hover:text-foreground'}"
			aria-current={active ? 'page' : undefined}
			data-testid={item.testId}
		>
			<Icon class="size-[18px] shrink-0" aria-hidden="true" />
			<span class="min-w-0 break-words">{tx(item.labelKey)}</span>
		</a>
	</li>
{/snippet}

<div class="pb-[env(safe-area-inset-bottom)] {session.isRecovery ? '' : 'lg:pl-64'}" inert={mobile && drawer} data-testid="shell-content">
	<header class="glass-header sticky top-0 z-20">
		<div class="flex min-h-[60px] items-center justify-between gap-2 px-4 py-2 sm:gap-3 min-[1101px]:px-10">
			<div class="flex min-w-0 flex-1 items-center gap-2">
				{#if !session.isRecovery}
					<Button variant="ghost" class="h-11 shrink-0 gap-2 px-3 font-medium lg:hidden" aria-expanded={drawer} aria-controls="app-sidebar" onclick={openDrawer} data-testid="menu-toggle">
						<MenuIcon class="size-[18px]" aria-hidden="true" />{t('shell.menu')}
					</Button>
				{/if}
				{#if session.isRecovery}
					<a href="/dashboard" class="truncate font-semibold">{t('app.name')}</a>
				{/if}
				{#if currentItem && !session.isRecovery}
					<p class="flex min-w-0 items-center gap-1.5 text-sm max-lg:hidden" data-testid="breadcrumbs">
						{#if crumbGroup}
							<span class="text-muted-foreground truncate">{tx(crumbGroup)}</span>
							<ChevronRight class="text-muted-foreground size-3.5 shrink-0" aria-hidden="true" />
						{/if}
						<span class="truncate font-semibold">{tx(currentItem.labelKey)}</span>
					</p>
				{/if}
				{#if workspace.memberships.length > 1 && !session.isRecovery}
					<label class="text-muted-foreground flex min-w-0 items-center gap-2 text-sm lg:ml-auto">
						<span class="sr-only">{t('shell.tenant')}</span>
						<select
							class="hover:bg-muted bg-background text-foreground h-11 max-w-full min-w-0 truncate lg:h-9 rounded-lg border border-transparent px-1 text-sm font-medium sm:max-w-56"
							value={workspace.activeId ?? ''}
							onchange={onTenantChange}
							data-testid="tenant-switch"
						>
							{#each workspace.memberships as membership (membership.tenant_id)}
								<option value={membership.tenant_id}>{membership.name}</option>
							{/each}
						</select>
					</label>
				{:else if workspace.detail}
					<span class="text-muted-foreground min-w-0 truncate text-sm lg:ml-auto lg:max-w-40" data-testid="tenant-name">{workspace.detail.name}</span>
				{/if}
			</div>
			<div class="flex min-w-0 flex-initial items-center justify-end gap-1 sm:gap-3">
				<!-- on the phone the language is chosen in the profile (card 703A0C3B) -->
				<div class="max-md:hidden"><LanguageSwitch compact /></div>
				{#if !session.isRecovery}
					<Button
						variant="ghost"
						size="icon"
						class="max-lg:hidden"
						href="/settings/appearance"
						aria-label={t('settings.appearance')}
						title={t('settings.appearance')}
						data-testid="header-appearance"
					>
						<Palette class="size-[18px]" aria-hidden="true" />
					</Button>
					<a
						href="/settings/profile"
						class="text-muted-foreground hover:bg-muted hover:text-foreground flex h-10 min-w-10 items-center justify-center gap-2 rounded-lg px-2 text-sm max-lg:hidden"
						data-testid="header-profile"
					>
						<UserRound class="size-[18px] shrink-0" aria-hidden="true" />
						<span class="max-w-40 truncate" data-testid="user-name">{session.current?.user.display_name}</span>
					</a>
				{:else}
					<span class="text-muted-foreground text-sm" data-testid="user-name">{session.current?.user.display_name}</span>
				{/if}
				<Button variant="ghost" size="icon" class="max-lg:hidden" aria-label={t('shell.logout')} title={t('shell.logout')} onclick={logout} data-testid="logout">
					<LogOut class="size-[18px]" aria-hidden="true" />
				</Button>
				{#if session.isRecovery}
					<Button variant="outline" size="sm" class="lg:hidden" onclick={logout}>{t('shell.logout')}</Button>
				{/if}
			</div>
		</div>
	</header>
	<main id="main" bind:this={mainEl} class="mx-auto w-full max-w-[1240px] min-w-0 px-4 py-[22px] min-[761px]:px-6 min-[761px]:py-7 min-[1101px]:px-10 min-[1101px]:py-9">
		{#if session.current?.user.is_operator && !session.isRecovery}
			<BackupWarning />
		{/if}
		{#if workspace.error}
			<div role="alert" class="mb-4">
				<Alert.Root variant="destructive">
					<Alert.Description>
						<p>{workspace.error}</p>
						<Button class="mt-2" variant="outline" size="sm" onclick={() => workspace.reload()}>{t('common.retry')}</Button>
					</Alert.Description>
				</Alert.Root>
			</div>
		{/if}
		<!-- Re-keyed on tenant change: module pages start fresh and no data of the previous tenant stays mounted. -->
		{#key workspace.activeId}
			{@render children()}
		{/key}
	</main>
</div>
