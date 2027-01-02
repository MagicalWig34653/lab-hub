import Vapor

/// Fachlicher Fehler mit stabilem Code (WP-K4, RFC 9457). Die deutsche Meldung kommt aus `ProblemCatalog`, `detail` ist optional.
public struct HubError: Error, Sendable {
    public let status: HTTPResponseStatus
    public let code: String
    public let detail: String?
    public let errors: [FieldError]
    public let headers: HTTPHeaders
    public init(_ status: HTTPResponseStatus, _ code: String, detail: String? = nil, errors: [FieldError] = [], headers: HTTPHeaders = [:]) {
        self.status = status; self.code = code; self.detail = detail; self.errors = errors; self.headers = headers
    }
}

public extension HubError {
    /// 422 `validation_failed` mit einem Feldfehler (WP-ST2: gemeinsamer Fehlertyp für Kern und Module).
    static func invalid(_ field: String, _ code: String = "invalid") -> HubError {
        HubError(.unprocessableEntity, "validation_failed", errors: [FieldError(field: field, code: code)])
    }
}

package extension Request {
    /// The revision last read (`rev`) from `If-Match`, with or without quotes; `nil` without the header, then nothing is checked.
    func ifMatchRevision() throws -> Int? {
        guard let raw = headers.first(name: .ifMatch) else { return nil }
        guard let rev = Int(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))) else { throw HubError.invalid("If-Match") }
        return rev
    }
}

public struct FieldError: Content, Equatable {
    public let field: String
    public let code: String
    /// The limit that was exceeded (`too_many`, `too_long`), so that the message can name it.
    public let max: Int?
    public init(field: String, code: String, max: Int? = nil) { self.field = field; self.code = code; self.max = max }
}

/// RFC 9457 Problem Details plus `code`, `request_id`, `errors`. Schema: `contracts/openapi.yaml` (`Problem`).
public struct ProblemDetails: Content, Equatable {
    public let type: String
    public let title: String
    public let status: Int
    public let code: String
    public let detail: String?
    public let request_id: String
    public let errors: [FieldError]?
}

