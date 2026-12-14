import { randomUUID } from 'node:crypto';
import type { DmsContext } from './dms.ts';

/**
 * Mock of the document settings (card 22D52A15, contracts/openapi.yaml): operator values for the installation, tenant values
 * below them. Test double with synthetic data only.
 *
 * Behaviour that tests rely on:
 * - The installation starts as if the environment values had been taken over once at the first start: the quota is 5 GiB and
 *   `env_import` lists the variable (`DMS_TENANT_QUOTA_BYTES`). A reset restores this state.
 * - Effective value = tenant value, else operator value, else the program default. Upload size = the smaller of tenant value and
 *   the operator's upper limit. Text recognition runs only if the operator allows it.
 * - Tenant side: the owner changes retention years, upload size (up to the cap) and text recognition (only if allowed);
 *   `quota_bytes` is the operator's alone (422 `operator_only`).
 */

export const SETTINGS_DEFAULTS = { ocr_enabled: true, max_upload_bytes: 100 * 1024 * 1024, default_quota_bytes: 1024 * 1024 * 1024 * 1024, default_retention_years: 10 };
export const MOCK_ENV_QUOTA = 5 * 1024 * 1024 * 1024;

interface OperatorState {
	ocr_enabled: boolean | null;
	max_upload_bytes: number | null;
	default_quota_bytes: number | null;
	default_retention_years: number | null;
	env_import: { names: string[]; at: string | null };
}
interface TenantState {
	quota_bytes: number | null;
	max_upload_bytes: number | null;
	retention_years: number | null;
	ocr_enabled: boolean | null;
}

type Fail = (status: number, code: string, title: string) => never;

function initialOperator(): OperatorState {
	return { ocr_enabled: null, max_upload_bytes: null, default_quota_bytes: MOCK_ENV_QUOTA, default_retention_years: null, env_import: { names: ['DMS_TENANT_QUOTA_BYTES'], at: '2026-12-01T08:00:00Z' } };
}

type FieldErrors = { field: string; code: string }[];
/** Problem body of the real backend for field errors (code `validation_failed`, list `errors`). */
const invalid = (errors: FieldErrors) => ({ type: 'https://hub.example.org/problems/validation_failed', title: 'Eingabe ungueltig', status: 422, code: 'validation_failed', request_id: randomUUID(), errors });

const isInt = (v: unknown, min: number, max = Number.MAX_SAFE_INTEGER): v is number => typeof v === 'number' && Number.isInteger(v) && v >= min && v <= max;

