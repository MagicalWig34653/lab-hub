import { systemApi, type BackupStatus } from '#lib/api/client';

// One answer for the warning on every page and for the backup page, so the two cannot disagree.
export const backup = $state<{ status: BackupStatus | null }>({ status: null });

/** If the request fails, the last answer stays (the page reports the outage). */
export async function refreshBackup() {
	try {
		backup.status = await systemApi.backup();
	} catch {
		// the next round asks again
	}
}
