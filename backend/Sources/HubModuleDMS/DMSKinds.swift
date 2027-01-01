import Fluent

// Card C7552498, test first: the migration is still empty.
struct CreateDMSKinds: AsyncMigration {
    let name = "dms_057_kinds"
    func prepare(on db: any Database) async throws {}
    func revert(on db: any Database) async throws {}
}
