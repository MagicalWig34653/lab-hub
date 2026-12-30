<script lang="ts">
	import { Input } from '#lib/components/ui/input';
	import { i18n, tx } from '#lib/i18n/index.svelte';

	/** Date of supply as a day (`yyyy-MM-dd`) or a whole month (`yyyy-MM`). `year`: where the choice of years starts. */
	let { value = $bindable(''), label, hint, year, problem = null }: { value?: string; label: string; hint?: string; year: number; problem?: string | null } = $props();

	const selectClass = 'border-input bg-background aria-invalid:border-destructive h-10 w-full rounded-lg border px-2.5 text-sm';
	const uid = $props.id();
	// svelte-ignore state_referenced_locally -- the form is remounted per document
	let period = $state<'day' | 'month'>(value.length === 7 ? 'month' : 'day');
	/** The day entered before a month was chosen: switching back brings it back. */
	let day = '';
	// svelte-ignore state_referenced_locally
	let chosenYear = $state(value ? Number(value.slice(0, 4)) : year);
	const month = $derived(period === 'month' && value ? Number(value.slice(5, 7)) : 0);
	const years = $derived([...new Set([year - 2, year - 1, year, year + 1, chosenYear])].filter((y) => y > 0).sort((a, b) => a - b));
	const monthNames = $derived(Array.from({ length: 12 }, (_, i) => new Intl.DateTimeFormat(i18n.locale, { month: 'long', timeZone: 'UTC' }).format(new Date(Date.UTC(2000, i, 1)))));

	function choose(next: 'day' | 'month') {
		if (next === period) return;
		period = next;
		if (next === 'month') {
			day = value;
			if (day) chosenYear = Number(day.slice(0, 4));
			value = day.slice(0, 7);
		} else value = day;
	}
	const setMonth = (y: number, m: number) => {
		chosenYear = y;
		value = m ? `${y}-${String(m).padStart(2, '0')}` : '';
	};
	const describedby = $derived([hint && `${uid}-hint`, problem && `${uid}-problem`].filter(Boolean).join(' ') || undefined);
</script>

<fieldset class="space-y-2 text-sm" data-testid="invoice-service">
	<legend class="mb-1">{label}</legend>
	<div class="flex flex-wrap items-center gap-2">
		{#each ['day', 'month'] as const as option (option)}
			<label
				class="border-input bg-background text-muted-foreground has-checked:border-ui-accent-ink has-checked:text-ui-accent-ink has-focus-visible:ring-ring/50 flex h-10 cursor-pointer items-center rounded-lg border px-3 has-checked:font-semibold has-focus-visible:ring-3"
			>
				<input type="radio" class="sr-only" name={`${uid}-period`} checked={period === option} onchange={() => choose(option)} data-testid={`invoice-service-by-${option}`} />
				{tx(`invoice.form.service.${option}`)}
			</label>
		{/each}
		{#if period === 'day'}
			<div class="min-w-44 flex-1 sm:max-w-56">
				<Input type="date" bind:value aria-label={label} aria-invalid={!!problem} aria-describedby={describedby} data-testid="invoice-delivery-date" />
			</div>
		{:else}
			<div class="flex min-w-60 flex-1 gap-2 sm:max-w-80">
				<select class={selectClass} value={String(month || '')} onchange={(e) => setMonth(chosenYear, Number(e.currentTarget.value))} aria-label={tx('invoice.form.service.month')} aria-invalid={!!problem} aria-describedby={describedby} data-testid="invoice-service-month">
					<option value="">{tx('invoice.form.service.choose')}</option>
					{#each monthNames as name, i (i)}<option value={String(i + 1)}>{name}</option>{/each}
				</select>
				<select class={`${selectClass} max-w-24`} value={String(chosenYear)} onchange={(e) => setMonth(Number(e.currentTarget.value), month)} aria-label={tx('invoice.form.service.year')} data-testid="invoice-service-year">
					{#each years as y (y)}<option value={String(y)}>{y}</option>{/each}
				</select>
			</div>
		{/if}
	</div>
	{#if problem}<p id={`${uid}-problem`} class="text-destructive text-xs">{problem}</p>{/if}
	{#if hint}<p id={`${uid}-hint`} class="text-muted-foreground text-xs">{hint}</p>{/if}
</fieldset>
