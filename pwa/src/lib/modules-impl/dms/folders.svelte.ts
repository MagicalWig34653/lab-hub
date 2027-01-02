import { dmsApi, type DmsAutoFolder, type DmsFolder } from '#lib/api/client';
import { localToday } from './overview';

/** Folders and automatic folders of the current company, shared by the sidebar and the list (card 62A39513). */
class Folders {
	tenant = $state<string | null>(null);
	tree = $state<DmsFolder[]>([]);
	inbox = $state(0);
	auto = $state<DmsAutoFolder[]>([]);
	groups = $state<Record<string, { key: string; name?: string | null; documents: number }[]>>({});
	loaded = $state(false);
	failed = $state<unknown>(null);
	/** Files dropped on a folder of the sidebar; the list takes them over. */
	dropped = $state.raw<{ files: File[]; folder: string } | null>(null);
	#run = 0;

	async load(tenant: string): Promise<void> {
		const run = ++this.#run;
		if (tenant !== this.tenant) {
			this.tenant = tenant;
			this.tree = [];
			this.auto = [];
			this.groups = {};
			this.loaded = false;
		}
		try {
			const [tree, auto] = await Promise.all([dmsApi.folders(tenant), dmsApi.autoFolders(tenant)]);
			if (run !== this.#run) return;
			this.tree = tree.items;
			this.inbox = tree.inbox;
			this.auto = auto.items;
			this.failed = null;
			this.loaded = true;
		} catch (error) {
			if (run === this.#run) this.failed = error;
		}
	}

	async loadGroups(id: string): Promise<void> {
		if (!this.tenant) return;
		this.groups[id] = (await dmsApi.autoFolderGroups(this.tenant, id, localToday())).items;
	}

	/** After a change to documents or folders: counts are read again. */
	async refresh(): Promise<void> {
		if (!this.tenant) return;
		const open = Object.keys(this.groups);
		await this.load(this.tenant);
		for (const id of open) if (this.auto.some((a) => a.id === id)) await this.loadGroups(id).catch(() => undefined);
	}

	name(id: string | null | undefined): string {
		// the table sends lower-case IDs, the tree upper-case ones
		const key = id?.toUpperCase();
		return (key && this.tree.find((f) => f.id.toUpperCase() === key)?.name) || '';
	}

	/** Every folder with its depth, parents before children, names sorted. */
	flat(): { folder: DmsFolder; depth: number }[] {
		const out: { folder: DmsFolder; depth: number }[] = [];
		const walk = (parent: string | null, depth: number) => {
			for (const folder of this.tree.filter((f) => (f.parent_id ?? null) === parent).sort((a, b) => a.name.localeCompare(b.name))) {
				out.push({ folder, depth });
				walk(folder.id, depth + 1);
			}
		};
		walk(null, 0);
		return out;
	}
}

export const folders = new Folders();
