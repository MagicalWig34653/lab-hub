import Foundation

/// Zwischenablage für fertige PDFs (eigenes Volume, Zustand ist in der Bridge erlaubt): Ein Eintrag gilt erst mit seiner JSON-Datei als
/// vollständig; er bleibt bis zur bestätigten `done`-Meldung oder einer endgültigen Ablehnung. So übersteht ein Ergebnis Hub-Ausfall und Neustart.
struct Spool {
    struct Entry: Codable {
        let job: UUID
        let params: ScanParams
        let pages: Int
        let createdAt: Date
    }

    let dir: URL

    func pdf(_ job: UUID) -> URL { dir.appendingPathComponent("\(job.uuidString.lowercased()).pdf") }
    private func meta(_ job: UUID) -> URL { dir.appendingPathComponent("\(job.uuidString.lowercased()).json") }

    func store(_ entry: Entry, pdf source: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let part = dir.appendingPathComponent("\(entry.job.uuidString.lowercased()).part")
        try? FileManager.default.removeItem(at: part)
        try FileManager.default.copyItem(at: source, to: part)
        try? FileManager.default.removeItem(at: pdf(entry.job))
        try FileManager.default.moveItem(at: part, to: pdf(entry.job))
        try encoder.encode(entry).write(to: meta(entry.job), options: .atomic)
    }

