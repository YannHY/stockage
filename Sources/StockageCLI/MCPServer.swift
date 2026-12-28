import Foundation
import StockageCore
import Synchronization

/// Model Context Protocol over stdin and stdout, one JSON message per line.
///
/// Since 2026-07-28 every request names its protocol version and there is no
/// handshake; older clients open with `initialize`. Both are served.
final class MCPServer: Sendable {
    static let currentVersion = "2026-07-28"
    static let handshakeVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let meta = "io.modelcontextprotocol/"

    static let instructions = """
        Stockage analyse l'espace disque de ce Mac, en lecture seule : aucun outil ne supprime quoi que ce soit. \
        Commencer par status, puis cleanup_list pour ce qui se nettoie, ou scan et large pour comprendre ce qui prend de la place. \
        Les tailles sont en octets (1 Go = 1 000 000 000). Si un outil répond « Analyse en cours », refaire le même appel. \
        Si fullDiskAccess est faux, signaler que les données protégées des apps ne sont pas comptées. \
        Le nettoyage se fait dans l'app Stockage, par l'utilisateur. \
        \(chartAdvice)
        """

    /// Also in `stockage --help`, for agents that use the command instead of the server.
    static let chartAdvice = """
        Dès qu'une réponse compare plusieurs tailles, l'accompagner d'un graphique sans attendre que l'utilisateur le demande, \
        si l'interface permet d'en afficher ; sinon, de barres en texte. \
        Barres horizontales triées pour des dossiers ou des fichiers, barre unique découpée pour l'état du disque. \
        Ne pas mettre côte à côte un dossier et son propre contenu. Pas de graphique pour un seul chiffre.
        """

    private struct State {
        var usesHandshake = false
        var calls: [JSONValue: Task<Void, Never>] = [:]
    }

    struct Failure: Error {
        let code: Int64
        let message: String
        var data: JSONValue?
    }

    private let analyzer: Analyzer
    private let state = Mutex(State())
    private let send: @Sendable (JSONValue) -> Void

    /// Many clients give up on a call after a minute: answer before that.
    init(analyzer: Analyzer = Analyzer(patience: .seconds(40)),
         send: @escaping @Sendable (JSONValue) -> Void = MCPServer.writeLine) {
        self.analyzer = analyzer
        self.send = send
    }

    /// Reads messages until stdin closes, then exits.
    func serve() -> Never {
        while let line = readLine() {
            if !line.allSatisfy(\.isWhitespace) { receive(line) }
        }
        exit(0)
    }

    private static let output = Mutex(FileHandle.standardOutput)

