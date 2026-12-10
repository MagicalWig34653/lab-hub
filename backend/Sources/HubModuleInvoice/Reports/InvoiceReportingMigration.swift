import Fluent
import HubCore

struct CreateInvoiceReportingSettings: AsyncMigration {
    let name = "invoice_048_reporting_settings"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE TABLE invoice_reporting_settings (
                tenant_id uuid PRIMARY KEY REFERENCES tenants(id) ON DELETE CASCADE,
                vat_cash_from date CHECK (vat_cash_from IS NULL OR (extract(month FROM vat_cash_from) = 1 AND extract(day FROM vat_cash_from) = 1)),
                gwg_limit numeric(5,2) NOT NULL DEFAULT 800 CHECK (gwg_limit BETWEEN 0 AND 800),
                pool_years integer[] NOT NULL DEFAULT '{}' CHECK (array_position(pool_years, NULL) IS NULL AND 1 <= ALL(pool_years) AND 9999 >= ALL(pool_years))
            )
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_assigned_year_valid(assigned integer, paid date) RETURNS boolean
            LANGUAGE sql IMMUTABLE AS $$
                SELECT assigned IS NULL OR (paid IS NOT NULL AND assigned BETWEEN 1 AND 9999 AND (
                    (extract(month FROM paid) = 12 AND extract(day FROM paid) >= 22 AND assigned = extract(year FROM paid) + 1)
                    OR (extract(month FROM paid) = 1 AND extract(day FROM paid) <= 10 AND assigned = extract(year FROM paid) - 1)
                ))
            $$
            """,
            """
            ALTER TABLE invoice_expenses ADD COLUMN assigned_year integer,
                ADD CONSTRAINT invoice_expenses_assigned_year CHECK (invoice_assigned_year_valid(assigned_year, paid_on))
            """,
            """
            CREATE TABLE invoice_payment_report_years (
                tenant_id uuid NOT NULL, payment_id uuid NOT NULL, assigned_year integer NOT NULL,
                PRIMARY KEY (tenant_id, payment_id),
                FOREIGN KEY (tenant_id, payment_id) REFERENCES invoice_payments(tenant_id, id)
            )
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_payment_report_year_guard() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE paid date;
            BEGIN
                SELECT paid_on INTO paid FROM invoice_payments WHERE tenant_id = NEW.tenant_id AND id = NEW.payment_id FOR UPDATE;
                IF NOT invoice_assigned_year_valid(NEW.assigned_year, paid) THEN
                    RAISE EXCEPTION 'invalid payment report year' USING ERRCODE = '23514';
                END IF;
                RETURN NEW;
            END $$
            """,
            """
            CREATE TRIGGER invoice_payment_report_year_guard BEFORE INSERT OR UPDATE ON invoice_payment_report_years
                FOR EACH ROW EXECUTE FUNCTION invoice_payment_report_year_guard()
            """,
            """
            CREATE OR REPLACE FUNCTION invoice_payment_report_year_feed() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                PERFORM invoice_log_object_change(coalesce(NEW.tenant_id, OLD.tenant_id), 'payment', coalesce(NEW.payment_id, OLD.payment_id), 'upsert');
                RETURN NULL;
            END $$
            """,
            """
            CREATE CONSTRAINT TRIGGER invoice_payment_report_year_feed AFTER INSERT OR UPDATE OR DELETE ON invoice_payment_report_years
                DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION invoice_payment_report_year_feed()
            """
        ])
    }

    func revert(on db: any Database) async throws {
        try await run(db, [
            "DROP TABLE invoice_payment_report_years",
            "DROP FUNCTION invoice_payment_report_year_feed()",
            "DROP FUNCTION invoice_payment_report_year_guard()",
            "ALTER TABLE invoice_expenses DROP COLUMN assigned_year",
            "DROP FUNCTION invoice_assigned_year_valid(integer, date)",
            "DROP TABLE invoice_reporting_settings"
        ])
    }
}

struct CreateInvoiceReportPDF: AsyncMigration {
    let name = "invoice_049_report_pdf"

    func prepare(on db: any Database) async throws {
        try await run(db, ["""
            ALTER TABLE invoice_previews ALTER COLUMN document_id DROP NOT NULL, ADD COLUMN report_filename text,
                ADD CONSTRAINT invoice_previews_source CHECK (
                    (document_id IS NOT NULL AND report_filename IS NULL) OR
                    (document_id IS NULL AND layout_version_id IS NULL AND report_filename IS NOT NULL AND
                     report_filename ~ '^(euer|ust)-[0-9-]{21}$')
                )
            """])
    }

    func revert(on db: any Database) async throws {
        // Only expiring report outputs are discarded. Invoice previews keep their original schema and data.
        try await run(db, [
            "DELETE FROM jobs WHERE id IN (SELECT job_id FROM invoice_previews WHERE report_filename IS NOT NULL)",
            "DELETE FROM invoice_previews WHERE report_filename IS NOT NULL",
            "ALTER TABLE invoice_previews DROP CONSTRAINT invoice_previews_source, DROP COLUMN report_filename, ALTER COLUMN document_id SET NOT NULL"
        ])
    }
}
