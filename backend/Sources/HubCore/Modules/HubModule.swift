import Vapor
import Fluent
import SQLKit

// WP-K3 Modul-System (ADR 0004, ARCHITEKTUR 3). Bewusst schlank: Migrationen, Berechtigungen, Navigation, Routen, Aktivierungs-Hook.
// WP-ST2: Job-Handler, Token-Scopes und Link-Schutz liefern die Module über Haken mit Default-Implementierung; der Kern kennt kein Modul beim Namen.
// Events und Suchindex-Hook kommen als weitere Protokollanforderungen, sobald deren WPs sie brauchen.

public typealias ModuleKey = String

/// Berechtigung eines Moduls, `<modulkey>.<ressource>.<aktion>`. Der Owner hat immer alle; `roles` nennt die übrigen Rollen.
public struct PermissionDefinition: Sendable, Equatable {
    public let name: String
    public let roles: Set<Role>
    public init(_ name: String, roles: Set<Role> = []) { self.name = name; self.roles = roles }
}

/// Menüeintrag. `labelKey` ist ein i18n-Schlüssel (kein Nutzertext im Backend). `permission` begrenzt die Sichtbarkeit auf Rollen mit diesem Recht.
public struct NavigationItem: Sendable, Equatable {
    public let key: String
    public let labelKey: String
    public let path: String
    public let permission: String?
    public init(key: String, labelKey: String, path: String, permission: String? = nil) {
        self.key = key; self.labelKey = labelKey; self.path = path; self.permission = permission
    }
}

public protocol HubModule: Sendable {
    /// Stabil, nie umbenennen. `^[a-z][a-z0-9]{0,31}$`; zugleich Tabellenpräfix und Pfadsegment unter `/api/v1/tenants/{tenant}/<key>`.
    var key: ModuleKey { get }
    /// Harte Abhängigkeit: Aktivierung scheitert ohne, Deaktivierung scheitert bei aktivem Abhängigem.
    var requires: [ModuleKey] { get }
    var enhances: [ModuleKey] { get }
    var permissions: [PermissionDefinition] { get }
    /// Laufen immer (auch bei deaktiviertem Modul), nur im Migrationsjob. Namen `<key>_<nnn>_<name>`.
    var migrations: [any Migration] { get }
    var navigation: [NavigationItem] { get }
    /// Fixed names of the module's pages for feedback cards (German), by path; `*` stands for an id. Nothing of the real address is passed on.
    var pageNames: [String: String] { get }
    /// Routen nur über `ModuleRoutes.on(...)`: Mandant, Modulschalter und Berechtigung werden zentral geprüft.
    func registerRoutes(_ routes: ModuleRoutes) throws
    /// Karte 22D52A15: Routen nur für Betreiber unter `/api/v1/operator/<key>/...` (Werte, die für die ganze Installation gelten). Sitzung und Betreiberrecht prüft der Kern.
    func registerOperatorRoutes(_ routes: OperatorRoutes) throws
    /// Beim Übergang aus -> an für einen Mandanten, in derselben Transaktion wie die Aktivierung. Muss idempotent sein.
    func onActivate(tenant: UUID, on db: any SQLDatabase) async throws
    /// WP-ST2 (AK-ST2-1): Job-Handler des Moduls für den Befehl `worker`. Arten `<key>.<name>`; fremde oder doppelte Arten sind ein Startfehler.
    func jobHandlers(environment: [String: String]) -> [String: JobHandler]
    /// WP-PA1R: Aufräumschritte je eigener Job-Art, z. B. für Abläufe, deren Job ohne Abschluss durch den Handler endgültig scheiterte (Absturzschleife).
    func jobSweeps(environment: [String: String]) -> [String: JobSweep]
    /// Prüfung vor dem Worker-Start für die gewählten eigenen Arten (z. B. externe Werkzeuge). Eine Meldung bricht den Start ab.
    func workerPreflight(kinds: Set<String>, environment: [String: String]) async -> String?
    /// WP-ST2 (AK-ST2-2): API-Token-Scopes des Moduls, `<key>.<name>` (WP-BR1: auch `<key>.<bereich>.<name>`). Nur deklarierte Scopes lassen sich vergeben und an Token-Routen binden.
    var tokenScopes: [String] { get }
    /// WP-K7: event types the module publishes, `<key>.<object>.<verb>`; only declared types can be subscribed by a webhook.
    var eventTypes: [String] { get }
    /// CLI-Befehle des Moduls (`App <name>`), z. B. Nachläufe für den Bestand.
    var commands: [String: any AnyAsyncCommand] { get }
    /// MCP-Werkzeuge des Moduls (Karte 7D0C2DE4): Adapter auf die Dienste des Moduls, Namen `<key>_<aktion>`, Scope und Modulrecht je Werkzeug.
    var mcpTools: [MCPTool] { get }
    /// WP-ST2 (AK-ST2-3): Sichtbarkeit von Verknüpfungen mit Objekten des Moduls (Typen `<key>.…`) über die generische Route. `permissions` sind die
    /// Modulrechte der Rolle. `hidden`: solche Seiten fehlen in Listen, eine direkte Abfrage eines `<key>.…`-Typs wirft den mitgegebenen Fehler.
    func linkVisibility(tenant: UUID, permissions: Set<String>, on db: any SQLDatabase) async throws -> LinkVisibility
    /// Schutz beim Anlegen (`creating`), Entfernen und Wiederherstellen von Verknüpfungen über die generische Route, nur mit den Enden des Moduls.
    /// Läuft in der Transaktion der Änderung; ein Fehler bricht sie ab.
    func guardLinkEnds(_ ends: [LinkEnd], creating: Bool, permissions: Set<String>, tenant: UUID, on db: any SQLDatabase) async throws
}

