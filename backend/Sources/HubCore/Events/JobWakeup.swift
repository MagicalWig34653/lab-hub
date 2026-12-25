import Vapor
import FluentPostgresDriver

/// WP-K7 (ADR 0003 no. 5): `LISTEN` on its own connection wakes an idle worker. Only a hint; the worker keeps polling, so a lost connection costs latency only.
enum JobWakeup {
    static func listen(_ config: HubConfig, worker: JobWorker, logger: Logger) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                do {
                    let connection = try await PostgresConnection.connect(
                        configuration: .init(host: config.dbHost, port: config.dbPort, username: config.dbUser, password: config.dbPassword,
                                             database: config.dbName, tls: .disable), id: 1, logger: logger)
                    do {
                        for try await _ in try await connection.listen(EventOutbox.channel) { worker.wake() }
                    } catch { if !Task.isCancelled { logger.warning("job wake-up connection lost") } }
                    try? await connection.close()
                } catch { logger.warning("job wake-up unavailable") }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}
