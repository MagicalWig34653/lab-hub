import { describe, expect, it } from 'vitest';
import { folders } from './folders.svelte';

describe('folder names', () => {
	it('finds a folder whatever the case of the ID: the table and the tree differ', () => {
		folders.tree = [{ id: '7A3F0C1E-0000-4000-8000-00000000000A', name: 'Wohnung' } as never];
		expect(folders.name('7a3f0c1e-0000-4000-8000-00000000000a')).toBe('Wohnung');
		expect(folders.name(null)).toBe('');
	});
});
