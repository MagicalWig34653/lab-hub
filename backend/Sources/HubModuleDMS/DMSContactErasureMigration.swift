import Fluent
import HubCore

/// Card 4251CA76 (WP-H3): the import report names contacts it took for possible duplicates; an erased contact loses that text.
/// The search text of its documents follows the new name through `dms_contacts_meta`.
struct CreateDMSContactErasure: AsyncMigration {
    let name = "dms_053_contact_erasure"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            """
            CREATE OR REPLACE FUNCTION dms_forget_contact() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              UPDATE dms_import_findings f SET detail = NULL
                WHERE f.tenant_id = NEW.tenant_id AND f.code = 'contact_possible_duplicate' AND f.detail IS NOT NULL
                  AND (f.detail ILIKE '%' || NEW.id || '%' OR f.ref IN (SELECT 'correspondent:' || i.ext_id FROM dms_import_items i
                       WHERE i.tenant_id = f.tenant_id AND i.run_id = f.run_id AND i.kind = 'correspondent' AND i.target_id = NEW.id));
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER dms_forget_contact AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION dms_forget_contact()
            """,
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS dms_forget_contact ON contacts", "DROP FUNCTION dms_forget_contact()"])
    }
}

/// Card 4251CA76 (WP-H3): suggestions to file a document under a contact name what the document and the contact have in common. They go with the
/// contact, whether open or decided. An imported document without any other open suggestion is no longer waiting for review (`DMSImportStatus`).
struct CreateDMSContactSuggestionErasure: AsyncMigration {
    let name = "dms_056_contact_suggestion_erasure"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "CREATE INDEX dms_suggestions_contact ON dms_suggestions (tenant_id, value_key) WHERE kind = 'correspondent'",
            """
            CREATE OR REPLACE FUNCTION dms_forget_contact_suggestions() RETURNS trigger LANGUAGE plpgsql AS $$
            DECLARE documents uuid[];
            BEGIN
              WITH gone AS (DELETE FROM dms_suggestions WHERE tenant_id = NEW.tenant_id AND kind = 'correspondent' AND value_key = NEW.id::text RETURNING document_id)
                SELECT array_agg(DISTINCT document_id) INTO documents FROM gone;
              UPDATE dms_documents d SET status = 'archived'
                WHERE d.tenant_id = NEW.tenant_id AND d.id = ANY(documents) AND d.source = 'import' AND d.asn IS NULL AND d.status = 'needs_review'
                  AND NOT EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.state = 'open');
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER dms_forget_contact_suggestions AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION dms_forget_contact_suggestions()
            """,
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS dms_forget_contact_suggestions ON contacts", "DROP FUNCTION dms_forget_contact_suggestions()",
                           "DROP INDEX dms_suggestions_contact"])
    }
}

/// Card 4251CA76 (WP-H3): a rule that asks for the correspondent names it in the reason of everything it suggests, and in a title with `{match}`. These
/// suggestions go with the contact as well, open or decided; `evidence.contact_id` tells whose they are. Older ones get the id here from their rule;
/// where the rule no longer tells, the suggestion is removed.
struct CreateDMSRuleSuggestionErasure: AsyncMigration {
    let name = "dms_057_rule_suggestion_erasure"

    /// Removes the suggestions and, as in `dms_056`, ends the review of imported documents that wait for nothing else.
    private static func forget(_ condition: String) -> String {
        """
        WITH gone AS (DELETE FROM dms_suggestions s WHERE \(condition) RETURNING s.id, s.tenant_id, s.document_id)
          UPDATE dms_documents d SET status = 'archived'
            WHERE (d.tenant_id, d.id) IN (SELECT tenant_id, document_id FROM gone) AND d.source = 'import' AND d.asn IS NULL AND d.status = 'needs_review'
              AND NOT EXISTS (SELECT 1 FROM dms_suggestions g WHERE g.tenant_id = d.tenant_id AND g.document_id = d.id AND g.state = 'open'
                              AND g.id NOT IN (SELECT id FROM gone))
        """
    }

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "CREATE INDEX dms_suggestions_named_contact ON dms_suggestions (tenant_id, (evidence->>'contact_id')) WHERE evidence->>'contact_id' IS NOT NULL",
            """
            CREATE OR REPLACE FUNCTION dms_forget_rule_suggestions() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              \(Self.forget("s.tenant_id = NEW.tenant_id AND s.evidence->>'contact_id' = NEW.id::text"));
              RETURN NULL;
            END $$
            """,
            """
            CREATE OR REPLACE TRIGGER dms_forget_rule_suggestions AFTER UPDATE OF deleted_at ON contacts FOR EACH ROW WHEN (NEW.deleted_at IS NOT NULL)
              EXECUTE FUNCTION dms_forget_rule_suggestions()
            """,
            // The rule is unchanged since, or its contact still has the name the suggestion gives.
            """
            UPDATE dms_suggestions s SET evidence = s.evidence || jsonb_build_object('contact_id', c.id::text)
              FROM dms_rules r, contacts c
              WHERE s.evidence->>'type' = 'correspondent_is' AND s.evidence->>'contact_id' IS NULL AND r.tenant_id = s.tenant_id AND r.id = s.rule_id
                AND r.conditions->'conditions'->NULLIF(s.evidence->>'condition', '')::int->>'type' = 'correspondent_is'
                AND c.tenant_id = s.tenant_id AND c.id::text = lower(r.conditions->'conditions'->NULLIF(s.evidence->>'condition', '')::int->>'value')
                AND (r.version = s.rule_version OR right(s.reason, char_length(c.display_name) + 2) = '„' || c.display_name || '“')
            """,
            Self.forget("s.evidence->>'type' = 'correspondent_is' AND s.evidence->>'contact_id' IS NULL"),
            "UPDATE contacts SET deleted_at = deleted_at WHERE deleted_at IS NOT NULL"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TRIGGER IF EXISTS dms_forget_rule_suggestions ON contacts", "DROP FUNCTION dms_forget_rule_suggestions()",
                           "DROP INDEX dms_suggestions_named_contact"])
    }
}
