import Vapor
import Fluent
import SQLKit
import HubCore

// WP-FA1 (docs/KONZEPT-FREMDAUFTRAEGE.md): Fremdaufträge. Ein Fremdauftrag gibt einen Teil eines Kundenauftrags (finale Auftragsbestätigung) an eine externe Firma
// (Kontakt mit Rolle „Lieferant“) weiter. Status als Kanban-Spalten, jede Änderung schreibt einen Verlaufseintrag (nur anhängen), „zugesagt bis“ steuert die Ampel.
// Bewusst klein: keine Buchung, keine Bestellung durch den Hub; die Kosten sind nur Information. Zeitpunkte und „heute“ setzt die Datenbank-Uhr, nie die Instanz.

/// Modulmigration (`schema_version` unverändert), Expand-only, Revert vorhanden. Ein Fremdauftrag und sein Verlauf werden nie gelöscht.
struct CreateInvoiceForeignOrders: AsyncMigration {
    let name = "invoice_041_foreign_orders"

    func prepare(on db: any Database) async throws {
        try await run(db, [
            "ALTER TABLE invoice_settings ADD COLUMN foreign_order_warn_days integer NOT NULL DEFAULT 3 CHECK (foreign_order_warn_days BETWEEN 0 AND 60)",
            """
            CREATE TABLE invoice_foreign_orders (
              id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL REFERENCES tenants (id), document_id uuid NOT NULL, supplier_id uuid NOT NULL REFERENCES contacts (id),
              what text NOT NULL CHECK (char_length(what) BETWEEN 1 AND 1000), ordered_on date, promised_on date,
              cost numeric(18,4) CHECK (cost >= 0), currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
              status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested', 'ordered', 'in_progress', 'delivered', 'checked', 'cancelled')),
              rev integer NOT NULL DEFAULT 1, created_at timestamptz NOT NULL DEFAULT now(), created_by uuid NOT NULL, updated_at timestamptz NOT NULL DEFAULT now(),
              UNIQUE (tenant_id, id), FOREIGN KEY (tenant_id, document_id) REFERENCES invoice_documents (tenant_id, id))
            """,
            "CREATE INDEX invoice_foreign_orders_document ON invoice_foreign_orders (tenant_id, document_id)",
            "CREATE INDEX invoice_foreign_orders_supplier ON invoice_foreign_orders (tenant_id, supplier_id)",
            "CREATE INDEX invoice_foreign_orders_status ON invoice_foreign_orders (tenant_id, status, promised_on)",
            """
            CREATE TABLE invoice_foreign_order_events (
              seq bigint GENERATED ALWAYS AS IDENTITY, id uuid PRIMARY KEY DEFAULT gen_random_uuid(), tenant_id uuid NOT NULL, foreign_order_id uuid NOT NULL,
              at timestamptz NOT NULL DEFAULT now(), actor uuid NOT NULL, kind text NOT NULL CHECK (kind IN ('created', 'status', 'updated')),
              from_status text, to_status text, note text CHECK (note IS NULL OR char_length(note) BETWEEN 1 AND 2000), fields text[],
              source text NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'mail', 'tracking')),
              FOREIGN KEY (tenant_id, foreign_order_id) REFERENCES invoice_foreign_orders (tenant_id, id))
            """,
            "CREATE INDEX invoice_foreign_order_events_order ON invoice_foreign_order_events (tenant_id, foreign_order_id, seq)",
            // Belegart und Mandant stehen in der Datenbank, nicht nur in der API; Löschen gibt es nicht (der Auftrag bleibt wegen des Fremdschlüssels bestehen).
            """
            CREATE OR REPLACE FUNCTION invoice_foreign_orders_guard() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF TG_OP = 'DELETE' THEN RAISE EXCEPTION 'foreign orders are never deleted' USING ERRCODE = '23000'; END IF;
              IF NOT EXISTS (SELECT 1 FROM invoice_documents d WHERE d.id = NEW.document_id AND d.tenant_id = NEW.tenant_id AND d.kind = 'order_confirmation') THEN
                RAISE EXCEPTION 'foreign order needs an order confirmation' USING ERRCODE = '23000';
              END IF;
              IF NOT EXISTS (SELECT 1 FROM contacts c WHERE c.id = NEW.supplier_id AND c.tenant_id = NEW.tenant_id) THEN
                RAISE EXCEPTION 'supplier belongs to another tenant' USING ERRCODE = '23503';
              END IF;
              RETURN NEW;
            END $$
            """,
            "CREATE TRIGGER invoice_foreign_orders_guard BEFORE INSERT OR UPDATE OR DELETE ON invoice_foreign_orders FOR EACH ROW EXECUTE FUNCTION invoice_foreign_orders_guard()",
            """
            CREATE OR REPLACE FUNCTION invoice_foreign_order_events_guard() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              RAISE EXCEPTION 'foreign order history is append-only' USING ERRCODE = '23000';
            END $$
            """,
            "CREATE TRIGGER invoice_foreign_order_events_guard BEFORE UPDATE OR DELETE ON invoice_foreign_order_events FOR EACH ROW EXECUTE FUNCTION invoice_foreign_order_events_guard()"])
    }

