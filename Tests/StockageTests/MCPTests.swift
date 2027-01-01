import Foundation
import Synchronization
import Testing
@testable import StockageCLI
@testable import StockageCore

private func makeFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "stockage-mcp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
    try Data(count: 2_000_000).write(to: root.appending(path: "sub/two.bin"))
    return root
}

@Suite struct AnalyzerTests {
    private func root(_ report: any Report) throws -> ScanReport { try #require(report as? ScanReport) }

    @Test func reusesABiggerScanUntilRefreshed() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let analyzer = Analyzer(home: folder)
        let sub = folder.appending(path: "sub").cleanPath

        _ = try await analyzer.run(.scan(path: folder.cleanPath, depth: 1), limit: 20)
        try Data(count: 3_000_000).write(to: folder.appending(path: "sub/three.bin"))
        let kept = try root(await analyzer.run(.scan(path: sub, depth: 1), limit: 20))
        #expect(kept.coverage.analyzedRoot == folder.cleanPath)
        #expect(kept.root.items == 1)

        let fresh = try root(await analyzer.run(.scan(path: sub, depth: 1), limit: 20, refresh: true))
        #expect(fresh.coverage.analyzedRoot == sub)
        #expect(fresh.root.items == 2)
        // The outdated bigger scan must not come back.
        let again = try root(await analyzer.run(.scan(path: folder.cleanPath, depth: 1), limit: 20))
        #expect(again.root.items == 2)
    }

    @Test func scansAFolderCreatedAfterTheBiggerScan() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let analyzer = Analyzer(home: folder)
        _ = try await analyzer.run(.scan(path: folder.cleanPath, depth: 1), limit: 20)
        try FileManager.default.createDirectory(at: folder.appending(path: "new"), withIntermediateDirectories: true)
        let report = try root(await analyzer.run(.scan(path: folder.appending(path: "new").cleanPath, depth: 1), limit: 20))
        #expect(report.coverage.analyzedRoot.hasSuffix("/new"))
    }

    @Test func aLongScanGivesTheHandBackThenAnswers() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let analyzer = Analyzer(home: folder, patience: .zero)
        // With no patience, calls give up until the scan they started is over.
        var report: (any Report)?
        for _ in 0..<200 where report == nil {
            do { report = try await analyzer.run(.scan(path: folder.cleanPath, depth: 1), limit: 20) }
            catch is Analyzer.StillRunning { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(try root(#require(report)).root.items == 1)
    }

    private final class Access: Sendable {
        let value: Mutex<Bool>
        init(_ value: Bool) { self.value = Mutex(value) }
    }

    @Test(arguments: [true, false]) func forgetsResultsKeptWithAnotherAccess(_ first: Bool) async throws {
        let home = try makeFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let container = home.appending(path: "Library/Containers/Exemple")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try Data(count: 10_000).write(to: container.appending(path: "a.bin"))
        let access = Access(first)
        let analyzer = Analyzer(home: home, hasFullDiskAccess: { access.value.withLock { $0 } })

        for expected in [first, !first] {
            access.value.withLock { $0 = expected }
            let report = try root(await analyzer.run(.scan(path: home.cleanPath, depth: 1), limit: 20))
            #expect(report.coverage.fullDiskAccess == expected)
            #expect(report.root.items == (expected ? 2 : 1))
            // The category that needs this access: no other tool runs here.
            let cleanup = try #require(await analyzer.run(.cleanupList(category: "ios-backups", risk: nil), limit: 20) as? CleanupReport)
            #expect(cleanup.fullDiskAccess == expected)
        }
    }

    @Test func largeExpectsAFolder() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let analyzer = Analyzer(home: folder)
        let file = folder.appending(path: "sub/two.bin").cleanPath
        await #expect(throws: ScanFailure.self) {
            try await analyzer.run(.large(path: file, minSize: 1_000_000, kind: .all, name: nil), limit: 20)
        }
        #expect(try root(await analyzer.run(.scan(path: file, depth: 1), limit: 20)).root.items == 1)
    }

    @Test func aBiggerScanDoesNotCoverWhatItLeavesOut() {
        #expect(Analyzer.covers("/", "/Users"))
        #expect(!Analyzer.covers("/", "/System/Volumes/Data"))
        #expect(!Analyzer.covers("/", "/System"))
        #expect(!Analyzer.covers("/Users", "/UsersOther"))
        #expect(!Analyzer.covers("/", "/dev"))
    }
}

