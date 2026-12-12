/** DMS permission names (backend `DMSModule.permissions`). They are not texts; the i18n tests skip this file. */
export const P = {
	documentTrash: 'dms.document.trash',
	documentPurge: 'dms.document.purge',
	documentRetention: 'dms.document.retention',
	documentUpdate: 'dms.document.update',
	suggestionRead: 'dms.suggestion.read',
	suggestionDecide: 'dms.suggestion.decide',
	ruleRead: 'dms.rule.read',
	ruleManage: 'dms.rule.manage',
	masterManage: 'dms.master.manage',
	tagManage: 'dms.tag.manage',
	integrityRun: 'dms.integrity.run',
	exportRun: 'dms.export.run',
	importRead: 'dms.import.read',
	importManage: 'dms.import.manage',
	sourceRead: 'dms.source.read',
	sourceManage: 'dms.source.manage',
	documentCreate: 'dms.document.create',
	scanUse: 'dms.scan.use'
} as const;

/** The only API token scope of the backend (share/scan API). */
export const TOKEN_SCOPE = 'dms.upload' as const;
export const BRIDGE_SCOPE = 'dms.scan.bridge' as const;
export const MCP_SCOPES = ['dms.read', 'dms.suggest'] as const;

/** Object type of a document in the core links (K5). Not a text. */
export const LINK_DOC_TYPE = 'dms.document';
