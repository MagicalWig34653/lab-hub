import Fluent
import XCTest
@testable import HubCore
@testable import HubKit
@testable import HubModuleDMS
@testable import HubModuleInvoice

/// WP-ST3: Die in `_fluent_migrations` gespeicherten Namen und ihre Reihenfolge sind Teil jeder Bestandsdatenbank. Ein Umbau (z. B. Typ in ein anderes
/// Target) darf sie nicht verändern, sonst laufen Migrationen erneut. Neue Migrationen werden hier am Ende ihres Blocks ergänzt. Keine Datenbank nötig.
final class MigrationNamesTests: XCTestCase {
    func testAKST3_3_storedMigrationNamesAndOrderAreUnchanged() {
        let names = (HubMigrations.all + InstalledModules.all.flatMap(\.migrations)).map(\.name)
        XCTAssertEqual(names, [
            "001_schema_version", "002_counters", "003_idempotency_keys", "004_jobs", "005_files", "006_users", "007_passkey_credentials",
            "008_sessions", "009_invitations", "010_recovery_codes", "011_audit_log", "012_auth_support", "013_tenants", "014_modules",
            "015_contacts", "017_jobs_priority", "018_audit_hardening", "019_audit_trigger_privilege", "020_api_tokens",
            "dms_026_api_token_tenant", "021_idempotency_lease", "022_user_accent", "023_object_chunk_age", "024_device_logins", "025_mcp_audit", "026_oauth", "027_backup_status", "028_backup_settings", "029_events_webhooks",  // gitleaks:allow (Migrationsname, kein Schlüssel)
            "031_backup_space", "032_user_management", "030_contact_erasure", "034_document_filings", "035_document_filing_kind",
            "033_table_retention", "036_reminders",
            "dms_016_core", "dms_017_ingest", "dms_018_search", "dms_019_ocr", "dms_020_rules", "dms_021_revision", "dms_022_sources",
            "dms_023_import", "dms_024_extraction", "dms_025_document_source", "dms_027_ocr_quarantine_sync", "dms_028_scan_bridge",
            "dms_032_export_expiry", "dms_046_change_feed", "dms_039_thumbnails", "dms_048_saved_views", "dms_049_ai_suggestions", "dms_050_ai_suggestion_kinds", "dms_051_settings", "dms_052_document_origin", "dms_053_contact_erasure", "dms_054_record_filing", "dms_055_folders", "dms_056_contact_suggestion_erasure", "dms_057_mail_body_rules", "dms_058_filing_kind", "dms_059_corrections", "dms_061_rule_suggestion_erasure", "dms_062_reminder_cleanup",
            "invoice_027_master", "invoice_028_documents", "invoice_029_payments", "invoice_030_render", "invoice_031_layouts",
            "invoice_033_einvoice", "invoice_034_einvoice_policy", "invoice_035_sync_import", "invoice_036_change_feed", "invoice_037_change_feed_kinds", "invoice_038_client_ref", "invoice_039_change_feed_core_links", "invoice_040_sync_devices", "invoice_041_foreign_orders", "invoice_042_expenses", "invoice_043_payment_direction", "invoice_044_expense_reverse_charge", "invoice_045_expense_useful_life", "invoice_047_change_feed_lock", "invoice_048_reporting_settings", "invoice_049_report_pdf", "invoice_052_positional_layouts", "invoice_053_takeover", "invoice_054_series_start", "invoice_055_document_texts", "invoice_056_contact_erasure", "invoice_057_document_filing", "invoice_058_standard_logo", "invoice_059_filing_kind",
        ])
    }
}