/// Stabile Fehlercodes mit deutscher Meldung (Nutzertext). Unbekannte Codes fallen auf eine allgemeine Meldung zurück.
public enum ProblemCatalog {
    public static let typeBase = "https://hub.example.org/errors/"
    static let messages: [String: String] = [
        "bad_request": "Die Anfrage ist ungültig.",
        "unauthorized": "Anmeldung erforderlich.",
        "forbidden": "Dafür fehlt die Berechtigung.",
        "not_found": "Die angeforderte Ressource wurde nicht gefunden.",
        "method_not_allowed": "Diese Methode ist hier nicht erlaubt.",
        "conflict": "Die Anfrage steht im Konflikt mit dem aktuellen Stand.",
        "backup_off": "Auf diesem Server läuft keine Sicherung.",
        "precondition_failed": "Das Objekt wurde zwischenzeitlich geändert.",
        "payload_too_large": "Die Anfrage ist zu groß.",
        "export_too_large": "Der Export überschreitet die zulässige Größe.",
        "validation_failed": "Die Eingaben sind ungültig.",
        "invalid_cursor": "Der Seiten-Cursor ist ungültig.",
        "invalid_limit": "Der Wert für limit ist ungültig.",
        "idempotency_key_required": "Der Header Idempotency-Key ist erforderlich.",
        "idempotency_key_reused": "Der Idempotency-Key wurde bereits mit einer anderen Anfrage verwendet.",
        "idempotency_in_progress": "Eine Anfrage mit diesem Idempotency-Key wird noch verarbeitet.",
        "tenant_required": "Mandant fehlt oder ist ungültig.",
        "setup_token_invalid": "Das Einrichtungs-Token ist ungültig.",
        "invitation_invalid": "Die Einladung ist ungültig, abgelaufen oder bereits verwendet.",
        "passkey_invalid": "Der Passkey konnte nicht bestätigt werden.",
        "login_failed": "Die Anmeldung ist fehlgeschlagen.",
        "handle_taken": "Dieser Benutzername ist bereits vergeben.",
        "module_disabled": "Dieses Modul ist nicht aktiviert.",
        "module_requires": "Das Modul benötigt andere Module, die noch nicht aktiviert sind.",
        "module_required_by": "Das Modul wird von anderen aktivierten Modulen benötigt.",
        "module_unavailable": "Das Modul ist auf diesem Server nicht freigegeben.",
        "series_in_use": "Die Nummernserie hat bereits Nummern vergeben und kann nicht geändert oder gelöscht werden.",
        "document_final_immutable": "Der Beleg ist finalisiert und kann nicht mehr geändert, gelöscht oder erneut finalisiert werden.",
        "sync_device_required": "Für die Erstübertragung ist ein Rechnungs-Gerätetoken erforderlich.",
        "sync_snapshot_changed": "Die Bestandskennung gehört bereits zu einem anderen Manifest.",
        "sync_expired": "Die Prüfung ist abgelaufen. Bitte denselben Bestand erneut zum Probelauf senden.",
        "sync_committed": "Diese Übertragung ist bereits abgeschlossen.",
        "sync_recheck_required": "Der Prüfstand hat sich geändert. Bitte den Bericht neu abrufen und bestätigen.",
        "sync_blocked": "Der Bestand kann erst nach Prüfung der Anhänge und Klärung der Konflikte übernommen werden.",
        "sync_original_missing": "Für diesen historischen Beleg liegt kein Original-PDF vor.",
        "number_conflict": "Die Belegnummer ist in der Serie bereits vergeben. Der Vorgang wurde zurückgenommen, es wurde keine Nummer verbraucht.",
        "document_not_final": "Dafür muss der Beleg finalisiert sein.",
        "document_not_draft": "Eine Vorschau gibt es nur für Entwürfe; finalisierte Belege haben ihr PDF.",
        "layout_not_exportable": "Dieses Layout besteht nur aus Einstellungen und hat keine Layoutdatei.",
        "render_pending": "Das PDF wird gerade erzeugt. Bitte in einigen Sekunden erneut versuchen.",
        "render_failed": "Das PDF konnte nicht erzeugt werden. Die Erzeugung lässt sich erneut anstoßen.",
        "render_not_started": "Für diesen Beleg wurde noch kein PDF angefordert. Die Erzeugung lässt sich anstoßen.",
        "xml_unavailable": "Für diesen Beleg gibt es keine E-Rechnung. Die Gründe stehen in den Fehlerangaben.",
        "finalization_confirmation_required": "Bitte bestätige das Abschließen. Die Gründe stehen in den Fehlerangaben.",
        "render_file_missing": "Die Datei des PDF fehlt im Speicher. Bitte den Administrator informieren.",
        "document_link_locked": "Verknüpfungen aus Umwandlung und Gutschrift können nicht entfernt werden.",
        "payment_voided": "Die Zahlung ist storniert.",
        "payment_allocated": "Die Zahlung ist noch Belegen zugeordnet. Bitte zuerst die Zuordnungen zurücknehmen.",
        "tax_period_overlap": "Der Steuerzeitraum überschneidet sich mit einem vorhandenen Zeitraum.",
        "document_trashed": "Das Dokument liegt im Papierkorb.",
        "view_name_taken": "Eine Ansicht mit diesem Namen gibt es schon.",
        "folder_name_taken": "An dieser Stelle gibt es schon einen Ordner mit diesem Namen.",
        "folder_count_changed": "Inzwischen betrifft das eine andere Anzahl. Bitte die Zahl neu laden und noch einmal bestätigen.",
        "folder_run_undone": "Dieses Ablegen wurde schon rückgängig gemacht.",
        "document_not_trashed": "Das Dokument muss zuerst in den Papierkorb verschoben werden.",
        "retention_not_expired": "Die Aufbewahrungsfrist ist noch nicht abgelaufen.",
        "legal_hold": "Das Dokument hat eine Löschsperre.",
        "document_linked": "Das Dokument ist mit anderen Datensätzen verknüpft.",
        "storage_unavailable": "Der Dokumentenspeicher ist gerade nicht erreichbar. Bitte später erneut versuchen; bleibt es so, den Betreiber informieren.",
        "storage_quota_exceeded": "Der Speicherplatz dieses Mandanten ist ausgeschöpft.",
        "upload_interrupted": "Der Upload wurde durch einen parallelen Vorgang unterbrochen. Bitte erneut senden.",
        "ingest_not_failed": "Das Dokument hat keinen dauerhaft fehlgeschlagenen Verarbeitungsvorgang.",
        "suggestion_decided": "Der Vorschlag wurde schon entschieden.",
        "suggestion_stale": "Der Vorschlag passt nicht mehr zum aktuellen Stand des Dokuments.",
        "unsupported_media_type": "Dieser Dateityp wird nicht unterstützt.",
        "scan_device_busy": "Für dieses Gerät läuft bereits ein Scan-Auftrag.",
        "scan_bridge_offline": "Die Scan-Bridge dieses Geräts ist nicht erreichbar.",
        "scan_command_invalid": "Dieser Befehl ist im aktuellen Zustand des Scan-Auftrags nicht möglich.",
        "scan_transition_invalid": "Dieser Zustandswechsel ist für den Scan-Auftrag nicht erlaubt.",
        "cursor_expired": "Der Änderungsstand ist zu alt. Bitte den Bestand neu vollständig laden.",
        "invalid_kinds": "Unbekannte Objektart in der Anfrage.",
        "order_not_final": "Dafür muss die Auftragsbestätigung finalisiert sein.",
        "contact_merged": "Der Kontakt wurde bereits mit einem anderen zusammengeführt.",
        "last_owner": "Der letzte Owner eines Mandanten kann nicht herabgestuft oder entfernt werden.",
        "last_operator": "Mindestens ein Betreiber muss bleiben.",
        "own_account": "Das eigene Konto lässt sich hier nicht sperren, löschen oder herabstufen.",
        "user_last_owner": "Diese Person ist der einzige Inhaber einer Firma. Zuerst muss dort jemand anderes Inhaber werden. Das kann nur diese Person selbst unter „Mitglieder“ ändern.",
        "account_pending": "Diese Person hat ihre Anmeldung noch nicht eingerichtet.",
        "account_disabled": "Dieses Konto ist gesperrt. Zuerst muss es entsperrt werden.",
        "already_member": "Dieses Konto gehört schon zur Firma.",
        "last_passkey": "Der letzte Passkey kann nicht entfernt werden.",
        "csrf_invalid": "Das CSRF-Token fehlt oder ist ungültig.",
        "recovery_session_restricted": "Diese Aktion ist in einer Notfall-Sitzung nicht erlaubt.",
        "invalid_grant": "Der Anmeldecode ist ungültig, abgelaufen oder bereits verwendet. Bitte die Anmeldung in der App neu starten.",
        "api_token_unbound": "Dieses API-Token ist keinem Mandanten zugeordnet. Bitte ein neues Token erstellen.",
        "feedback_unavailable": "Rückmeldungen kommen gerade nicht an. Bitte später noch einmal versuchen.",
        "feedback_ended": "Rückmeldungen kommen nicht an: Wer den Hub betreibt, muss die Verbindung zu Todolino erneuern.",
        "feedback_unclear": "Todolino hat nicht geantwortet. Vielleicht ist die Rückmeldung trotzdem angekommen: Beim erneuten Senden kann sie doppelt dort liegen.",
        "feedback_image_failed": "Die Rückmeldung ist angekommen, das Bild nicht. Das Bild lässt sich noch einmal senden.",
        "todolino_unreachable": "Todolino antwortet gerade nicht. Bitte gleich noch einmal versuchen.",
        "todolino_refused": "Das Verbinden hat nicht geklappt. Bitte noch einmal beginnen und in Todolino den Zugriff erlauben.",
        "too_many_requests": "Zu viele Anfragen. Bitte später erneut versuchen.",
        "service_unavailable":"Der Dienst ist vorübergehend nicht verfügbar.",
        "internal_error": "Interner Fehler. Bitte später erneut versuchen."
    ]
    public static func message(_ code: String) -> String { messages[code] ?? "Ein Fehler ist aufgetreten." }
    public static var codes: [String] { messages.keys.sorted() }