    func entries() -> [Entry] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Entry.self, from: Data(contentsOf: $0)) }
            .filter { FileManager.default.fileExists(atPath: pdf($0.job).path) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func remove(_ job: UUID) {
        try? FileManager.default.removeItem(at: meta(job))
        try? FileManager.default.removeItem(at: pdf(job))
    }

    private var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    private var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// Der Bridge-Dienst: meldet Geräte, fragt Aufträge ab (Polling, nur ausgehend), scannt, baut das PDF und lädt es über die Scan-API hoch.
/// Kein Auftrag wird nach einem Abbruch automatisch neu gescannt; ein fertiges PDF geht über die Zwischenablage nicht verloren.
public actor Bridge {
    let config: BridgeConfig
    let hub: HubAPI
    let scanner: ScannerBackend
    let spool: Spool
    private var devices: [String: ScannerDevice] = [:]
    private var lastRefresh: Date?

    public init(config: BridgeConfig, hub: HubAPI, scanner: ScannerBackend) {
        self.config = config
        self.hub = hub
        self.scanner = scanner
        spool = Spool(dir: config.spoolDir)
    }

    /// Dauerbetrieb: offene Ergebnisse zuerst, dann Geräte melden und Aufträge abfragen (3 s, im Leerlauf langsam bis 15 s).
    public func run() async {
        await deliverSpool()
        var idle = 0
        while !Task.isCancelled {
            var ran = false
            do {
                if lastRefresh.map({ Date().timeIntervalSince($0) >= config.deviceRefreshSeconds }) ?? true { try await refreshDevices() }
                ran = try await pollOnce()
            } catch {
                log("Abfrage fehlgeschlagen: \(describe(error))")
            }
            await deliverSpool()
            idle = ran ? 0 : min(idle + 1, 5)
            let wait = idle == 0 ? config.pollSeconds : min(config.idlePollSeconds, config.pollSeconds * Double(idle + 1))
            await pause(wait)
        }
    }

    /// Geräteliste aus SANE lesen und dem Hub melden (ersetzt die bisherige Liste).
    public func refreshDevices() async throws {
        let found = try await scanner.devices()
        devices = Dictionary(found.map { (DeviceList.key(for: $0.name), $0) }, uniquingKeysWith: { first, _ in first })
        let registrations = found.map { DeviceRegistration(key: DeviceList.key(for: $0.name), name: $0.label, capabilities: $0.options.capabilities) }
        try await hub.register(name: config.name, version: config.version, devices: registrations)
        lastRefresh = Date()
        log("\(found.count) Gerät(e) gemeldet")
    }

    /// Einen Auftrag übernehmen und vollständig abarbeiten; `false`, wenn keiner da war.
    public func pollOnce() async throws -> Bool {
        guard let job = try await hub.claim() else { return false }
        log("Auftrag \(job.id.uuidString.lowercased()) übernommen")
        let dir = config.workDir.appendingPathComponent(job.id.uuidString.lowercased())
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await process(job, dir: dir)
        } catch let error as ScanError {
            await finish(job.id, JobReport(state: "failed", errorCode: error.code))
        } catch is Abort {
            // Hub kennt den Auftrag nicht mehr oder lehnt den Wechsel ab (z. B. Lease abgelaufen): nichts weiter tun
        } catch {
            await finish(job.id, JobReport(state: "failed", errorCode: "bridge_error"))
        }
        return true
    }

    /// Abbruch durch den Nutzer oder den Hub; beendet den Auftrag ohne weitere Meldung
    private struct Abort: Error {}

    private func process(_ job: ClaimedJob, dir: URL) async throws {
        guard let device = devices[job.deviceKey] else { throw ScanError("device_unknown") }
        _ = try ScanArguments.build(device: device, params: job.params, pattern: "page-%d.png", firstPage: 1)   // Parameter vor dem Scan prüfen
        var pages: [URL] = []
        while true {
            try await report(job.id, JobReport(state: "scanning", pages: pages.count))
            guard let round = try await scanRound(job, device: device, dir: dir, firstPage: pages.count + 1) else {
                await finish(job.id, JobReport(state: "cancelled"))
                throw Abort()
            }
            pages += round
            if pages.count > config.maxPages { throw ScanError("too_many_pages") }
            try await report(job.id, JobReport(state: "waiting_for_page", pages: pages.count))
            switch try await waitForCommand(job.id) {
            case "next_page": continue
            case "cancel":
                await finish(job.id, JobReport(state: "cancelled"))
                throw Abort()
            default: break   // finish oder Wartezeit abgelaufen: die gescannten Seiten gehen nicht verloren
            }
            break
        }
        let pdf = dir.appendingPathComponent("scan.pdf")
        do { try PDFWriter.write(pages: pages, fallbackDPI: job.params.resolution, to: pdf) } catch { throw ScanError("pdf_failed") }
        let size = (try? FileManager.default.attributesOfItem(atPath: pdf.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size > config.maxUploadBytes { throw ScanError("too_large") }
        let entry = Spool.Entry(job: job.id, params: job.params, pages: pages.count, createdAt: Date())
        try spool.store(entry, pdf: pdf)   // ab hier geht das Ergebnis nicht mehr verloren, auch nicht bei Hub-Ausfall oder Neustart
        await deliver(entry)
    }

    /// Eine Scan-Runde; währenddessen Lebenszeichen (Lease) und Abbruchwunsch prüfen. `nil` = abgebrochen.
    private func scanRound(_ job: ClaimedJob, device: ScannerDevice, dir: URL, firstPage: Int) async throws -> [URL]? {
        let scanner = self.scanner
        let params = job.params
        let task = Task { try await scanner.scan(device: device, params: params, into: dir, firstPage: firstPage) }
        let watcher = Task { [hub, config] () -> Bool in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(config.heartbeatSeconds * 1_000_000_000))
                if Task.isCancelled { return false }
                if let result = try? await hub.report(job: job.id, JobReport()), result.commands.contains("cancel") {
                    task.cancel()
                    return true
                }
            }
            return false
        }
        defer { watcher.cancel() }
        do {
            let pages = try await task.value
            watcher.cancel()
            return await watcher.value ? nil : pages
        } catch {
            watcher.cancel()
            if await watcher.value { return nil }
            if let scanError = error as? ScanError { throw scanError }
            throw ScanError("scan_failed")
        }
    }

    /// Wartet auf `next_page`, `finish` oder `cancel`; hält dabei die Lease. Liefert nil, wenn die Wartezeit abläuft.
    private func waitForCommand(_ job: UUID) async throws -> String? {
        let start = Date()
        while Date().timeIntervalSince(start) < config.pageWaitSeconds {
            await pause(config.pollSeconds)
            let result: ReportResult
            do {
                result = try await hub.report(job: job, JobReport())
            } catch HubFailure.transient {
                continue
            } catch {
                throw Abort()
            }
            for command in ["cancel", "finish", "next_page"] where result.commands.contains(command) { return command }
        }
        return nil
    }

    /// Offene Ergebnisse aus der Zwischenablage hochladen (beim Start und nach jeder Abfrage).
    public func deliverSpool() async {
        for entry in spool.entries() { await deliver(entry) }
    }

    /// Upload mit `Idempotency-Key: scan-<job>` und `done`; vorübergehende Fehler lassen den Eintrag liegen (nächster Versuch lädt
    /// idempotent dasselbe Dokument), endgültige Ablehnung oder Ablauf der Frist melden `failed`.
    private func deliver(_ entry: Spool.Entry) async {
        if Date().timeIntervalSince(entry.createdAt) >= config.spoolMaxAgeSeconds {
            await finish(entry.job, JobReport(state: "failed", errorCode: "upload_expired"))
            spool.remove(entry.job)
            return
        }
        // `uploading` vor jedem Versuch (wiederholbar); nach Neustart oder verlorener Meldung steht der Auftrag sonst noch auf waiting_for_page.
        // Ablehnung ist hier unschädlich (z. B. failed/bridge_lost: das späte `done` nimmt der Hub trotzdem an).
        _ = try? await hub.report(job: entry.job, JobReport(state: "uploading", pages: entry.pages))
        let document: UUID
        do {
            document = try await hub.upload(job: entry.job, file: spool.pdf(entry.job), filename: filename(entry), params: entry.params)
        } catch HubFailure.rejected(let status, let code) {
            log("Upload abgelehnt (\(status) \(code)), Auftrag \(entry.job.uuidString.lowercased())")
            await finish(entry.job, JobReport(state: "failed", errorCode: "upload_rejected"))
            spool.remove(entry.job)
            return
        } catch {
            log("Upload später erneut: \(describe(error))")
            return
        }
        do {
            _ = try await hub.report(job: entry.job, JobReport(state: "done", pages: entry.pages, documentID: document))
            spool.remove(entry.job)
            log("Auftrag \(entry.job.uuidString.lowercased()) fertig: \(entry.pages) Seite(n)")
        } catch HubFailure.rejected(let status, let code) {
            log("done abgelehnt (\(status) \(code)), Auftrag \(entry.job.uuidString.lowercased())")
            spool.remove(entry.job)
        } catch {
            log("done später erneut: \(describe(error))")
        }
    }

    private func filename(_ entry: Spool.Entry) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return "Scan \(formatter.string(from: entry.createdAt)).pdf"
    }

    /// Zustandsmeldung, deren Ablehnung den Auftrag beendet (z. B. Lease abgelaufen, Abbruch durch den Nutzer).
    private func report(_ job: UUID, _ report: JobReport) async throws {
        do {
            let result = try await hub.report(job: job, report)
            if result.commands.contains("cancel"), report.state != "cancelled" {
                await finish(job, JobReport(state: "cancelled"))
                throw Abort()
            }
        } catch HubFailure.rejected {
            throw Abort()
        } catch HubFailure.transient {
            throw Abort()   // Zustand unklar: nicht weiterscannen; ohne Lebenszeichen endet der Auftrag beim Hub über die Lease
        }
    }

    /// Abschlussmeldung, Fehler nur protokolliert
    private func finish(_ job: UUID, _ report: JobReport) async {
        do { _ = try await hub.report(job: job, report) } catch { log("Meldung \(report.state ?? "-") fehlgeschlagen: \(describe(error))") }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case let e as HubFailure: return "\(e)"
        case let e as ScanError: return e.code
        default: return String(describing: type(of: error))
        }
    }

    nonisolated func log(_ message: String) {
        FileHandle.standardError.write(Data("lab-hub-bridge: \(message)\n".utf8))
    }
}
