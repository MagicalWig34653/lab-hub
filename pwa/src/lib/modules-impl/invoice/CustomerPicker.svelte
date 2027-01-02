<script lang="ts">
	import { tick } from 'svelte';
	import Check from '@lucide/svelte/icons/check';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import Plus from '@lucide/svelte/icons/plus';
	import { contactApi, type Contact } from '#lib/api/client';
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { tx } from '#lib/i18n/index.svelte';

	/**
	 * Customer of a document: customers first, then all other contacts, both with a search on the server (no upper limit).
	 * `onnew` opens the form for a new customer over the document.
	 */
	let {
		tenant,
		chosen,
		problem = null,
		onchoose,
		onnew
	}: { tenant: string; chosen: Pick<Contact, 'id' | 'display_name' | 'is_customer'> | null; problem?: string | null; onchoose: (contact: Contact) => void; onnew?: () => void } = $props();

	const GROUPS = ['customer', 'non_customer'] as const;
	type Group = { items: Contact[]; next: string | null };
	let groups = $state<Record<(typeof GROUPS)[number], Group> | null>(null);
	let failed = $state(false);
	let open = $state(false);
	let query = $state('');
	let shown = $state('');
	let run = 0;
	let trigger = $state<HTMLButtonElement | null>(null);
	let searchBox = $state<HTMLElement | null>(null);

	async function load(q: string) {
		const mine = ++run;
		failed = false;
		try {
			const [customers, others] = await Promise.all(GROUPS.map((role) => contactApi.list(tenant, { role, sort: 'name', limit: 50, q })));
			if (mine !== run) return;
			groups = { customer: { items: customers.items, next: customers.next_cursor }, non_customer: { items: others.items, next: others.next_cursor } };
			shown = q;
		} catch {
			if (mine === run) failed = true;
		}
	}
	async function more(role: (typeof GROUPS)[number]) {
		const mine = run;
		try {
			const found = await contactApi.list(tenant, { role, sort: 'name', limit: 50, q: shown, cursor: groups![role].next });
			if (mine === run) groups![role] = { items: [...groups![role].items, ...found.items], next: found.next_cursor };
		} catch {
			failed = true;
		}
	}
	void load('');

	let timer: ReturnType<typeof setTimeout> | undefined;
	function search() {
		clearTimeout(timer);
		timer = setTimeout(() => void load(query.trim()), 250);
	}
	async function toggle() {
		open = !open;
		if (!open) return;
		if (failed || shown) {
			query = '';
			void load('');
		}
		await tick();
		searchBox?.focus();
	}
	function choose(contact: Contact) {
		open = false;
		onchoose(contact);
		trigger?.focus();
	}

	const uid = $props.id();
	const none = $derived(!!groups && !shown && GROUPS.every((g) => groups![g].items.length === 0));
	const hasOthers = $derived((groups?.non_customer.items.length ?? 0) > 0);
</script>

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
	class="space-y-2 text-sm"
	onkeydown={(event) => {
		if (event.key === 'Escape' && open) {
			event.stopPropagation();
			open = false;
			trigger?.focus();
		}
	}}
>
	<span class="mb-1 block font-medium" id={`${uid}-label`}>{tx('invoice.form.contact')}</span>
	{#if none && !chosen}
		<p class="text-muted-foreground" data-testid="invoice-no-contacts">{tx(onnew ? 'invoice.picker.none' : 'invoice.picker.noneReadonly')}</p>
	{:else}
		<button
			bind:this={trigger}
			type="button"
			class="border-input bg-background focus-visible:border-ring focus-visible:ring-ring/50 flex min-h-10 w-full items-center gap-2 rounded-lg border px-3 py-2 text-left outline-none focus-visible:ring-3 {problem ? 'border-destructive dark:border-destructive ring-destructive/20 ring-3' : ''}"
			aria-expanded={open}
			aria-controls={`${uid}-list`}
			aria-labelledby={`${uid}-label ${uid}-value`}
			onclick={toggle}
			data-testid="invoice-contact"
			data-invalid={!!problem || undefined}
			aria-describedby={problem ? `${uid}-problem` : undefined}
		>
			<span id={`${uid}-value`} class="min-w-0 flex-1 break-words">{chosen?.display_name ?? tx('invoice.picker.choose')}</span>
			<ChevronDown class="size-4 shrink-0 transition-transform {open ? 'rotate-180' : ''}" aria-hidden="true" />
		</button>
	{/if}
	{#if problem}<p id={`${uid}-problem`} class="text-destructive text-xs">{problem}</p>{/if}
	{#if open && !(none && !chosen)}
		<div id={`${uid}-list`} class="bg-card space-y-3 rounded-lg border p-3" data-testid="customer-options">
			<Input
				bind:ref={searchBox}
				type="search"
				bind:value={query}
				oninput={search}
				onkeydown={(event) => event.key === 'Enter' && event.preventDefault()}
				placeholder={tx('invoice.customers.searchHint')}
				aria-label={tx('invoice.customers.search')}
				data-testid="customer-search"
			/>
			{#if failed}
				<div role="alert" class="space-y-2">
					<p>{tx('invoice.customers.loadError')} {tx('invoice.retryText')}</p>
					<Button type="button" variant="outline" onclick={() => void load(query.trim())} data-testid="customer-options-retry">{tx('common.retry')}</Button>
				</div>
			{:else if !groups}
				<p class="sr-only" role="status">{tx('invoice.picker.loading')}</p>
				{#each [1, 2, 3] as row (row)}<div class="bg-muted h-8 animate-pulse rounded" aria-hidden="true"></div>{/each}
			{:else if GROUPS.every((g) => groups![g].items.length === 0)}
				<p role="status">{tx('invoice.picker.noHit', { q: shown })}</p>
			{:else}
				<div class="max-h-80 space-y-3 overflow-y-auto overscroll-contain">
					{#each GROUPS as role (role)}
						{@const group = groups[role]}
						{#if group.items.length > 0}
							{@const title = tx(role === 'customer' ? 'invoice.picker.customers' : 'invoice.picker.others')}
							<section aria-label={title}>
								<h3 class="text-muted-foreground px-2 text-xs font-semibold tracking-wide uppercase">{title}</h3>
								<ul>
									{#each group.items as contact (contact.id)}
										<li>
											<button type="button" class="hover:bg-muted flex min-h-10 w-full items-center gap-2 rounded-md px-2 py-1.5 text-left" aria-current={contact.id === chosen?.id ? 'true' : undefined} onclick={() => choose(contact)} data-testid="customer-option">
												<span class="min-w-0 flex-1 break-words">{contact.display_name}{#if contact.city}<span class="text-muted-foreground">, {contact.city}</span>{/if}</span>
												{#if contact.id === chosen?.id}<Check class="size-4 shrink-0" aria-hidden="true" />{/if}
											</button>
										</li>
									{/each}
								</ul>
								{#if group.next}<Button type="button" variant="ghost" class="mt-1" onclick={() => void more(role)} data-testid={`customer-options-more-${role}`}>{tx('invoice.customers.more')}</Button>{/if}
							</section>
						{/if}
					{/each}
				</div>
			{/if}
		</div>
	{/if}
	{#if onnew}
		<Button type="button" variant="outline" class="w-full" onclick={() => ((open = false), onnew())} data-testid="customer-new-here"><Plus aria-hidden="true" />{tx('invoice.customers.new')}</Button>
	{/if}
	{#if (open && hasOthers) || (chosen && !chosen.is_customer)}
		<p class="text-muted-foreground" data-testid="customer-others-hint">{tx('invoice.picker.othersHint')}</p>
	{/if}
</div>