    package static func code(for status: HTTPResponseStatus) -> String {
        switch status.code {
        case 400: "bad_request"
        case 401: "unauthorized"
        case 403: "forbidden"
        case 404: "not_found"
        case 405: "method_not_allowed"
        case 409: "conflict"
        case 412: "precondition_failed"
        case 413: "payload_too_large"
        case 415: "unsupported_media_type"
        case 422: "validation_failed"
        case 429: "too_many_requests"
        case 503: "service_unavailable"
        default: status.code >= 500 ? "internal_error" : "bad_request"
        }
    }
}

/// Wandelt jeden Fehler in `application/problem+json`. 5xx-Details werden nie nach außen gegeben (nur geloggt, ohne Nutzdaten).
public struct ProblemMiddleware: AsyncMiddleware {
    public init() {}

    public func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do { return try await next.respond(to: request) } catch {
            return ProblemMiddleware.response(for: error, request: request)
        }
    }

    package static func response(for error: any Error, request: Request) -> Response {
        let status: HTTPResponseStatus, code: String
        var detail: String?, fields: [FieldError] = []
        var headers = HTTPHeaders()
        switch error {
        case let e as HubError:
            status = e.status; code = e.code; detail = e.detail; fields = e.errors; headers = e.headers
        case ObjectStoreError.io(let cause):
            status = .serviceUnavailable; code = "storage_unavailable"
            // Fixed texts of the object stores (status, S3 error code, step); never keys, paths or user data.
            request.logger.error("object store failed", metadata: ["cause": .string(cause)])
        case let e as IdempotencyError:
            switch e {
            case .keyReusedWithDifferentRequest: status = .unprocessableEntity; code = "idempotency_key_reused"
            case .inProgress: status = .conflict; code = "idempotency_in_progress"
            }
        case let e as any AbortError:
            status = e.status; code = ProblemCatalog.code(for: e.status)
            headers = e.headers
        case is DecodingError:
            status = .unprocessableEntity; code = "validation_failed"
        default:
            status = .internalServerError; code = "internal_error"
        }
        if status.code >= 500 {
            request.logger.error("request failed", metadata: ["code": .string(code), "error": .string(String(describing: type(of: error)))])
        }
        let body = ProblemDetails(type: ProblemCatalog.typeBase + code, title: ProblemCatalog.message(code), status: Int(status.code),
                                  code: code, detail: status.code >= 500 ? nil : detail, request_id: request.requestId,
                                  errors: fields.isEmpty ? nil : fields)
        headers.remove(name: .contentLength)
        let response = Response(status: status, headers: headers)
        do { try response.content.encode(body, as: .json) } catch { response.body = .init(string: "{}") }
        response.headers.contentType = HTTPMediaType(type: "application", subType: "problem+json")
        return response
    }
}
