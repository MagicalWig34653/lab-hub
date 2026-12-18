import { describe, expect, it } from 'vitest';
import { coreSettings } from './core-nav';

const ids = (can: boolean, operator: boolean) => coreSettings(() => can, operator).items.map((i) => i.id);

describe('AK-ST5-3 settings entry for the module page', () => {
	it('is there for a tenant module manager and for the operator, otherwise not', () => {
		expect(ids(true, false)).toContain('core.modules');
		expect(ids(false, true)).toContain('core.modules');
		expect(ids(false, false)).not.toContain('core.modules');
		expect(ids(false, true)).not.toContain('core.members');
	});
});

describe('card 2EB68EE8 settings entry for the backup page', () => {
	it('is there for the instance operator only', () => {
		expect(ids(false, true)).toContain('core.backup');
		expect(ids(true, false)).not.toContain('core.backup');
	});
});