    func revert(on db: any Database) async throws {
        try await run(db, ["DROP TABLE invoice_foreign_order_events", "DROP TABLE invoice_foreign_orders",
                           "DROP FUNCTION invoice_foreign_order_events_guard()", "DROP FUNCTION invoice_foreign_orders_guard()",
                           "ALTER TABLE invoice_settings DROP COLUMN foreign_order_warn_days"])
    }
}

enum InvoiceForeignOrders {
    /// Spalten des Bretts in Fluss-Reihenfolge; `cancelled` ist der Nebenpfad.
    static let flow = ["requested", "ordered", "in_progress", "delivered", "checked"]
    static let allStatuses = flow + ["cancelled"]
    /// Offen = noch beim Lieferanten; nur diese Karten haben eine Ampel und zählen im Dashboard.
    private static let activeSQL = "f.status IN ('requested', 'ordered', 'in_progress')"
    private static let maxNote = 2000

    // MARK: Antwort-JSON

    private static let json = """
        jsonb_build_object('id', upper(f.id::text), 'document_id', upper(f.document_id::text), 'document_number', d.number, 'supplier_id', upper(f.supplier_id::text),
          'supplier_name', c.display_name, 'what', f.what, 'ordered_on', f.ordered_on::text, 'promised_on', f.promised_on::text, 'cost', round(f.cost, 2)::text,
          'currency', f.currency, 'status', f.status, 'rev', f.rev,
          'days_left', CASE WHEN \(activeSQL) AND f.promised_on IS NOT NULL THEN f.promised_on - current_date END,
          'due_light', CASE WHEN NOT (\(activeSQL)) THEN 'none' WHEN f.promised_on IS NULL THEN 'missing' WHEN f.promised_on < current_date THEN 'red'
                            WHEN f.promised_on - current_date <= w.days THEN 'yellow' ELSE 'green' END,
          'created_at', f.created_at, 'created_by', upper(f.created_by::text), 'updated_at', f.updated_at)
        """
    private static let events = """
        coalesce((SELECT jsonb_agg(jsonb_build_object('id', upper(e.id::text), 'at', e.at, 'actor', upper(e.actor::text), 'kind', e.kind, 'from_status', e.from_status,
          'to_status', e.to_status, 'note', e.note, 'fields', to_jsonb(e.fields), 'source', e.source) ORDER BY e.seq)
          FROM invoice_foreign_order_events e WHERE e.tenant_id = f.tenant_id AND e.foreign_order_id = f.id), '[]'::jsonb)
        """
    private static let from = """
        invoice_foreign_orders f JOIN invoice_documents d ON d.tenant_id = f.tenant_id AND d.id = f.document_id JOIN contacts c ON c.id = f.supplier_id
        CROSS JOIN LATERAL (SELECT coalesce((SELECT foreign_order_warn_days FROM invoice_settings WHERE tenant_id = f.tenant_id), 3) AS days) w
        """

