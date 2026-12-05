/** Logic of the scan page (WP-BR3): preselection, what may be started or commanded, text keys. The hub decides; this only mirrors it. */
import type { DmsScanDevice, DmsScanJob } from '#lib/api/client';

export interface ScanChoice {
	source: DmsScanJob['params']['source'];
	resolution: number;
	color: DmsScanJob['params']['color'];
}

const prefer = <T>(values: readonly T[], wanted: T): T => (values.includes(wanted) ? wanted : values[0]);

/** Same defaults as the hub (flatbed, 300 dpi, color), otherwise the first value the device reports. */
export function defaultChoice({ capabilities: c }: DmsScanDevice): ScanChoice {
	return { source: prefer(c.sources, 'flatbed'), resolution: prefer(c.resolutions, 300), color: prefer(c.color_modes, 'color') };
}

/** Two devices of the same model report the same name: number them so they can be told apart. */
export function deviceLabels(devices: DmsScanDevice[]): Record<string, string> {
	const total = new Map<string, number>();
	for (const d of devices) total.set(d.name, (total.get(d.name) ?? 0) + 1);
	const seen = new Map<string, number>();
	return Object.fromEntries(
		devices.map((d) => {
			const n = (seen.get(d.name) ?? 0) + 1;
			seen.set(d.name, n);
			return [d.id, total.get(d.name)! > 1 ? `${d.name} (${n})` : d.name];
		})
	);
}

export function startBlock(device: DmsScanDevice): 'offline' | 'busy' | null {
	if (!device.online) return 'offline';
	return device.busy ? 'busy' : null;
}

export const isOpen = (job: DmsScanJob): boolean => !['done', 'failed', 'cancelled'].includes(job.state);

export function actionsFor(job: DmsScanJob): { next: boolean; finish: boolean; cancel: boolean } {
	const page = job.state === 'waiting_for_page' && !job.command;
	const cancel = isOpen(job) && job.state !== 'uploading' && job.command !== 'cancel';
	return { next: page, finish: page, cancel };
}

export function statusKey(job: DmsScanJob): string {
	if (isOpen(job) && job.command === 'cancel') return 'dms.scan.state.cancelling';
	return `dms.scan.state.${job.state}`;
}

const failures = ['bridge_lost', 'expired', 'device_unknown', 'params_invalid', 'scan_failed', 'scan_timeout', 'no_documents', 'too_many_pages', 'too_large', 'page_invalid', 'pdf_failed', 'upload_rejected', 'upload_expired', 'bridge_error'];

export const failureKey = (code: string | undefined): string => `dms.scan.error.${code && failures.includes(code) ? code : 'unknown'}`;
