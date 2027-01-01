import Fluent
import Vapor

/// Card 7DBE565C. The backup service measures the free space at the target and on the disk of the database before it starts, and
/// refuses with too little (`failure = 'space'`). `space_low`: a run still fits, but it is getting tight.
/// The three values describe the disk that lacks most, as last measured.
struct AddBackupSpace: AsyncMigration {
    let name = "031_backup_space"
    /// One SQL script, also applied by scripts/test-backup-space.sh (the lines between the two markers).
    static let schema = """
        --space-begin
        ALTER TABLE backup_status DROP CONSTRAINT backup_status_failure_check,
          ADD CONSTRAINT backup_status_failure_check CHECK (failure IN ('backup', 'verify', 'space')),
          ADD COLUMN space_free_bytes bigint, ADD COLUMN space_needed_bytes bigint,
          ADD COLUMN space_place text CHECK (space_place IN ('target', 'database', 'shared')), ADD COLUMN space_low boolean NOT NULL DEFAULT false;
        --space-end
        """
    func prepare(on db: any Database) async throws {
        try await run(db, [Self.schema.replacingOccurrences(of: "--space-begin", with: "").replacingOccurrences(of: "--space-end", with: "")])
    }
    func revert(on db: any Database) async throws {
        try await run(db, [
            "UPDATE backup_status SET failure = 'backup' WHERE failure = 'space'",
            """
            ALTER TABLE backup_status DROP COLUMN space_free_bytes, DROP COLUMN space_needed_bytes, DROP COLUMN space_place, DROP COLUMN space_low,
              DROP CONSTRAINT backup_status_failure_check,
              ADD CONSTRAINT backup_status_failure_check CHECK (failure IN ('backup', 'verify'))
            """])
    }
}

/// Free and needed space, only given when it matters.
struct BackupSpace: Content {
    /// `short`: the last run was refused. `low`: warning before that happens; `needed_bytes` is then what should be free.
    let state: String
    /// `target` (directory of the backups on the server), `database` (its disk) or `shared` (both on one disk).
    let place: String
    let free_bytes: Int64
    let needed_bytes: Int64
}
