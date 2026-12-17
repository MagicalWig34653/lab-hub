import Foundation
import SQLKit

/// Objektspeicher-Konfiguration aus der Umgebung (`OBJECT_STORE`, `OBJECT_STORE_FS_PATH`, `HUB_REPLICAS`, `S3_*`; jeweils auch `_FILE`).
public struct ObjectStoreConfig: Sendable, Equatable {
    public var kind: ObjectStoreKind
    public var fsPath: String?
    public var replicas: Int
    /// Only with `kind == .s3`.
    public var s3: S3Config?

    public init(kind: ObjectStoreKind, fsPath: String? = nil, replicas: Int = 1, s3: S3Config? = nil) {
        self.kind = kind; self.fsPath = fsPath; self.replicas = replicas; self.s3 = s3
    }

    /// Standard ohne Angabe: `db` (kleinste Installation; keine Container-Dateisystem-Zustände).
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> ObjectStoreConfig {
        let raw = (try HubConfig.value("OBJECT_STORE", env) ?? "db").lowercased()
        guard let kind = ObjectStoreKind(rawValue: raw) else { throw ConfigError(description: "OBJECT_STORE muss fs, db oder s3 sein") }
        let reps = try HubConfig.value("HUB_REPLICAS", env).map { Int($0) } ?? 1
        guard let reps, reps >= 1 else { throw ConfigError(description: "HUB_REPLICAS ungültig") }
        var s3: S3Config?
        if kind == .s3 {
            func value(_ name: String) throws -> String { try HubConfig.value(name, env) ?? "" }
            s3 = S3Config(endpoint: try value("S3_ENDPOINT"), region: try HubConfig.value("S3_REGION", env) ?? "us-east-1", bucket: try value("S3_BUCKET"),
                          accessKey: try value("S3_ACCESS_KEY"), secretKey: try value("S3_SECRET_KEY"))
        }
        return ObjectStoreConfig(kind: kind, fsPath: try HubConfig.value("OBJECT_STORE_FS_PATH", env), replicas: reps, s3: s3)
    }

    /// Wirft bei unbrauchbarer Konfiguration; liefert Warnungen für riskante, aber erlaubte Konfigurationen.
    public func validate() throws -> [String] {
        var warnings: [String] = []
        switch kind {
        case .fs:
            guard let p = fsPath, p.hasPrefix("/") else { throw ConfigError(description: "OBJECT_STORE=fs braucht OBJECT_STORE_FS_PATH (absoluter Pfad eines Volumes)") }
            if replicas > 1 {
                warnings.append("OBJECT_STORE=fs mit \(replicas) Repliken: Dateisystem-Speicher ist nur für einen einzelnen Host mit gemeinsamem Volume geeignet (ADR 0003); für Swarm S3 verwenden (docs/ANLEITUNG-S3.md).")
            }
        case .db:
            break
        case .s3:
            guard let s3 else { throw ConfigError(description: "OBJECT_STORE=s3 braucht S3_ENDPOINT") }
            try s3.validate()
        }
        return warnings
    }

    public func makeStore(db: (any SQLDatabase)?) throws -> any ObjectStore {
        _ = try validate()
        switch kind {
        case .fs: return FilesystemObjectStore(root: URL(fileURLWithPath: fsPath!, isDirectory: true))
        case .db:
            guard let db else { throw ConfigError(description: "OBJECT_STORE=db braucht eine Datenbank") }
            return PostgresObjectStore(db)
        case .s3:
            // Documents stored before the switch stay readable: the database always, the volume if its path is configured.
            var earlier: [any OrphanSweepableStore] = db.map { [PostgresObjectStore($0)] } ?? []
            if let fsPath, fsPath.hasPrefix("/") { earlier.append(FilesystemObjectStore(root: URL(fileURLWithPath: fsPath, isDirectory: true))) }
            return LayeredObjectStore(primary: S3ObjectStore(s3!), earlier: earlier)
        }
    }
}