@Suite struct MCPServerTests {
    private final class Client: Sendable {
        let server: MCPServer
        private let messages: AsyncStream<JSONValue>

        init() {
            let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
            messages = stream
            server = MCPServer(analyzer: Analyzer()) { continuation.yield($0) }
        }

        func ask(_ line: String) async throws -> JSONValue {
            server.receive(line)
            for await message in messages { return message }
            throw CancellationError()
        }
    }

    private static let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#

    private func text(_ message: JSONValue) throws -> String {
        guard case .array(let content) = message["result"]?["content"] else { throw CancellationError() }
        return try #require(content.first?["text"]?.string)
    }

    @Test func servesCurrentClientsWithoutHandshake() async throws {
        let client = Client()
        let discovery = try await client.ask(#"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(Self.meta)}}"#)
        #expect(discovery["id"] == "d")
        #expect(discovery["result"]?["resultType"] == "complete")
        let list = try await client.ask(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(Self.meta)}}"#)
        #expect(list["result"]?["cacheScope"] == "public")
        guard case .array(let tools) = list["result"]?["tools"] else { Issue.record("no tools"); return }
        #expect(tools.compactMap { $0["name"]?.string } == ["status", "scan", "large", "cleanup_list"])
        #expect(tools.allSatisfy { $0["annotations"]?["readOnlyHint"] == true })
        let call = try await client.ask(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status",\#(Self.meta)}}"#)
        #expect(call["result"]?["isError"] == false)
        #expect(try text(call).contains("\"purgeable\":"))
    }

    @Test func servesOlderClientsAfterInitialize() async throws {
        let client = Client()
        let hello = try await client.ask(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        #expect(hello["result"]?["protocolVersion"] == "2025-06-18")
        client.server.receive(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        let list = try await client.ask(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        #expect(list["id"] == 1)
        #expect(list["result"]?["tools"] != nil && list["result"]?["resultType"] == nil)
    }

    @Test func reportsProtocolErrors() async throws {
        let client = Client()
        func code(_ line: String) async throws -> JSONValue? { try await client.ask(line)["error"]?["code"] }
        #expect(try await code("pas du JSON") == -32700)
        #expect(try await code(#"{"id":1}"#) == -32600)
        #expect(try await code(#"{"id":1,"method":"tools/list"}"#) == -32602)
        #expect(try await code(#"{"id":1,"method":"inconnue","params":{\#(Self.meta)}}"#) == -32601)
        #expect(try await code(#"{"id":1,"method":"tools/call","params":{"name":"trash",\#(Self.meta)}}"#) == -32602)
        let old = Self.meta.replacingOccurrences(of: "2026-07-28", with: "1900-01-01")
        #expect(try await code(#"{"id":1,"method":"tools/list","params":{\#(old)}}"#) == -32022)
    }

    @Test(arguments: [#"{"depth":0}"#, #"{"depth":"2"}"#, #"{"force":true}"#, #"{"path":"/nexiste-pas"}"#, #"{"path":"--help"}"#])
    func badArgumentsAreToolErrors(_ arguments: String) async throws {
        let answer = try await Client().ask(
            #"{"id":1,"method":"tools/call","params":{"name":"scan","arguments":\#(arguments),\#(Self.meta)}}"#)
        #expect(answer["result"]?["isError"] == true)
    }

    @Test func toolArgumentsBecomeCommands() throws {
        let tools = Dictionary(uniqueKeysWithValues: Tool.all.map { ($0.name, $0) })
        let (large, refresh) = try #require(tools["large"]).parse(
            ["path": "-odd", "min": "1G", "type": "video", "name": "--x", "limit": 5, "refresh": true])
        #expect(large == Arguments(command: .large(path: "-odd", minSize: 1_000_000_000, kind: .video, name: "--x"), limit: 5))
        #expect(refresh)
        #expect(try #require(tools["large"]).parse(["name": ""]).0 == #require(tools["large"]).parse([:]).0)
        #expect(try #require(tools["cleanup_list"]).parse(["risk": "safe"]).0.command == .cleanupList(category: nil, risk: .safe))
    }
}
