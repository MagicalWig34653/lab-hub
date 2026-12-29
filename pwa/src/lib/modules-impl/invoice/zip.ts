export interface ZipEntry {
	name: string;
	/** The unpacked content, or only its first bytes. */
	read(limit?: number): Promise<Uint8Array>;
}

/** The files in a ZIP as macOS makes it ("Komprimieren"). Only the parts asked for are read and unpacked. `null`: no (readable) ZIP. */
export async function readZip(file: Blob): Promise<ZipEntry[] | null> {
	const tail = new Uint8Array(await file.slice(-65_557).arrayBuffer());
	const end = new DataView(tail.buffer);
	let at = tail.length - 22;
	while (at >= 0 && end.getUint32(at, true) !== 0x06054b50) at--;
	if (at < 0) return null;
	const [size, start] = [end.getUint32(at + 12, true), end.getUint32(at + 16, true)];
	const directory = await file.slice(start, start + size).arrayBuffer();
	const view = new DataView(directory);
	const entries: ZipEntry[] = [];
	for (let i = 0; i + 46 <= directory.byteLength && view.getUint32(i, true) === 0x02014b50; ) {
		const [flags, method, packed, local] = [view.getUint16(i + 8, true), view.getUint16(i + 10, true), view.getUint32(i + 20, true), view.getUint32(i + 42, true)];
		const nameLength = view.getUint16(i + 28, true);
		const name = new TextDecoder().decode(new Uint8Array(directory, i + 46, nameLength));
		i += 46 + nameLength + view.getUint16(i + 30, true) + view.getUint16(i + 32, true);
		// folders, the extra files of macOS, encrypted or unusually packed entries
		if (name.endsWith('/') || name.startsWith('__MACOSX/') || flags & 1 || (method !== 0 && method !== 8)) continue;
		entries.push({
			name,
			async read(limit = Infinity) {
				const head = new DataView(await file.slice(local, local + 30).arrayBuffer());
				const from = local + 30 + head.getUint16(26, true) + head.getUint16(28, true);
				const raw = file.slice(from, from + packed).stream();
				return collect(method === 8 ? raw.pipeThrough(new DecompressionStream('deflate-raw')) : raw, limit);
			}
		});
	}
	return entries;
}

async function collect(stream: ReadableStream<Uint8Array>, limit: number): Promise<Uint8Array> {
	if (limit === Infinity) return new Uint8Array(await new Response(stream as ReadableStream<Uint8Array<ArrayBuffer>>).arrayBuffer());
	const out: number[] = [];
	const reader = stream.getReader();
	while (out.length < limit) {
		const { done, value } = await reader.read();
		if (done) break;
		out.push(...value.subarray(0, limit - out.length));
	}
	await reader.cancel().catch(() => {});
	return Uint8Array.from(out);
}
