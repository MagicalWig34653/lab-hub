<script lang="ts">
	import { i18n, t } from '#lib/i18n/index.svelte';

	let { id, value = $bindable(''), disabled = false, invalid = false, describedby, testid }: { id: string; value?: string; disabled?: boolean; invalid?: boolean; describedby?: string; testid?: string } = $props();

	// ISO 3166-1 alpha-2; the names come from the browser in the chosen language
	const CODES =
		'AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW'.split(' ');
	const NEAR = ['DE', 'AT', 'CH'];
	const names = $derived(new Intl.DisplayNames([i18n.locale], { type: 'region' }));
	const others = $derived(CODES.filter((c) => !NEAR.includes(c)).sort((a, b) => names.of(a)!.localeCompare(names.of(b)!, i18n.locale)));
</script>

<select
	{id}
	bind:value
	{disabled}
	aria-invalid={invalid}
	aria-describedby={describedby}
	class="border-input bg-background h-10 w-full rounded-lg border px-2.5 text-sm disabled:bg-muted! disabled:opacity-100"
	data-testid={testid}
>
	<option value="">{t('common.notSpecified')}</option>
	{#each NEAR as code (code)}<option value={code}>{names.of(code)}</option>{/each}
	<hr />
	{#each others as code (code)}<option value={code}>{names.of(code)}</option>{/each}
</select>