    private static func fetch(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws -> String {
        guard let row = try await s.raw("""
            SELECT (\(unsafeRaw: json) || jsonb_build_object('events', \(unsafeRaw: events)))::text AS j FROM \(unsafeRaw: from) WHERE f.tenant_id = \(bind: tenant) AND f.id = \(bind: id)
            """).first() else { throw InvoiceError.notFound }
        return try row.decode(column: "j", as: String.self)
    }

    // MARK: Eingaben

    private static func onlyKeys(_ body: [String: InvoiceJSON], _ allowed: Set<String>) throws {
        if let first = Set(body.keys).subtracting(allowed).sorted().first { throw InvoiceError.invalid(first, "unknown_field") }
    }

    /// `If-Match` trägt die zuletzt gelesene Revision (`rev`); fehlt der Kopf, wird nicht geprüft.
    private static func ifMatch(_ req: Request) throws -> Int? {
        guard let raw = req.headers.first(name: .ifMatch) else { return nil }
        guard let rev = Int(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) else { throw InvoiceError.invalid("If-Match") }
        return rev
    }

    private static func note(_ body: [String: InvoiceJSON]) throws -> String? {
        guard let raw = body["note"], raw != .null else { return nil }
        guard case .string(let text) = raw else { throw InvoiceError.invalid("note") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.count <= maxNote else { throw InvoiceError.invalid("note", "too_long") }
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Die Felder des Fremdauftrags aus einer Anfrage (Anlegen und Ändern). Bei `null` löscht ein nullbares Feld den Wert.
    private static func fields(_ body: [String: InvoiceJSON]) throws -> [String: InvoiceValue] {
        var out: [String: InvoiceValue] = [:]
        func string(_ name: String) throws -> String? {
            guard let raw = body[name] else { return nil }
            if raw == .null { return nil }
            guard case .string(let value) = raw else { throw InvoiceError.invalid(name) }
            return value
        }
        func present(_ name: String) -> Bool { body[name] != nil }
        if present("what") {
            guard let what = try string("what")?.trimmingCharacters(in: .whitespacesAndNewlines), (1...1000).contains(what.unicodeScalars.count) else { throw InvoiceError.invalid("what") }
            out["what"] = .text(what)
        }
        for name in ["ordered_on", "promised_on"] where present(name) {
            if let value = try string(name) {
                guard InvoiceValidation.date(value) else { throw InvoiceError.invalid(name) }
                out[name] = .date(value)
            } else { out[name] = .null }
        }
        if present("cost") {
            if let value = try string("cost") {
                guard value.range(of: "^[0-9]{1,14}(\\.[0-9]{1,2})?$", options: .regularExpression) != nil else { throw InvoiceError.invalid("cost") }
                out["cost"] = .decimal(value)
            } else { out["cost"] = .null }
        }
        if present("currency") {
            guard let value = try string("currency"), value.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil else { throw InvoiceError.invalid("currency") }
            out["currency"] = .text(value)
        }
        if present("supplier_id") {
            guard let value = try string("supplier_id"), let id = UUID(uuidString: value) else { throw InvoiceError.invalid("supplier_id") }
            out["supplier_id"] = .uuid(id)
        }
        return out
    }

    /// Lieferant: lebender Kontakt des Mandanten mit Rolle „Lieferant“.
    private static func requireSupplier(_ id: UUID, tenant: UUID, on s: any SQLDatabase) async throws {
        guard let row = try await s.raw("SELECT is_supplier FROM contacts WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) AND deleted_at IS NULL AND merged_into IS NULL").first()
        else { throw InvoiceError.invalid("supplier_id", "not_found") }
        guard try row.decode(column: "is_supplier", as: Bool.self) else { throw InvoiceError.invalid("supplier_id", "not_a_supplier") }
    }

    private static func appendEvent(_ s: any SQLDatabase, tenant: UUID, id: UUID, actor: UUID, kind: String, from: String?, to: String?, note: String?, fields: [String]?) async throws {
        let fieldList: SQLQueryString = fields.map { "string_to_array(\(bind: $0.joined(separator: ",")), ',')" } ?? "NULL"
        var q: SQLQueryString = "INSERT INTO invoice_foreign_order_events (tenant_id, foreign_order_id, actor, kind, from_status, to_status, note, fields) VALUES (\(bind: tenant), \(bind: id), \(bind: actor), \(bind: kind), "
        q += (from.map { InvoiceValue.text($0) } ?? .null).sql; q += ", "
        q += (to.map { InvoiceValue.text($0) } ?? .null).sql; q += ", "
        q += (note.map { InvoiceValue.text($0) } ?? .null).sql; q += ", "
        q += fieldList; q += ")"
        try await s.raw(q).run()
    }

    // MARK: Routen

    static func list(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        var q: SQLQueryString = "SELECT \(unsafeRaw: json)::text AS j FROM \(unsafeRaw: from) WHERE f.tenant_id = \(bind: tenant)"
        if let raw: String = req.query["document_id"] {
            guard let id = UUID(uuidString: raw) else { throw InvoiceError.invalid("document_id") }
            q += " AND f.document_id = \(bind: id)"
        }
        if let raw: String = req.query["supplier_id"] {
            guard let id = UUID(uuidString: raw) else { throw InvoiceError.invalid("supplier_id") }
            q += " AND f.supplier_id = \(bind: id)"
        }
        if let status: String = req.query["status"] {
            guard allStatuses.contains(status) else { throw InvoiceError.invalid("status") }
            q += " AND f.status = \(bind: status)"
        }
        if let raw: String = req.query["overdue"] {
            guard raw == "true" || raw == "false" else { throw InvoiceError.invalid("overdue") }
            q += raw == "true" ? " AND \(unsafeRaw: activeSQL) AND f.promised_on < current_date" : " AND NOT (\(unsafeRaw: activeSQL) AND f.promised_on < current_date)"
        }
        q += " ORDER BY f.promised_on NULLS LAST, f.created_at, f.id LIMIT 1000"
        let rows = try await sql(req.db).raw(q).all().map { try $0.decode(column: "j", as: String.self) }
        return invoiceJSONResponse("{\"items\":[" + rows.joined(separator: ",") + "]}", status: .ok)
    }

    static func get(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, id = try InvoiceValidation.id(req)
        return invoiceJSONResponse(try await fetch(id, tenant: tenant, on: try sql(req.db)), status: .ok)
    }

    /// Dashboard: offene, überfällige und bald fällige Fremdaufträge sowie die Anzahl je Spalte.
    static func summary(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID
        let counts = allStatuses.map { "'\($0)', count(*) FILTER (WHERE f.status = '\($0)')" }.joined(separator: ", ")
        guard let row = try await sql(req.db).raw("""
            SELECT jsonb_build_object('open', count(*) FILTER (WHERE \(unsafeRaw: activeSQL)),
              'overdue', count(*) FILTER (WHERE \(unsafeRaw: activeSQL) AND f.promised_on < current_date),
              'due_soon', count(*) FILTER (WHERE \(unsafeRaw: activeSQL) AND f.promised_on >= current_date AND f.promised_on - current_date <= w.days),
              'warn_days', coalesce(max(w.days), (SELECT coalesce((SELECT foreign_order_warn_days FROM invoice_settings WHERE tenant_id = \(bind: tenant)), 3))),
              'by_status', jsonb_build_object(\(unsafeRaw: counts)))::text AS j
            FROM invoice_foreign_orders f CROSS JOIN LATERAL (SELECT coalesce((SELECT foreign_order_warn_days FROM invoice_settings WHERE tenant_id = f.tenant_id), 3) AS days) w
            WHERE f.tenant_id = \(bind: tenant)
            """).first() else { throw Abort(.internalServerError) }
        return invoiceJSONResponse(try row.decode(column: "j", as: String.self), status: .ok)
    }

    static func create(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let body = try InvoiceValidation.body(req)
        return try await InvoiceIdempotency.run(req, tenant: tenant) { s in
            try onlyKeys(body, ["document_id", "supplier_id", "what", "ordered_on", "promised_on", "cost", "currency", "note"])
            guard case .string(let rawDocument)? = body["document_id"] else { throw InvoiceError.invalid("document_id", "required") }
            guard let document = UUID(uuidString: rawDocument) else { throw InvoiceError.invalid("document_id") }
            guard body["supplier_id"] != nil else { throw InvoiceError.invalid("supplier_id", "required") }
            guard body["what"] != nil else { throw InvoiceError.invalid("what", "required") }
            let values = try fields(body), eventNote = try note(body)
            guard case .uuid(let supplier)? = values["supplier_id"], case .text? = values["what"] else { throw InvoiceError.invalid("body") }
            guard let doc = try await s.raw("SELECT kind, status, currency FROM invoice_documents WHERE tenant_id = \(bind: tenant) AND id = \(bind: document) FOR SHARE").first()
            else { throw InvoiceError.invalid("document_id", "not_found") }
            guard try doc.decode(column: "kind", as: String.self) == "order_confirmation" else { throw InvoiceError.invalid("document_id", "not_an_order") }
            guard try doc.decode(column: "status", as: String.self) == "final" else { throw HubError(.conflict, "order_not_final") }
            try await requireSupplier(supplier, tenant: tenant, on: s)
            var columns: [String] = ["tenant_id", "created_by", "document_id"]
            var binds: [SQLQueryString] = ["\(bind: tenant)", "\(bind: actor)", "\(bind: document)"]
            for (name, value) in values.sorted(by: { $0.key < $1.key }) where value != .null { columns.append(name); binds.append(value.sql) }
            if values["currency"] == nil { columns.append("currency"); binds.append("\(bind: try doc.decode(column: "currency", as: String.self))") }
            var q: SQLQueryString = "INSERT INTO invoice_foreign_orders (\(unsafeRaw: columns.joined(separator: ", "))) VALUES ("
            for (i, b) in binds.enumerated() { if i > 0 { q += ", " }; q += b }
            q += ") RETURNING id"
            guard let row = try await s.raw(q).first() else { throw Abort(.internalServerError) }
            let id = try row.decode(column: "id", as: UUID.self)
            try await appendEvent(s, tenant: tenant, id: id, actor: actor, kind: "created", from: nil, to: "requested", note: eventNote, fields: nil)
            try await AuditLog.record(AuditEvent(action: "invoice.foreign_order.created", actor: actor, tenant: tenant, subjectType: "invoice.foreign_order", subjectID: id.uuidString, requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
    }

    /// Sperrt die Zeile und prüft die Revision (`If-Match`); gibt Status und Revision zurück.
    private static func lock(_ id: UUID, tenant: UUID, ifMatch: Int?, on s: any SQLDatabase) async throws -> (status: String, rev: Int) {
        guard let row = try await s.raw("SELECT status, rev FROM invoice_foreign_orders WHERE tenant_id = \(bind: tenant) AND id = \(bind: id) FOR UPDATE").first() else { throw InvoiceError.notFound }
        let rev = Int(try row.decode(column: "rev", as: Int32.self))
        if let ifMatch, ifMatch != rev { throw HubError(.preconditionFailed, "precondition_failed") }
        return (try row.decode(column: "status", as: String.self), rev)
    }

    static func update(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        let body = try InvoiceValidation.body(req)
        let match = try ifMatch(req)
        try onlyKeys(body, ["supplier_id", "what", "ordered_on", "promised_on", "cost", "currency", "note"])
        let values = try fields(body), eventNote = try note(body)
        guard !values.isEmpty else { throw InvoiceError.invalid("body", "empty") }
        for name in ["what", "supplier_id", "currency"] where values[name] == .null { throw InvoiceError.invalid(name) }
        let out: String = try await invoiceTransaction(req.db) { s in
            _ = try await lock(id, tenant: tenant, ifMatch: match, on: s)
            if case .uuid(let supplier)? = values["supplier_id"] { try await requireSupplier(supplier, tenant: tenant, on: s) }
            var q: SQLQueryString = "UPDATE invoice_foreign_orders SET rev = rev + 1, updated_at = now()"
            for (name, value) in values.sorted(by: { $0.key < $1.key }) { q += ", \(unsafeRaw: name) = "; q += value.sql }
            q += " WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)"
            try await s.raw(q).run()
            try await appendEvent(s, tenant: tenant, id: id, actor: actor, kind: "updated", from: nil, to: nil, note: eventNote, fields: values.keys.sorted())
            try await AuditLog.record(AuditEvent(action: "invoice.foreign_order.updated", actor: actor, tenant: tenant, subjectType: "invoice.foreign_order", subjectID: id.uuidString, requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }

    /// Statuswechsel: vorwärts frei (auch Spalten überspringen); rückwärts, nach „storniert“ und aus „storniert“ (nur nach „angefragt“) nur mit Notiz.
    static func move(_ req: Request) async throws -> Response {
        let tenant = try req.requireTenant().tenantID, actor = try req.requireAuth().user.id, requestID = req.requestId
        let id = try InvoiceValidation.id(req)
        let body = try InvoiceValidation.body(req)
        let match = try ifMatch(req)
        try onlyKeys(body, ["status", "note"])
        guard case .string(let target)? = body["status"], allStatuses.contains(target) else { throw InvoiceError.invalid("status") }
        let eventNote = try note(body)
        let out: String = try await invoiceTransaction(req.db) { s in
            let current = try await lock(id, tenant: tenant, ifMatch: match, on: s)
            guard current.status != target else { throw InvoiceError.invalid("status", "same_status") }
            var needsNote = false
            if current.status == "cancelled" {
                guard target == "requested" else { throw InvoiceError.invalid("status", "invalid_transition") }
                needsNote = true
            } else if target == "cancelled" {
                needsNote = true
            } else if let from = flow.firstIndex(of: current.status), let to = flow.firstIndex(of: target), to < from {
                needsNote = true
            }
            if needsNote, eventNote == nil { throw InvoiceError.invalid("note", "note_required") }
            try await s.raw("UPDATE invoice_foreign_orders SET status = \(bind: target), rev = rev + 1, updated_at = now() WHERE tenant_id = \(bind: tenant) AND id = \(bind: id)").run()
            try await appendEvent(s, tenant: tenant, id: id, actor: actor, kind: "status", from: current.status, to: target, note: eventNote, fields: nil)
            try await AuditLog.record(AuditEvent(action: "invoice.foreign_order.moved", actor: actor, tenant: tenant, subjectType: "invoice.foreign_order", subjectID: id.uuidString, requestID: requestID), on: s)
            return try await fetch(id, tenant: tenant, on: s)
        }
        return invoiceJSONResponse(out, status: .ok)
    }
}