export function createSettingsMock(usedBytes: (tenant: string) => number) {
	let op = initialOperator();
	let tenants = new Map<string, TenantState>();

	const reset = () => {
		op = initialOperator();
		tenants = new Map();
	};
	const tenantState = (id: string): TenantState => {
		let s = tenants.get(id);
		if (!s) tenants.set(id, (s = { quota_bytes: null, max_upload_bytes: null, retention_years: null, ocr_enabled: null }));
		return s;
	};
	const effective = (id: string) => {
		const t = tenantState(id);
		const ocrAllowed = op.ocr_enabled ?? SETTINGS_DEFAULTS.ocr_enabled;
		const cap = op.max_upload_bytes ?? SETTINGS_DEFAULTS.max_upload_bytes;
		return {
			ocr_allowed: ocrAllowed,
			ocr_enabled: ocrAllowed && (t.ocr_enabled ?? true),
			max_upload_limit: cap,
			max_upload_bytes: Math.min(t.max_upload_bytes ?? cap, cap),
			retention_default: op.default_retention_years ?? SETTINGS_DEFAULTS.default_retention_years,
			retention_years: t.retention_years ?? op.default_retention_years ?? SETTINGS_DEFAULTS.default_retention_years,
			quota_bytes: t.quota_bytes ?? op.default_quota_bytes ?? SETTINGS_DEFAULTS.default_quota_bytes
		};
	};

	const tenantJSON = (id: string) => {
		const t = tenantState(id);
		return { ...effective(id), used_bytes: usedBytes(id), own: { ocr_enabled: t.ocr_enabled, max_upload_bytes: t.max_upload_bytes, retention_years: t.retention_years } };
	};
	const operatorJSON = (list: { id: string; name: string }[]) => ({
		ocr_enabled: op.ocr_enabled,
		max_upload_bytes: op.max_upload_bytes,
		default_quota_bytes: op.default_quota_bytes,
		default_retention_years: op.default_retention_years,
		defaults: SETTINGS_DEFAULTS,
		env_import: op.env_import,
		tenants: list.map((t) => ({ id: t.id, name: t.name, quota_bytes: tenantState(t.id).quota_bytes, effective_quota_bytes: effective(t.id).quota_bytes, used_bytes: usedBytes(t.id) }))
	});

	/** `PUT` bodies: absent keeps, `null` resets, a value sets. Returns the field errors. */
	function pick<T>(body: Record<string, unknown>, key: string, ok: (v: unknown) => boolean, errors: FieldErrors, apply: (v: T | null) => void) {
		if (!(key in body)) return;
		const v = body[key];
		if (v === null) return apply(null);
		if (!ok(v)) return void errors.push({ field: key, code: 'invalid' });
		apply(v as T);
	}

	/** `/api/v1/operator/dms/settings...` (operator only; the caller checks the flag). */
	function handleOperator(method: string, parts: string[], body: Record<string, unknown>, list: { id: string; name: string }[], send: (status: number, body?: unknown) => void, fail: Fail): void {
		if (parts.length === 0 && method === 'GET') return send(200, operatorJSON(list));
		if (parts.length === 0 && method === 'PUT') {
			const errors: FieldErrors = [];
			pick<boolean>(body, 'ocr_enabled', (v) => typeof v === 'boolean', errors, (v) => (op.ocr_enabled = v));
			pick<number>(body, 'max_upload_bytes', (v) => isInt(v, 1), errors, (v) => (op.max_upload_bytes = v));
			pick<number>(body, 'default_quota_bytes', (v) => isInt(v, 1), errors, (v) => (op.default_quota_bytes = v));
			pick<number>(body, 'default_retention_years', (v) => isInt(v, 0, 100), errors, (v) => (op.default_retention_years = v));
			if (errors.length > 0) return send(422, invalid(errors));
			return send(200, operatorJSON(list));
		}
		if (parts[0] === 'tenants' && parts.length === 2 && method === 'PUT') {
			if (!list.some((t) => t.id === parts[1])) fail(404, 'not_found', 'Nicht gefunden');
			if (body.quota_bytes !== null && !isInt(body.quota_bytes, 1)) return send(422, invalid([{ field: 'quota_bytes', code: 'invalid' }]));
			tenantState(parts[1]).quota_bytes = body.quota_bytes as number | null;
			return send(200, { tenant_id: parts[1], quota_bytes: tenantState(parts[1]).quota_bytes, effective_quota_bytes: effective(parts[1]).quota_bytes });
		}
		fail(404, 'not_found', 'Nicht gefunden');
	}

	/** `/api/v1/tenants/{t}/dms/settings`; `ctx.parts` is `['dms', 'settings']`. Returns false for other paths. */
	function handleTenant(ctx: DmsContext): boolean {
		if (ctx.parts.length !== 2 || ctx.parts[1] !== 'settings') return false;
		if (ctx.method === 'GET') {
			if (!ctx.permissions.includes('dms.settings.read')) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
			ctx.send(200, tenantJSON(ctx.tenantId));
			return true;
		}
		if (ctx.method === 'PUT') {
			if (!ctx.permissions.includes('dms.settings.manage')) ctx.fail(403, 'forbidden', 'Keine Berechtigung');
			const body = ctx.json;
			if ('quota_bytes' in body) return ctx.send(422, invalid([{ field: 'quota_bytes', code: 'operator_only' }])), true;
			const errors: FieldErrors = [];
			const t = tenantState(ctx.tenantId);
			const cap = op.max_upload_bytes ?? SETTINGS_DEFAULTS.max_upload_bytes;
			const allowed = op.ocr_enabled ?? SETTINGS_DEFAULTS.ocr_enabled;
			pick<boolean>(body, 'ocr_enabled', (v) => typeof v === 'boolean', errors, (v) => {
				if (v === true && !allowed) errors.push({ field: 'ocr_enabled', code: 'disabled_by_operator' });
				else t.ocr_enabled = v;
			});
			pick<number>(body, 'max_upload_bytes', (v) => isInt(v, 1), errors, (v) => {
				if (v !== null && v > cap) errors.push({ field: 'max_upload_bytes', code: 'exceeds_operator_limit' });
				else t.max_upload_bytes = v;
			});
			pick<number>(body, 'retention_years', (v) => isInt(v, 0, 100), errors, (v) => (t.retention_years = v));
			if (errors.length > 0) return ctx.send(422, invalid(errors)), true;
			ctx.send(200, tenantJSON(ctx.tenantId));
			return true;
		}
		return false;
	}

	return { reset, handleOperator, handleTenant };
}
