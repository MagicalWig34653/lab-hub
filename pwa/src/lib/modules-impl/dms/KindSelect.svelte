<script lang="ts">
	import { dmsApi, type DmsDocumentKind } from '#lib/api/client';
	import { errorMessage, tx } from '#lib/i18n/index.svelte';
	import { BUILTIN_PREFIX, kindGroups, type KindRow } from './kinds';

	/** Card C7552498: choose the kind (Art). A built-in kind gets its row when it is chosen for the first time. */
	let {
		tenant,
		rows = $bindable(),
		value = $bindable(),
		fixed,
		testid,
		class: className
	}: {
		tenant: string;
		rows: KindRow[];
		value: string;
		/** Options before the kinds, e.g. "keep" or "none". */
		fixed: { value: string; label: string }[];
		testid: string;
		class: string;
	} = $props();

	let busy = $state(false);
	let error = $state('');
	const groups = $derived(kindGroups(rows));

	async function choose(select: HTMLSelectElement) {
		const chosen = select.value;
		error = '';
		if (!chosen.startsWith(BUILTIN_PREFIX)) {
			value = chosen;
			return;
		}
		busy = true;
		try {
			const row = await dmsApi.builtInKind(tenant, chosen.slice(BUILTIN_PREFIX.length) as DmsDocumentKind);
			if (!rows.some((r) => r.id === row.id)) rows = [...rows, { id: row.id, name: row.name ?? '', code: typeof row.code === 'string' ? row.code : undefined }];
			value = row.id;
		} catch (e) {
			error = errorMessage(e);
			select.value = value;
		} finally {
			busy = false;
		}
	}
</script>

<select class={className} {value} disabled={busy} onchange={(e) => choose(e.currentTarget)} data-testid={testid}>
	{#each fixed as option (option.value)}<option value={option.value}>{option.label}</option>{/each}
	{#each groups.builtIn as option (option.value)}<option value={option.value}>{option.label}</option>{/each}
	{#if groups.own.length}
		<optgroup label={tx('dms.kind.own')}>
			{#each groups.own as option (option.value)}<option value={option.value}>{option.label}</option>{/each}
		</optgroup>
	{/if}
</select>
{#if error}<span role="alert" class="text-destructive mt-1 block text-xs">{error}</span>{/if}