    static func writeLine(_ message: JSONValue) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var data = try? encoder.encode(message) else { return }
        data.append(0x0A)
        output.withLock { try? $0.write(contentsOf: data) }
    }

    // MARK: Messages

    func receive(_ line: String) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
            reply(.null, .failure(Failure(code: -32700, message: "Parse error")))
            return
        }
        let id = message["id"]
        guard let method = message["method"]?.string else {
            // A stray response needs no answer; anything else is not a request.
            if message["result"] == nil, message["error"] == nil {
                reply(id ?? .null, .failure(Failure(code: -32600, message: "Invalid Request")))
            }
            return
        }
        let params = message["params"] ?? [:]
        guard let id, id != .null else {
            if method == "notifications/cancelled", let target = params["requestId"] {
                state.withLock { $0.calls.removeValue(forKey: target) }?.cancel()
            }
            return
        }
        do throws(Failure) {
            if let result = try answer(method, params, id: id) { reply(id, .success(result)) }
        } catch {
            reply(id, .failure(error))
        }
    }

    /// nil when the answer will come later.
    private func answer(_ method: String, _ params: JSONValue, id: JSONValue) throws(Failure) -> JSONValue? {
        if method == "initialize" {
            state.withLock { $0.usesHandshake = true }
            let requested = params["protocolVersion"]?.string ?? ""
            return [
                "protocolVersion": .string(Self.handshakeVersions.contains(requested) ? requested : Self.handshakeVersions[0]),
                "capabilities": ["tools": [:]],
                "serverInfo": Self.serverInfo,
                "instructions": .string(Self.instructions),
            ]
        }
        let modern = try isModern(params)
        switch method {
        case "ping":
            return complete([:], modern)
        case "server/discover":
            return complete([
                "supportedVersions": .array(([Self.currentVersion] + Self.handshakeVersions).map { .string($0) }),
                "capabilities": ["tools": [:]],
                "instructions": .string(Self.instructions),
                "ttlMs": 3_600_000, "cacheScope": "public",
            ], modern)
        case "tools/list":
            var result: [String: JSONValue] = ["tools": .array(Tool.all.map(\.declaration))]
            if modern {
                result["ttlMs"] = 3_600_000
                result["cacheScope"] = "public"
            }
            return complete(result, modern)
        case "tools/call":
            guard let name = params["name"]?.string, let tool = Tool.all.first(where: { $0.name == name }) else {
                throw Failure(code: -32602, message: "Unknown tool: \(params["name"]?.string ?? "")")
            }
            guard let arguments = (params["arguments"] ?? [:]).object else {
                throw Failure(code: -32602, message: "Invalid params: arguments must be an object")
            }
            call(tool, arguments, id: id, modern: modern)
            return nil
        default:
            throw Failure(code: -32601, message: "Method not found: \(method)")
        }
    }

    private func isModern(_ params: JSONValue) throws(Failure) -> Bool {
        guard let version = params["_meta"]?[Self.meta + "protocolVersion"]?.string else {
            if state.withLock({ $0.usesHandshake }) { return false }
            throw Failure(code: -32602, message: "Invalid params: missing _meta \(Self.meta)protocolVersion")
        }
        guard version == Self.currentVersion else {
            throw Failure(code: -32022, message: "Unsupported protocol version", data: [
                "supported": .array(([Self.currentVersion] + Self.handshakeVersions).map { .string($0) }),
                "requested": .string(version),
            ])
        }
        guard params["_meta"]?[Self.meta + "clientCapabilities"]?.object != nil else {
            throw Failure(code: -32602, message: "Invalid params: missing _meta \(Self.meta)clientCapabilities")
        }
        return true
    }

    private func call(_ tool: Tool, _ arguments: [String: JSONValue], id: JSONValue, modern: Bool) {
        // Registered under the lock, so that a very fast call cannot finish before it is known.
        state.withLock { state in
            state.calls[id] = Task { [self] in
                var text: String
                var failed = false
                do {
                    let (parsed, refresh) = try tool.parse(arguments)
                    let report = try await analyzer.run(parsed.command, limit: parsed.limit, refresh: refresh)
                    text = try StockageCommand.json(report, pretty: false)
                } catch let running as Analyzer.StillRunning {
                    text = running.localizedDescription
                } catch {
                    text = error.localizedDescription
                    failed = true
                }
                // Gone when the client cancelled: it expects no answer.
                guard self.state.withLock({ $0.calls.removeValue(forKey: id) }) != nil else { return }
                reply(id, .success(complete(["content": [["type": "text", "text": .string(text)]],
                                             "isError": .bool(failed)], modern)))
            }
        }
    }

    // MARK: Answers

    private static let serverInfo: JSONValue = [
        "name": "stockage", "title": "Stockage", "version": .string(version),
    ]

    /// The version of the app that contains this tool (Stockage.app/Contents/Helpers/stockage).
    private static let version: String = {
        let contents = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        let info = contents.flatMap { NSDictionary(contentsOf: $0.appending(path: "Info.plist")) }
        return info?["CFBundleShortVersionString"] as? String ?? "dev"
    }()

    private func complete(_ fields: [String: JSONValue], _ modern: Bool) -> JSONValue {
        guard modern else { return .object(fields) }
        return .object(fields.merging([
            "resultType": "complete", "_meta": .object([Self.meta + "serverInfo": Self.serverInfo]),
        ]) { $1 })
    }

    private func reply(_ id: JSONValue, _ result: Result<JSONValue, Failure>) {
        switch result {
        case .success(let value):
            send(["jsonrpc": "2.0", "id": id, "result": value])
        case .failure(let failure):
            var error: [String: JSONValue] = ["code": .int(failure.code), "message": .string(failure.message)]
            error["data"] = failure.data
            send(["jsonrpc": "2.0", "id": id, "error": .object(error)])
        }
    }
}
