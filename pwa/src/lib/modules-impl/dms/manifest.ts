import FileText from '@lucide/svelte/icons/file-text';
import type { ModuleManifest } from '#lib/modules/manifest';
import { adminDe, adminEn } from './messages-admin';
import { importDe, importEn } from './messages-import';
import { listDe, listEn } from './messages-list';
import { overviewDe, overviewEn } from './messages-overview';
import { scanDe, scanEn } from './messages-scan';
import { sourcesDe, sourcesEn } from './messages-sources';
import { dmsNavigation } from './navigation';

/** DMS hook-in (WP-F2 mechanism, WP-F4 pages): routes live below `src/routes/(app)/dms/`, components next to this file. */
export const dmsManifest: ModuleManifest = {
	key: 'dms',
	routePrefix: '/dms',
	icon: FileText,
	navigation: dmsNavigation,
	messages: {
		de: {
			'nav.dms': 'docs',
			'nav.dms.about': 'Dokumente ablegen, durchsuchen und wiederfinden. Im Menü unter „docs“.',
			'dms.noPermission': 'Für die Dokumente fehlt die Berechtigung. Wer die Firma verwaltet, kann sie dir geben.',

			'dms.upload.title': 'Hochladen',
			'dms.upload.hint': 'Dateien hierher ziehen oder auswählen (PDF, PNG, JPEG, TIFF, WebP).',
			'dms.upload.choose': 'Dateien auswählen',
			'dms.upload.state.waiting': 'Wartet auf Upload …',
			'dms.upload.state.uploading': 'Wird hochgeladen … {percent} %',
			'dms.upload.state.processing': 'Wird verarbeitet …',
			'dms.upload.state.storing': 'Wird gespeichert …',
			'dms.upload.state.done': 'Fertig.',
			'dms.upload.state.duplicate': 'Duplikat: Ein Dokument mit identischem Inhalt existiert bereits. Die Datei wurde trotzdem gespeichert.',
			'dms.upload.state.quarantine': 'Quarantäne: Die Verarbeitung ist dauerhaft fehlgeschlagen ({code}). Das Original bleibt erhalten.',
			'dms.upload.error.unsupported': 'Dieser Dateityp wird nicht unterstützt. Erlaubt sind PDF, PNG, JPEG, TIFF und WebP.',
			'dms.upload.error.tooLarge': 'Die Datei ist zu groß.',
			'dms.upload.error.quota': 'Der Speicherplatz dieser Firma ist aufgebraucht. Bitte Dokumente endgültig entfernen oder den Betreiber um mehr Speicher bitten.',
			'dms.upload.open': 'Öffnen',
			'dms.upload.openExisting': 'Vorhandenes Dokument öffnen',
			'dms.upload.retry': 'Erneut versuchen',
			'dms.upload.dismiss': 'Entfernen',

			'dms.list.empty': 'Hier sind keine Dokumente. Lade eine Datei hoch.',
			'dms.list.trashEmpty': 'Der Papierkorb ist leer.',
			'dms.list.more': 'Mehr laden',


			'dms.filter.all': 'Alle',
			'dms.filter.dateFrom': 'Datum von',
			'dms.filter.dateTo': 'Datum bis',

			'dms.field.title': 'Titel',
			'dms.field.date': 'Datum',
			'dms.field.type': 'Art',
			'dms.field.correspondent': 'Korrespondent',
			'dms.field.tags': 'Tags',
			'dms.field.asn': 'ASN',
			'dms.field.status': 'Status',
			'dms.field.received': 'Eingang',
			'dms.field.file': 'Datei',
			'dms.field.pages': '{count} Seiten',
			'dms.field.sha': 'SHA-256',

			'dms.status.processing': 'In Verarbeitung',
			'dms.status.needsReview': 'Zu prüfen',
			'dms.status.archived': 'Archiviert',
			'dms.status.quarantine': 'Quarantäne',
			'dms.processing.retry': 'Verarbeitung erneut starten',
			'dms.processing.phase.pending': 'Wartet auf die Verarbeitung …',
			'dms.processing.phase.queued': 'In der Warteschlange für die Texterkennung …',
			'dms.processing.phase.processing': 'Text wird erkannt …',
			'dms.processing.phase.retrying': 'Vorübergehender Fehler, die Verarbeitung wird wiederholt …',

			'dms.detail.back': 'Zurück zur Liste',
			'dms.detail.loadHint': 'Prüfe deine Verbindung und versuche es noch einmal. Das Dokument selbst ist davon nicht betroffen.',
			'dms.detail.download': 'Original herunterladen',
			'dms.detail.noDownload': 'Das Original kann mit deiner Rolle nicht heruntergeladen werden.',
			'dms.detail.quarantineText': 'Die Verarbeitung ist dauerhaft fehlgeschlagen ({code}). Das Original bleibt erhalten, ist aber nicht durchsuchbar.',

			'dms.preview.title': 'Vorschau',
			'dms.preview.frame': 'Vorschau von {title}',
			'dms.preview.none': 'Keine Vorschau verfügbar.',
			'dms.preview.loading': 'Vorschau wird geladen …',

			'dms.edit.title': 'Metadaten',
			'dms.edit.save': 'Speichern',
			'dms.edit.saved': 'Gespeichert.',
			'dms.edit.reload': 'Aktuellen Stand laden (eigene Änderungen verwerfen)',
			'dms.edit.none': '– keine –',
			'dms.edit.titleRequired': 'Der Titel darf nicht leer sein.',
			'dms.edit.readOnly': 'Mit deiner Rolle kannst du die Metadaten nur lesen.',

			'dms.actions.title': 'Aktionen',
			'dms.actions.archive': 'Archivieren',
			'dms.actions.archiveHint': 'Vergibt die Archivnummer (ASN) dauerhaft.',

			'dms.trash.banner': 'Dieses Dokument liegt im Papierkorb.',
			'dms.trash.reasonLabel': 'Grund',
			'dms.trash.reasonRequired': 'Bitte gib einen Grund an.',
			'dms.trash.action': 'In den Papierkorb',
			'dms.trash.restore': 'Wiederherstellen',
			...adminDe,
			...sourcesDe,
			...overviewDe,
			...importDe,
			...scanDe,
			...listDe
		},
		en: {
			'nav.dms': 'docs',
			'nav.dms.about': 'Store documents, search them and find them again. In the menu under “docs”.',
			'dms.noPermission': 'You lack the permission to view documents. Whoever manages the company can grant it.',

			'dms.upload.title': 'Upload',
			'dms.upload.hint': 'Drop files here or choose them (PDF, PNG, JPEG, TIFF, WebP).',
			'dms.upload.choose': 'Choose files',
			'dms.upload.state.waiting': 'Waiting to upload …',
			'dms.upload.state.uploading': 'Uploading … {percent} %',
			'dms.upload.state.processing': 'Processing …',
			'dms.upload.state.storing': 'Saving …',
			'dms.upload.state.done': 'Done.',
			'dms.upload.state.duplicate': 'Duplicate: a document with identical content already exists. The file was stored anyway.',
			'dms.upload.state.quarantine': 'Quarantine: processing failed permanently ({code}). The original is kept.',
			'dms.upload.error.unsupported': 'This file type is not supported. Allowed: PDF, PNG, JPEG, TIFF and WebP.',
			'dms.upload.error.tooLarge': 'The file is too large.',
			'dms.upload.error.quota': 'This company has run out of storage. Remove documents permanently or ask the operator for more space.',
			'dms.upload.open': 'Open',
			'dms.upload.openExisting': 'Open existing document',
			'dms.upload.retry': 'Try again',
			'dms.upload.dismiss': 'Remove',

			'dms.list.empty': 'There are no documents here. Upload a file.',
			'dms.list.trashEmpty': 'The trash is empty.',
			'dms.list.more': 'Load more',


			'dms.filter.all': 'All',
			'dms.filter.dateFrom': 'Date from',
			'dms.filter.dateTo': 'Date to',

			'dms.field.title': 'Title',
			'dms.field.date': 'Date',
			'dms.field.type': 'Kind',
			'dms.field.correspondent': 'Correspondent',
			'dms.field.tags': 'Tags',
			'dms.field.asn': 'ASN',
			'dms.field.status': 'Status',
			'dms.field.received': 'Received',
			'dms.field.file': 'File',
			'dms.field.pages': '{count} pages',
			'dms.field.sha': 'SHA-256',

			'dms.status.processing': 'Processing',
			'dms.status.needsReview': 'Needs review',
			'dms.status.archived': 'Archived',
			'dms.status.quarantine': 'Quarantine',
			'dms.processing.retry': 'Restart processing',
			'dms.processing.phase.pending': 'Waiting for processing …',
			'dms.processing.phase.queued': 'Queued for text recognition …',
			'dms.processing.phase.processing': 'Recognising text …',
			'dms.processing.phase.retrying': 'Temporary error, processing will be retried …',

			'dms.detail.back': 'Back to the list',
			'dms.detail.loadHint': 'Check your connection and try again. The document itself is not affected.',
			'dms.detail.download': 'Download original',
			'dms.detail.noDownload': 'Your role cannot download the original.',
			'dms.detail.quarantineText': 'Processing failed permanently ({code}). The original is kept but not searchable.',

			'dms.preview.title': 'Preview',
			'dms.preview.frame': 'Preview of {title}',
			'dms.preview.none': 'No preview available.',
			'dms.preview.loading': 'Loading preview …',

			'dms.edit.title': 'Metadata',
			'dms.edit.save': 'Save',
			'dms.edit.saved': 'Saved.',
			'dms.edit.reload': 'Load current version (discard my changes)',
			'dms.edit.none': '– none –',
			'dms.edit.titleRequired': 'The title must not be empty.',
			'dms.edit.readOnly': 'Your role can only read the metadata.',

			'dms.actions.title': 'Actions',
			'dms.actions.archive': 'Archive',
			'dms.actions.archiveHint': 'Assigns the archive serial number (ASN) permanently.',

			'dms.trash.banner': 'This document is in the trash.',
			'dms.trash.reasonLabel': 'Reason',
			'dms.trash.reasonRequired': 'Please enter a reason.',
			'dms.trash.action': 'Move to trash',
			'dms.trash.restore': 'Restore',
			...adminEn,
			...sourcesEn,
			...overviewEn,
			...importEn,
			...scanEn,
			...listEn
		}
	}
};
