import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import XCTest

/// WP-H10 (Befund 8): minimaler feindlicher IMAP-Server (TLS, selbstsigniertes Zertifikat per `openssl`), synthetisch. Moduswerte: `normal`, `lines` (endlose untagged-Zeilen),
/// `literals` (viele große Literale), `longline` (Zeile ohne Zeilenende), `nokeywords` (no custom flags, odd folder list), `listflood` (endless folder list),
/// `expanding` (characters that grow in upper case before a response code), `hugename` / `hugedelimiter` (folder list entry far beyond any real one).
/// With one unread mail (`inboxMail`): `searchrefused` / `searchlong` (the search of a rule fails, the one for unread mails works), `fetchrefused` (mail 1 cannot be read, mail 2 can).
final class HostileIMAPServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _mode = "normal"
    var mode: String { get { lock.lock(); defer { lock.unlock() }; return _mode } set { lock.lock(); _mode = newValue; lock.unlock() } }
    /// The mail the server hands out in the modes with a mail.
    nonisolated(unsafe) var inboxMail = Data()
    let port: Int
    private let channel: Channel
    private let dir: URL

    private init(channel: Channel, port: Int, dir: URL) { self.channel = channel; self.port = port; self.dir = dir }

    static func make() async throws -> HostileIMAPServer? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("labhub-h10-imap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", dir.appendingPathComponent("k.pem").path, "-out", dir.appendingPathComponent("c.pem").path,
                       "-days", "1", "-subj", "/CN=127.0.0.1"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        guard p.terminationStatus == 0 else { return nil }
        let config = TLSConfiguration.makeServerConfiguration(certificateChain: try NIOSSLCertificate.fromPEMFile(dir.appendingPathComponent("c.pem").path).map { .certificate($0) },
                                                              privateKey: .file(dir.appendingPathComponent("k.pem").path))
        let context = try NIOSSLContext(configuration: config)
        let box = ModeBox()
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context))
                    try ch.pipeline.syncOperations.addHandler(HostileHandler(mode: { box.get() }, mail: { box.server?.inboxMail ?? Data() }))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        guard let port = channel.localAddress?.port else { return nil }
        let server = HostileIMAPServer(channel: channel, port: port, dir: dir)
        box.server = server
        return server
    }

    func stop() async { try? await channel.close(); try? FileManager.default.removeItem(at: dir) }

    private final class ModeBox: @unchecked Sendable {
        weak var server: HostileIMAPServer?
        func get() -> String { server?.mode ?? "normal" }
    }

    private final class HostileHandler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer
        typealias OutboundOut = ByteBuffer
        let mode: () -> String
        var pending = ""
        var awaitingAuth: String?
        let mail: () -> Data
        init(mode: @escaping () -> String, mail: @escaping () -> Data) { self.mode = mode; self.mail = mail }

        func channelActive(context: ChannelHandlerContext) {
            context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "* OK ready\r\n")), promise: nil)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            pending += String(buffer: unwrapInboundIn(data))
            while let r = pending.range(of: "\r\n") {
                let line = String(pending[..<r.lowerBound]); pending.removeSubrange(..<r.upperBound)
                handle(line, context)
            }
        }

        private func send(_ s: String, _ context: ChannelHandlerContext) { context.write(wrapOutboundOut(ByteBuffer(string: s)), promise: nil) }

        private func handle(_ line: String, _ context: ChannelHandlerContext) {
            if let tag = awaitingAuth { awaitingAuth = nil; send("\(tag) OK authenticated\r\n", context); context.flush(); return }
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2 else { return }
            let tag = parts[0], command = parts[1].uppercased()
            switch command {
            case "CAPABILITY": send("* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\n\(tag) OK done\r\n", context)
            case "AUTHENTICATE": awaitingAuth = tag; send("+ \r\n", context)
            case "LOGOUT": send("* BYE\r\n\(tag) OK bye\r\n", context)
            case "LIST" where mode() == "nokeywords":
                send("* LIST (\\HasNoChildren) \"/\" INBOX\r\n* LIST (\\Noselect) \"/\" \"Nur Ebene\"\r\n* LIST () \"/\" {10}\r\nMit \"Q\" \\x\r\n", context)
                send("* LIST () NIL \"Entw&APw-rfe\"\r\n* LIST () \"/\" \"Kaputt&!!-\"\r\n* LIST () \"/\" \"A&-B\"\r\n* LIST () \"/\" \"Steuer&AAo-zeichen\"\r\n\(tag) OK done\r\n", context)
            case "LIST" where mode() == "listflood":
                for i in 0..<20_000 { send("* LIST () \"/\" \"Ordner \(i)\"\r\n", context) }
                send("\(tag) OK done\r\n", context)
            case "LIST" where mode() == "hugename": send("* LIST () \"/\" {6000000}\r\n\(String(repeating: "A", count: 6_000_000))\r\n\(tag) OK done\r\n", context)
            case "LIST" where mode() == "hugedelimiter": send("* LIST () \"\(String(repeating: "/", count: 5_000))\" Belege\r\n\(tag) OK done\r\n", context)
            case "UID": uid(parts.count > 2 ? parts[2] : "", tag: tag, context)
            case "SELECT", "EXAMINE":
                switch mode() {
                case "expanding": send("* OK \(String(repeating: "\u{149}", count: 20))[UIDVALIDITY 1]\r\n", context)
                case "searchrefused", "searchlong", "fetchrefused": send("* OK [UIDVALIDITY 7] ok\r\n", context)
                case "lines": for _ in 0..<5_000 { send("* 1 EXISTS\r\n", context) }
                case "literals":
                    let block = String(repeating: "A", count: 900_000)
                    for _ in 0..<8 { send("* 1 FETCH (BODY[] {900000}\r\n\(block))\r\n", context) }
                case "nokeywords": send("* FLAGS (\\Answered \\Flagged \\Deleted \\Seen)\r\n* OK [PERMANENTFLAGS (\\Answered \\Flagged \\Deleted \\Seen)] limited\r\n* OK [UIDVALIDITY 7] ok\r\n", context)
                case "longline": send(String(repeating: "x", count: 1_500_000), context)
                default: send("* 1 EXISTS\r\n", context)
                }
                if mode() != "longline" { send("\(tag) OK [READ-WRITE] done\r\n", context) }
            default: send("\(tag) OK\r\n", context)
            }
            context.flush()
        }

        private func uid(_ rest: String, tag: String, _ context: ChannelHandlerContext) {
            let unread = rest.hasPrefix("SEARCH UNSEEN"), fetch = rest.hasPrefix("FETCH")
            switch mode() {
            case "searchrefused" where rest.hasPrefix("SEARCH") && !unread: send("\(tag) NO cannot search for this\r\n", context); return
            case "searchlong" where rest.hasPrefix("SEARCH") && !unread: send("* SEARCH " + String(repeating: "1 ", count: 800_000) + "\r\n\(tag) OK done\r\n", context); return
            case "fetchrefused" where rest.hasPrefix("SEARCH"): send("* SEARCH\(unread ? "" : " 1 2")\r\n\(tag) OK done\r\n", context); return
            case "fetchrefused" where rest.hasPrefix("FETCH 1 (BODY"): send("\(tag) NO this mail is damaged\r\n", context); return
            case "expanding" where fetch: send("* 1 FETCH (\(String(repeating: "\u{149}", count: 20)) RFC822.SIZE 5)\r\n\(tag) OK done\r\n", context); return
            default: break
            }
            let bytes = mail()
            if unread { send("* SEARCH 1\r\n", context) }
            if fetch, rest.contains("RFC822.SIZE") { send("* 1 FETCH (RFC822.SIZE \(bytes.count))\r\n", context) }
            else if fetch { send("* 1 FETCH (BODY[] {\(bytes.count)}\r\n\(String(decoding: bytes, as: UTF8.self)))\r\n", context) }
            send("\(tag) OK done\r\n", context)
        }
    }
}
