import Vapor
import SQLKit

/// Eine Modulroute samt geforderter Berechtigung (Quelle des generischen Guard-Tests, AK-K3-1).
public struct ModuleRouteInfo: Sendable, Equatable {
    public let module: ModuleKey
    public let method: String
    /// Vertragsschreibweise, z. B. `/api/v1/tenants/{tenant}/ping/items`.
    public let path: String
    public let permission: String
}

extension Application {
    private struct ModuleRoutesKey: StorageKey { typealias Value = [ModuleRouteInfo] }
    /// Beim Start gefüllt (Routentabelle, kein Laufzeitzustand).
    public var moduleRoutes: [ModuleRouteInfo] {
        get { storage[ModuleRoutesKey.self] ?? [] }
        set { storage[ModuleRoutesKey.self] = newValue }
    }
}

/// Guard jeder Modulroute. Reihenfolge: kein Mitglied (oder unbekannter/deaktivierter Mandant) = 404 `not_found`;
/// Modul nicht wirksam (Betreiber aus, Mandant aus oder `requires` fehlt) = 404 `module_disabled`; Mitglied ohne Berechtigung = 403.
struct ModuleGuard: AsyncMiddleware {
    let module: ModuleKey
    let permission: String
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let auth = try request.requireAuth()
        guard let tenant = request.parameters.get("tenant", as: UUID.self),
              request.storage[DeviceTokenKey.self].map({ $0.tenantID == tenant }) ?? true,   // WP-AB1: Gerätetoken nur im gebundenen Mandanten
              let role = try await TenancyService.role(of: auth.user.id, in: tenant, on: request.db)
        else { throw HubError(.notFound, "not_found") }
        let registry = request.application.hubModules
        let statuses = try await ModuleService.statuses(registry, tenant: tenant, on: try sql(request.db))
        guard statuses.first(where: { $0.key == module })?.effective == true else { throw HubError(.notFound, "module_disabled") }
        let modulePermissions = registry.permissions(of: role, module: module)
        guard modulePermissions.contains(permission) else { throw HubError(.forbidden, "forbidden") }
        request.storage[TenantContextKey.self] = TenantContext(tenantID: tenant, role: role, permissions: Permissions.of(role).union(modulePermissions))
        return try await next.respond(to: request)
    }
}

extension Application {
    private struct TokenRoutesKey: StorageKey { typealias Value = [ModuleRouteInfo] }
    /// WP-D4: Modulrouten, die ein API-Token mit Scope statt einer Sitzung verlangen (eigene Tabelle, getrennt von `moduleRoutes`: die Rollenmatrix läuft mit Sitzungen).
    public var moduleTokenRoutes: [ModuleRouteInfo] {
        get { storage[TokenRoutesKey.self] ?? [] }
        set { storage[TokenRoutesKey.self] = newValue }
    }
}

/// Routen eines Moduls unter `/api/v1/tenants/:tenant/<key>/...`. Einziger Weg, Modulrouten zu registrieren.
public struct ModuleRoutes {
    public let key: ModuleKey
    package let app: Application
    private let group: any RoutesBuilder
    private let tokenGroup: any RoutesBuilder

    init(_ app: Application, api: any RoutesBuilder, module: any HubModule) {
        self.app = app
        self.key = module.key
        // Token-Routen laufen ohne `SessionMiddleware`-Pflicht: der Guard prüft das Token selbst (Sitzungstokens werden dort nicht akzeptiert)
        self.tokenGroup = app.grouped("api", "v1", "tenants", ":tenant", PathComponent(stringLiteral: module.key))
        // WP-AB1: ein Gerätetoken gilt nur auf den Routen seines eigenen Moduls (Token anderer Module bleiben unerkannt, dann 401)
        self.group = api.grouped(DeviceTokenMiddleware(module: module.key)).grouped(RequireSession()).grouped("tenants", ":tenant", PathComponent(stringLiteral: module.key))
    }

    /// `permission` muss vom Modul deklariert sein; ohne Deklaration entsteht keine Route.
    /// `body: .stream` (WP-D2, Uploads) liefert den Body gestreamt statt gepuffert; die Größe begrenzt dann der Handler selbst.
    public func on(_ method: HTTPMethod, _ path: PathComponent..., permission: String, body: HTTPBodyStreamStrategy = .collect,
                   use handler: @escaping @Sendable (Request) async throws -> Response) {
        precondition(app.hubModules.module(key)?.permissions.contains { $0.name == permission } == true, "Berechtigung \(permission) nicht von Modul \(key) deklariert")
        group.grouped(ModuleGuard(module: key, permission: permission)).on(method, path, body: body, use: handler)
        let rest = path.map { "\($0)" }.map { $0.hasPrefix(":") ? "{\($0.dropFirst())}" : $0 }
        let template = (["api", "v1", "tenants", "{tenant}", key] + rest).joined(separator: "/")
        app.moduleRoutes.append(ModuleRouteInfo(module: key, method: method.rawValue, path: "/" + template, permission: permission))
    }

    /// WP-D4: Route mit API-Token (`Authorization: Bearer lhp_…`) und Scope statt Sitzung. Mandant, Modulschalter und Modulberechtigung der Rolle des Token-Inhabers
    /// werden wie bei Sitzungen geprüft; ein Token gilt in allen Mandanten, in denen der Inhaber Mitglied ist.
    public func onToken(_ method: HTTPMethod, _ path: PathComponent..., scope: String, permission: String, body: HTTPBodyStreamStrategy = .collect,
                        use handler: @escaping @Sendable (Request) async throws -> Response) {
        precondition(app.hubModules.module(key)?.permissions.contains { $0.name == permission } == true, "Berechtigung \(permission) nicht von Modul \(key) deklariert")
        precondition(app.hubModules.module(key)?.tokenScopes.contains(scope) == true, "Scope \(scope) nicht von Modul \(key) deklariert")
        tokenGroup.grouped(ApiTokenModuleGuard(scope: scope, module: key, permission: permission)).on(method, path, body: body, use: handler)
        let rest = path.map { "\($0)" }.map { $0.hasPrefix(":") ? "{\($0.dropFirst())}" : $0 }
        let template = (["api", "v1", "tenants", "{tenant}", key] + rest).joined(separator: "/")
        app.moduleTokenRoutes.append(ModuleRouteInfo(module: key, method: method.rawValue, path: "/" + template, permission: permission))
    }
}

/// Betreiber-Routen eines Moduls unter `/api/v1/operator/<key>/...` (Karte 22D52A15). Nur Betreiberkonten mit Sitzung (sonst 401/403), kein Mandant, kein Geräte- oder API-Token.
public struct OperatorRoutes {
    public let key: ModuleKey
    private let group: any RoutesBuilder

    init(api: any RoutesBuilder, module: any HubModule) {
        self.key = module.key
        self.group = api.grouped(RequireSession(operator: true)).grouped("operator", PathComponent(stringLiteral: module.key))
    }

    public func on(_ method: HTTPMethod, _ path: PathComponent..., use handler: @escaping @Sendable (Request) async throws -> Response) {
        group.on(method, path, body: .collect, use: handler)
    }
}