public extension HubModule {
    var requires: [ModuleKey] { [] }
    var enhances: [ModuleKey] { [] }
    var permissions: [PermissionDefinition] { [] }
    var migrations: [any Migration] { [] }
    var navigation: [NavigationItem] { [] }
    var pageNames: [String: String] { [:] }
    func registerRoutes(_ routes: ModuleRoutes) throws {}
    func registerOperatorRoutes(_ routes: OperatorRoutes) throws {}
    func onActivate(tenant: UUID, on db: any SQLDatabase) async throws {}
    func jobHandlers(environment: [String: String]) -> [String: JobHandler] { [:] }
    func jobSweeps(environment: [String: String]) -> [String: JobSweep] { [:] }
    func workerPreflight(kinds: Set<String>, environment: [String: String]) async -> String? { nil }
    var tokenScopes: [String] { [] }
    var eventTypes: [String] { [] }
    var commands: [String: any AnyAsyncCommand] { [:] }
    var mcpTools: [MCPTool] { [] }
    func linkVisibility(tenant: UUID, permissions: Set<String>, on db: any SQLDatabase) async throws -> LinkVisibility { .visible }
    func guardLinkEnds(_ ends: [LinkEnd], creating: Bool, permissions: Set<String>, tenant: UUID, on db: any SQLDatabase) async throws {}
}

/// Geprüfte Modulliste. Ein Registrierungsfehler ist ein Programmierfehler und bricht den Start ab.
public struct ModuleRegistry: Sendable {
    public let modules: [any HubModule]
    private let byKey: [ModuleKey: any HubModule]

    static let reservedKeys: Set<String> = ["members", "invitations", "modules", "webhooks"]  // Pfadsegmente des Kerns unter /tenants/{tenant}

    public init(_ modules: [any HubModule] = []) throws {
        var map: [ModuleKey: any HubModule] = [:]
        for m in modules {
            guard m.key.range(of: "^[a-z][a-z0-9]{0,31}$", options: .regularExpression) != nil, !Self.reservedKeys.contains(m.key) else {
                throw ConfigError(description: "Ungültiger Modulschlüssel \(m.key)")
            }
            guard map[m.key] == nil else { throw ConfigError(description: "Modulschlüssel doppelt: \(m.key)") }
            map[m.key] = m
            for p in m.permissions {
                let parts = p.name.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 3, parts[0] == m.key, AuditValue.isSafeToken(p.name) else {
                    throw ConfigError(description: "Berechtigung \(p.name) passt nicht zu Modul \(m.key)")
                }
                guard !Permissions.catalog.contains(p.name) else { throw ConfigError(description: "Berechtigung \(p.name) steht bereits im Kernkatalog") }
            }
            for scope in m.tokenScopes {
                let parts = scope.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count >= 2, parts.count <= 3, parts.allSatisfy({ !$0.isEmpty }), parts[0] == m.key, AuditValue.isSafeToken(scope) else {
                    throw ConfigError(description: "Token-Scope \(scope) passt nicht zu Modul \(m.key)")
                }
            }
        }
        for m in modules {
            for r in m.requires where map[r] == nil { throw ConfigError(description: "Modul \(m.key) benötigt unbekanntes Modul \(r)") }
        }
        // Zyklen: Abhängigkeiten schrittweise auflösen
        var resolved = Set<ModuleKey>()
        while resolved.count < modules.count {
            let ready = modules.filter { !resolved.contains($0.key) && $0.requires.allSatisfy(resolved.contains) }
            guard !ready.isEmpty else { throw ConfigError(description: "Zyklische Modulabhängigkeit") }
            resolved.formUnion(ready.map(\.key))
        }
        self.modules = modules
        self.byKey = map
    }

    public func module(_ key: ModuleKey) -> (any HubModule)? { byKey[key] }
    public var migrations: [any Migration] { modules.flatMap(\.migrations) }
    /// Alle API-Token-Scopes der installierten Module (WP-ST2).
    public var tokenScopes: Set<String> { Set(modules.flatMap(\.tokenScopes)) }

    package var eventTypes: [String] { modules.flatMap(\.eventTypes).sorted() }

    /// Berechtigungen des Moduls für eine Rolle (Owner: alle).
    package func permissions(of role: Role, module key: ModuleKey) -> Set<String> {
        guard let m = byKey[key] else { return [] }
        return Set(m.permissions.filter { role == .owner || $0.roles.contains(role) }.map(\.name))
    }
}

extension Application {
    private struct ModuleRegistryKey: StorageKey { typealias Value = ModuleRegistry }
    public var hubModules: ModuleRegistry {
        get { storage[ModuleRegistryKey.self] ?? (try! ModuleRegistry()) }
        set { storage[ModuleRegistryKey.self] = newValue }
    }
}
