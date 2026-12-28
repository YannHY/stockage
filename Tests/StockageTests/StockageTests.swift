import Foundation
import Testing
@testable import Stockage

@Suite struct SquarifyTests {
    @Test func coversTheWholeRectangleWithoutOverflow() {
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let values: [Double] = [500, 300, 200, 120, 80, 40, 10, 5, 1]
        let rects = Squarify.layout(values, in: bounds)
        let area = rects.reduce(0) { $0 + $1.width * $1.height }
        #expect(abs(area - bounds.width * bounds.height) < 1)
        for rect in rects {
            #expect(rect.minX >= -0.001 && rect.minY >= -0.001)
            #expect(rect.maxX <= bounds.maxX + 0.001 && rect.maxY <= bounds.maxY + 0.001)
        }
        // Areas are proportional to the values.
        let scale = bounds.width * bounds.height / values.reduce(0, +)
        for (value, rect) in zip(values, rects) {
            #expect(abs(rect.width * rect.height - value * scale) < 0.5)
        }
    }

    @Test func handlesEmptyAndZeroInput() {
        #expect(Squarify.layout([], in: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        #expect(Squarify.layout([0, 0], in: CGRect(x: 0, y: 0, width: 10, height: 10)) == [.zero, .zero])
    }
}

@Suite struct ScannerTests {
    private func makeFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "stockage-tests-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "big/nested"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "empty"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "skipped"), withIntermediateDirectories: true)
        try Data(count: 3_000_000).write(to: root.appending(path: "big/nested/large.bin"))
        try Data(count: 2_000_000).write(to: root.appending(path: "big/medium.bin"))
        for index in 0..<5 {
            try Data(count: 10_000).write(to: root.appending(path: "big/small-\(index).txt"))
        }
        try Data(count: 2_000_000).write(to: root.appending(path: "skipped/hidden.bin"))
        return root
    }

    @Test func buildsTreeWithSizesAndAggregatesSmallFiles() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        var options = ScanOptions()
        options.excludedPaths = [root.appending(path: "skipped").cleanPath]
        let tree = try DiskScanner.buildTree(root: root, options: options, progress: ScanProgress())

        #expect(tree.path == root.cleanPath)
        let big = try #require(tree.descendant("big"))
        #expect(big.size >= 5_050_000)
        #expect(big.itemCount == 7)
        #expect(big.children.first?.name == "nested")
        let others = try #require(big.children.first { $0.kind == .others })
        #expect(others.itemCount == 5)
        #expect(tree.descendant("empty") != nil)
        #expect(tree.descendant("skipped") == nil)

        let files = tree.files(minSize: 1_500_000).map(\.name).sorted()
        #expect(files == ["large.bin", "medium.bin"])
        #expect(tree.descendant("big/nested")?.children.first?.url.lastPathComponent == "large.bin")
    }

    @Test func unreadableDirectoriesAreCountedAsErrors() throws {
        let root = try makeFixture()
        let locked = root.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: locked.appending(path: "secret"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.cleanPath)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.cleanPath)
            try? FileManager.default.removeItem(at: root)
        }

        let progress = ScanProgress()
        let tree = try DiskScanner.buildTree(root: root, options: ScanOptions(), progress: progress)
        #expect(progress.snapshot.errors >= 1)
        #expect(tree.descendant("big") != nil)
        #expect(tree.descendant("locked") != nil)
    }

    @Test func removingANodeUpdatesAncestors() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = try DiskScanner.buildTree(root: root, options: ScanOptions(), progress: ScanProgress())
        let nested = try #require(tree.descendant("big/nested"))
        let large = try #require(nested.children.first)
        let before = tree.size
        nested.remove(large)
        #expect(tree.size == before - large.size)
        #expect(nested.children.isEmpty)
    }

    @Test func allocatedSizeMatchesTree() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = try DiskScanner.buildTree(root: root, options: ScanOptions(), progress: ScanProgress())
        #expect(DiskScanner.allocatedSize(of: root) == tree.size)
    }
}

@Suite struct CatalogTests {
    @Test func prettifiesNames() {
        #expect(CleanupCatalog.prettyRuntime("com.apple.CoreSimulator.SimRuntime.iOS-26-0") == "iOS 26.0")
        let url = URL(filePath: "/tmp/MyApp-ahsjdkfhqwueirytzxcvbnmasdf")
        #expect(CleanupCatalog.stripDerivedDataHash(url) == "MyApp")
        #expect(CleanupCatalog.stripDerivedDataHash(URL(filePath: "/tmp/ModuleCache.noindex")) == "ModuleCache.noindex")
    }

    @Test func classifiesFileKinds() {
        #expect(FileKindFilter.video.matches("clip.MOV"))
        #expect(FileKindFilter.installer.matches("Xcode.xip"))
        #expect(FileKindFilter.other.matches("model.safetensors"))
        #expect(!FileKindFilter.other.matches("photo.heic"))
    }
}
