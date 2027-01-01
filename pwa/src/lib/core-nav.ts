import Building2 from '@lucide/svelte/icons/building-2';
import FileText from '@lucide/svelte/icons/file-text';
import MessageSquareText from '@lucide/svelte/icons/message-square-text';
import HardDriveDownload from '@lucide/svelte/icons/hard-drive-download';
import LayoutDashboard from '@lucide/svelte/icons/layout-dashboard';
import Monitor from '@lucide/svelte/icons/monitor';
import Palette from '@lucide/svelte/icons/palette';
import Plug from '@lucide/svelte/icons/plug';
import Puzzle from '@lucide/svelte/icons/puzzle';
import Shield from '@lucide/svelte/icons/shield';
import Smartphone from '@lucide/svelte/icons/smartphone';
import UserRound from '@lucide/svelte/icons/user-round';
import UserCog from '@lucide/svelte/icons/user-cog';
import Users from '@lucide/svelte/icons/users';
import type { SidebarGroup, SidebarItem } from '#lib/modules/sidebar';

/** Core part of the sidebar: the start page and the settings group (WP-F4c). Modules add their own groups between them. */
export const coreStart: SidebarItem = { id: 'core.dashboard', path: '/dashboard', labelKey: 'nav.dashboard', icon: LayoutDashboard, testId: 'nav-dashboard' };

/** `isOperator`: the operator also reaches the module page without a tenant permission (installation switch, WP-ST5) and,
 *  alone, the accounts (card 093FA4B6) and the backup page (card 2EB68EE8: a backup holds the whole installation) and where feedback goes (card E0C68776). */
export function coreSettings(can: (permission: string) => boolean, isOperator = false): SidebarGroup {
	const defs = [
		{ id: 'profile', labelKey: 'settings.profile', icon: UserRound },
		{ id: 'appearance', labelKey: 'settings.appearance', icon: Palette },
		{ id: 'security', labelKey: 'settings.security', icon: Shield },
		{ id: 'sessions', labelKey: 'settings.sessions', icon: Monitor },
		{ id: 'devices', labelKey: 'settings.devices', icon: Smartphone },
		{ id: 'modules', labelKey: 'settings.modules', icon: Puzzle, permission: 'tenant.module.manage' },
		{ id: 'documents', labelKey: 'settings.documents', icon: FileText, permission: 'dms.settings.read' },
		{ id: 'companies', labelKey: 'settings.companies', icon: Building2 },
		{ id: 'members', labelKey: 'settings.members', icon: Users, permission: 'tenant.member.read' },
		{ id: 'webhooks', labelKey: 'settings.webhooks', icon: Plug, permission: 'tenant.webhook.read' },
		{ id: 'users', labelKey: 'settings.users', icon: UserCog, operatorOnly: true },
		{ id: 'backup', labelKey: 'settings.backup', icon: HardDriveDownload, operatorOnly: true },
		{ id: 'feedback', labelKey: 'settings.feedback', icon: MessageSquareText, operatorOnly: true }
	] as const;
	return {
		id: 'settings',
		labelKey: 'nav.settings',
		defaultOpen: false,
		toggleTestId: 'nav-settings',
		items: defs
			.filter((d) => ('operatorOnly' in d ? isOperator : !('permission' in d) || can(d.permission) || (isOperator && d.id === 'modules')))
			.map((d) => ({ id: `core.${d.id}`, path: `/settings/${d.id}`, labelKey: d.labelKey, icon: d.icon, testId: `settings-tab-${d.id}`, exact: true }))
	};
}
