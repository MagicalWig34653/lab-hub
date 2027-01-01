<script lang="ts">
	import { Button } from '#lib/components/ui/button';
	import { Input } from '#lib/components/ui/input';
	import { tx } from '#lib/i18n/index.svelte';
	import { colorKeys, colors, conditionTypeKeys, newCondition, placeholderKeys, type Condition, type ConditionType, type Match } from './mailbox';

	/** The conditions of "mail as PDF" or of "only these mails". Removing the last one switches the setting off. */
	let {
		rule = $bindable(),
		types,
		testid,
		alwaysMatch = false,
		onempty,
		keywords
	}: {
		/** False: the server keeps no colours, so only "any flag" can match. */
		keywords: boolean; rule: { match: Match; conditions: Condition[] }; types: ConditionType[]; testid: string; alwaysMatch?: boolean; onempty: () => void } = $props();

	const select = 'border-input bg-background min-h-11 rounded-md border px-2 text-sm';

	function setType(i: number, type: ConditionType) {
		rule.conditions[i] = newCondition(type);
	}
	function remove(i: number) {
		if (rule.conditions.length === 1) onempty();
		else rule.conditions.splice(i, 1);
	}
</script>

<div class="border-border ml-1 space-y-2 border-l-2 pl-3" data-testid={testid}>
	{#if alwaysMatch || rule.conditions.length > 1}
		<label class="flex flex-wrap items-center justify-between gap-2 text-sm">
			<span>{tx('dms.mailbox.takeIf')}</span>
			<select class={select} bind:value={rule.match} data-testid="{testid}-match">
				<option value="any">{tx('dms.mailbox.match.any')}</option>
				<option value="all">{tx('dms.mailbox.match.all')}</option>
			</select>
		</label>
	{/if}
	{#each rule.conditions as condition, i (i)}
		<div class="flex flex-wrap items-center gap-2" data-testid="{testid}-row">
			<select class={select} aria-label={tx('dms.mailbox.condition')} value={condition.type} onchange={(e) => setType(i, e.currentTarget.value as ConditionType)} data-testid="{testid}-type">
				{#each types as type (type)}<option value={type}>{tx(conditionTypeKeys[type])}</option>{/each}
			</select>
			<div class="min-w-0 flex-[1_1_9rem]">
				{#if condition.type === 'flag'}
					<select class="{select} w-full" aria-label={tx('dms.mailbox.whichFlag')} bind:value={condition.value} data-testid="{testid}-value">
						<option value="any">{tx('dms.mailbox.anyFlag')}</option>
						{#each keywords ? colors : [] as color (color)}<option value={color}>{tx(colorKeys[color])}</option>{/each}
					</select>
				{:else if condition.type === 'business'}
					<span class="text-sm">{tx('dms.mailbox.isBusiness')}</span>
				{:else}
					<Input class="min-h-11" bind:value={condition.value} maxlength={100} aria-label={tx('dms.mailbox.text')} placeholder={tx(placeholderKeys[condition.type])} data-testid="{testid}-value" />
				{/if}
			</div>
			<Button type="button" variant="ghost" class="size-11 shrink-0" aria-label={tx('dms.mailbox.removeCondition')} onclick={() => remove(i)} data-testid="{testid}-remove">×</Button>
		</div>
	{/each}
	{#if rule.conditions.length < 20}
		<Button type="button" variant="link" class="h-auto min-h-11 px-0" onclick={() => rule.conditions.push(newCondition(types[0]))} data-testid="{testid}-add">+ {tx('dms.mailbox.addCondition')}</Button>
	{/if}
	{#if rule.conditions.some((c) => c.type === 'business')}<p class="text-muted-foreground text-xs">{tx('dms.mailbox.businessHint')}</p>{/if}
</div>
