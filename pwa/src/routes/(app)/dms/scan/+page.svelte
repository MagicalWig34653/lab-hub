<script lang="ts">
	import DmsPage from '#lib/modules-impl/dms/DmsPage.svelte';
	import { P } from '#lib/modules-impl/dms/permissions';
	import ScanPage from '#lib/modules-impl/dms/ScanPage.svelte';
</script>

<DmsPage permission={P.scanUse} title="dms.nav.scan">
	{#snippet children(tenant)}<ScanPage {tenant} />{/snippet}
</DmsPage>
