import type { WebhookDelivery } from '#lib/api/client';
import type { MessageKey } from '#lib/i18n/index.svelte';

export function eventLabel(type: string): MessageKey {
	switch (type) {
		case 'dms.document.classified': return 'webhooks.event.classified';
		case 'invoice.document.finalized': return 'webhooks.event.finalized';
		default: return 'webhooks.event.other';
	}
}

export function deliveryStatus(delivery: WebhookDelivery): MessageKey {
	switch (delivery.state) {
		case 'delivered': return 'webhooks.state.delivered';
		case 'failed': return 'webhooks.state.failed';
		default: return delivery.last_error && delivery.next_attempt_at ? 'webhooks.state.retry' : 'webhooks.state.waiting';
	}
}

export function deliveryReason(delivery: WebhookDelivery): MessageKey {
	switch (delivery.last_error) {
		case 'http_status':
			return delivery.last_status && delivery.last_status >= 500 ? 'webhooks.delivery.unavailable' : 'webhooks.delivery.rejected';
		case 'unreachable': return 'webhooks.delivery.unreachable';
		case 'target_not_allowed': return 'webhooks.delivery.target';
		case 'local_network_blocked': return 'webhooks.delivery.localNetwork';
		case 'https_required': return 'webhooks.delivery.https';
		case 'target_unresolvable': return 'webhooks.delivery.address';
		case 'secret_key_missing':
		case 'secret_unreadable': return 'webhooks.delivery.signature';
		case 'module_disabled': return 'webhooks.delivery.module';
		case 'worker_crashed': return 'webhooks.delivery.interrupted';
		case 'creator_left': return 'webhooks.delivery.creatorLeft';
		default: return 'webhooks.delivery.unknown';
	}
}
