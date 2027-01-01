import Foundation
import Testing
@testable import Stockage
@testable import StockageCore

@MainActor
@Suite struct ExplorerModelTests {
    private let home = FileManager.default.temporaryDirectory
        .appending(path: "stockage-explorer-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func write(_ path: String) throws {
        let file = home.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2_000_000).write(to: file)
    }

    private func settle(_ explorer: ExplorerModel) async throws {
        for _ in 0..<500 where explorer.isListing || explorer.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!explorer.isListing && explorer.pending == 0)
    }

    private func size(_ name: String, in explorer: ExplorerModel) -> Int64? {
        explorer.items.first { $0.name == name }?.size
    }

    @Test func aNewScanReplacesMeasuredSizes() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Projet/a.bin")
        try write("Autre/a.bin")
        let explorer = ExplorerModel(url: home)
        explorer.start()
        try await settle(explorer)
        let before = try #require(size("Projet", in: explorer))
        let kept = try #require(explorer.items.first { $0.name == "Autre" }?.url)
        explorer.selection = [kept]

        try write("Projet/b.bin")
        let tree = try DiskScanner.buildTree(root: home, options: ScanOptions(), progress: ScanProgress())
        let after = try #require(tree.descendant("Projet")?.size)
        #expect(after > before)
        explorer.knownSize = { tree.node(atPath: $0)?.size }
        explorer.scanDidFinish()
        try await settle(explorer)
        #expect(size("Projet", in: explorer) == after)
        #expect(explorer.selection == [kept])

        explorer.go(to: kept)
        try await settle(explorer)
        explorer.goBack()
        try await settle(explorer)
        #expect(size("Projet", in: explorer) == after)
    }

    @Test func measuresAgainAfterACleanup() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Projet/a.bin")
        let explorer = ExplorerModel(url: home)
        explorer.start()
        try await settle(explorer)
        let before = try #require(size("Projet", in: explorer))
        try write("Projet/b.bin")
        explorer.cleanupDidFinish()
        try await settle(explorer)
        #expect(try #require(size("Projet", in: explorer)) > before)
    }

    /// Entering other apps' containers without full access makes macOS ask for each of them.
    @Test func leavesOutTheSameFoldersAsTheScan() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try write("Library/Containers/Exemple/a.bin")
        try write("Library/Autre/a.bin")
        let options = ScanOptions(home: home, hasFullDiskAccess: false)
        let tree = try DiskScanner.buildTree(root: home, options: options, progress: ScanProgress())
        let explorer = ExplorerModel(url: home)
        explorer.excludedPaths = { options.excludedPaths }
        explorer.start()
        try await settle(explorer)
        #expect(size("Library", in: explorer) == tree.descendant("Library")?.size)
        #expect(DiskScanner.allocatedSize(of: home) > tree.size)
    }
}
