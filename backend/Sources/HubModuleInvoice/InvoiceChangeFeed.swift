import Vapor
import Fluent
import SQLKit
import HubCore

/// WP-R4c (Teil 1, AB2 für das Rechnungsmodul): `GET sync/changes?cursor=&limit=`. Pro Mandant geordnete Einträge (Art, Hub-ID, Revision, Operation) und ein opaker Cursor
/// (RECHNUNGS-SYNC.md Abschnitt 4). Der Cursor bindet an den Mandanten; Eintrag und Nutzdaten entstehen in einer einzigen Abfrage, also aus demselben Datenbankstand.
enum InvoiceChangeFeed {
    static let feed = ChangeFeed(prefix: "c1", log: "invoice_changes", counters: "invoice_change_counters")

    static func encode(tenant: UUID, seq: Int64) -> String { feed.encode(tenant: tenant, seq: seq) }

    static let allKinds = ["document", "contact", "payment", "link", "core_link"]

    /// Leserecht je Art (WP-R4c-Rest). Die Route verlangt als Einstieg `invoice.document.read`; jede Art braucht zusätzlich ihr eigenes Recht.
    static let readRight = ["document": "invoice.document.read", "link": "invoice.document.read", "payment": "invoice.payment.read",
                            "contact": "contact.contact.read", "core_link": "contact.link.read"]

    /// Arten, die die Berechtigungen des Aufrufers lesen dürfen (in der Reihenfolge von `allKinds`).
    static func readableKinds(_ permissions: Set<String>) -> [String] {
        allKinds.filter { kind in readRight[kind].map(permissions.contains) ?? false }
    }

    /// Aufbewahrung der Löschmarker in Tagen (`INVOICE_CHANGE_RETENTION_DAYS`, 7 bis 3650, Standard 90).
    static func retentionDays(_ environment: [String: String]) -> Int { ChangeFeed.retentionDays(environment["INVOICE_CHANGE_RETENTION_DAYS"]) }

    private static let contactJSON = """
        jsonb_build_object('id', upper(r.id::text), 'kind', r.kind, 'display_name', r.display_name, 'first_name', r.first_name, 'last_name', r.last_name,
          'company_name', r.company_name, 'vat_id', r.vat_id, 'is_customer', r.is_customer, 'is_supplier', r.is_supplier, 'is_correspondent', r.is_correspondent,
          'note', r.note, 'merged_into', upper(r.merged_into::text), 'created_at', r.created_at, 'updated_at', r.updated_at,
          'addresses', coalesce((SELECT jsonb_agg(jsonb_build_object('label', a.label, 'street', a.street, 'postal_code', a.postal_code, 'city', a.city, 'country', a.country)
              ORDER BY a.position, a.id) FROM contact_addresses a WHERE a.contact_id = r.id), '[]'::jsonb),
          'emails', coalesce((SELECT jsonb_agg(jsonb_build_object('email', e.email, 'label', e.label) ORDER BY e.position, e.id) FROM contact_emails e WHERE e.contact_id = r.id), '[]'::jsonb),
          'bank_accounts', coalesce((SELECT jsonb_agg(jsonb_build_object('iban', b.iban, 'bic', b.bic, 'holder', b.holder) ORDER BY b.position, b.id)
              FROM contact_bank_accounts b WHERE b.contact_id = r.id), '[]'::jsonb),
          'aliases', coalesce((SELECT jsonb_agg(l.alias ORDER BY l.alias, l.id) FROM contact_aliases l WHERE l.contact_id = r.id), '[]'::jsonb))::text
        """

    private static let linkJSON = """
        jsonb_build_object('id', upper(r.id::text), 'from_document_id', upper(r.from_document_id::text), 'to_document_id', upper(r.to_document_id::text),
          'kind', r.kind, 'created_at', r.created_at)::text
        """

    private static let coreLinkJSON = """
        jsonb_build_object('id', upper(r.id::text), 'from_type', r.from_type, 'from_id', upper(r.from_id::text), 'to_type', r.to_type, 'to_id', upper(r.to_id::text),
          'kind', r.kind, 'source', r.source, 'created_at', r.created_at, 'removed_at', r.removed_at)::text
        """

    static func list(_ req: Request) async throws -> Response {
        let context = try req.requireTenant()
        let tenant = context.tenantID
        // Recht je Art, Parameter und Cursor: `ChangeFeed.query`.
        let query = try feed.query(req, tenant: tenant, all: allKinds, readable: readableKinds(context.permissions))
        let kinds = query.kinds, after = query.after, limit = query.limit
        let registry = req.application.hubModules, role = context.role
        let out: String = try await invoiceTransaction(req.db) { s in
            // Kern-Verknüpfungen zu Modulen, die diese Rolle nicht sehen darf, fehlen wie in der generischen Verknüpfungsroute (Typen und Löschmarker).
            let hidden = kinds.contains("core_link") ? try await LinkService.hiddenTypePatterns(tenant: tenant, modules: registry, role: role, on: s) : []
            let purged = try await feed.purged(tenant: tenant, after: after, on: s)
            let rows = try await s.raw("""
                SELECT c.seq, c.kind, upper(c.object_id::text) AS id, c.rev, c.op,
                  CASE WHEN c.op <> 'upsert' THEN NULL WHEN c.kind = 'document' THEN
                    (SELECT \(unsafeRaw: InvoiceDocuments.fullJSON) FROM invoice_documents r WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id)
                  WHEN c.kind = 'contact' THEN (SELECT \(unsafeRaw: contactJSON) FROM contacts r WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id AND r.deleted_at IS NULL)
                  WHEN c.kind = 'payment' THEN (SELECT \(unsafeRaw: InvoicePayments.paymentJSON) FROM \(unsafeRaw: InvoicePayments.paymentFrom) WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id)
                  WHEN c.kind = 'link' THEN (SELECT \(unsafeRaw: linkJSON) FROM invoice_document_links r WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id)
                  WHEN c.kind = 'core_link' THEN (SELECT \(unsafeRaw: coreLinkJSON) FROM links r WHERE r.tenant_id = c.tenant_id AND r.id = c.object_id) END AS data
                FROM invoice_changes c WHERE c.tenant_id = \(bind: tenant) AND c.seq > \(bind: after) AND c.kind = ANY(\(bind: kinds)::text[])
                  AND (c.kind <> 'core_link' OR EXISTS (SELECT 1 FROM links h WHERE h.tenant_id = c.tenant_id AND h.id = c.object_id
                       AND NOT (h.from_type LIKE ANY (\(bind: hidden)::text[]) OR h.to_type LIKE ANY (\(bind: hidden)::text[]))))
                ORDER BY c.seq LIMIT \(bind: limit + 1)
                """).all()
            let entries = try rows.map { row in
                ChangeFeed.Entry(seq: try row.decode(column: "seq", as: Int64.self), kind: try row.decode(column: "kind", as: String.self),
                                 id: try row.decode(column: "id", as: String.self), rev: try row.decode(column: "rev", as: Int32.self),
                                 op: try row.decode(column: "op", as: String.self), data: try row.decode(column: "data", as: String?.self))
            }
            return feed.body(tenant: tenant, query: query, rows: entries, purged: purged)
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    @discardableResult
    static func purgeDeleteMarkers(retentionDays: Int, on db: any SQLDatabase) async throws -> Int {
        try await feed.purgeDeleteMarkers(retentionDays: retentionDays, on: db)
    }
}
