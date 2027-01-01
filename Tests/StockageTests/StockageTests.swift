import Foundation
import Testing
@testable import Stockage
@testable import StockageCLI
@testable import StockageCore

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

    @Test func followsALinkGivenAsRoot() throws {
        let root = try makeFixture()
        let link = root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        defer { for url in [link, root] { try? FileManager.default.removeItem(at: url) } }
        let tree = try DiskScanner.buildTree(root: link, options: ScanOptions(), progress: ScanProgress())
        #expect(tree.descendant("big") != nil)
    }

    @Test func dataVolumeIsCountedOnceFromTheRoot() {
        let data = "/System/Volumes/Data"
        #expect(DiskScanner.isDuplicateDataVolume(data, scanRoot: "/"))
        #expect(DiskScanner.isDuplicateDataVolume(data, scanRoot: "/System"))
        #expect(!DiskScanner.isDuplicateDataVolume(data, scanRoot: "/System/Volumes"))
        #expect(!DiskScanner.isDuplicateDataVolume(data, scanRoot: data))
        #expect(!DiskScanner.isDuplicateDataVolume("/System/Volumes/Preboot", scanRoot: "/"))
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

struct CleanupDiscoveryTests {
    /// Deleting a simulator permanently erases its installed apps and their data.
    @Test func simulatorsAreNeverLabelledSafe() throws {
        let category = try #require(CleanupCatalog.all.first { $0.id == "simulators" })
        #expect(category.risk == .review)
        #expect(category.action.isAlwaysPermanent)
    }

    @Test func parsesCommandSizes() {
        #expect(SizeText.bytes(in: "==> This operation would free approximately 634.2MB of disk space.",
                               after: "would free approximately", base: 1024) == Int64(634.2 * 1024 * 1024))
        #expect(SizeText.bytes(in: "Total reclaimed space: 1.5GB", after: "reclaimed space:", base: 1000) == 1_500_000_000)
        #expect(SizeText.parse("12kB (3%)", base: 1000) == 12_000)
        #expect(SizeText.parse("0B", base: 1000) == 0)
        #expect(SizeText.bytes(in: "nothing to do", after: "reclaimed space:", base: 1000) == nil)
    }

    @Test func keepsCurrentAndNewestToolVersions() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "stockage-tools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let versions = home.appending(path: ".local/share/claude/versions")
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        for name in ["2.1.9", "2.1.10", "2.1.12", "2.1.100"] {
            try Data(repeating: 1, count: 10_000).write(to: versions.appending(path: name))
        }
        let bin = home.appending(path: ".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: bin.appending(path: "claude"),
                                                   withDestinationURL: versions.appending(path: "2.1.12"))
        let result = CleanupCatalog.oldToolVersions(CleanupContext(home: home, hasFullDiskAccess: false))
        guard case .items(let items) = result else { Issue.record("unavailable"); return }
        #expect(Set(items.map(\.name)) == ["Claude Code 2.1.9", "Claude Code 2.1.10"])
    }

    @Test func listsAnOldIncompleteDownloadOnlyOnce() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "stockage-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let downloads = home.appending(path: "Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["film.mp4.crdownload", "archive.zip.PART", "rapport.pdf", "app.dmg"] {
            try Data(repeating: 1, count: 10_000).write(to: downloads.appending(path: name))
        }
        let context = CleanupContext(home: home, hasFullDiskAccess: false)
        // macOS sets the date a file was added itself: move the reference date instead.
        let later = Date.now.addingTimeInterval(100 * 24 * 3600)
        guard case .items(let old) = CleanupCatalog.oldDownloads(context, now: later),
              case .items(let incomplete) = CleanupCatalog.incompleteDownloads(context) else {
            Issue.record("unavailable"); return
        }
        #expect(old.map(\.name) == ["rapport.pdf"])
        #expect(Set(incomplete.map(\.name)) == ["film.mp4.crdownload", "archive.zip.PART"])
    }

    /// "Code" and "code" are both looked into: one folder on most disks.
    @Test func listsProjectDependenciesOnlyOnce() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "stockage-projets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let modules = home.appending(path: "Code/Exemple/node_modules")
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2_000_000).write(to: modules.appending(path: "a.bin"))
        let result = CleanupCatalog.projectDependencies(CleanupContext(home: home, hasFullDiskAccess: false))
        guard case .items(let items) = result else { Issue.record("unavailable"); return }
        #expect(items.map(\.name) == ["Exemple / node_modules"])
    }

    @Test func removesEveryRemovalURLOfAnItem() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "stockage-remove-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let keep = dir.appending(path: "Caches")
        let a = keep.appending(path: "a"), b = keep.appending(path: "b")
        for url in [a, b] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let item = CleanupItem(id: "x", name: "x", url: keep, size: 1, preselected: true, removalURLs: [a, b])
        let report = CleanupExecutor.run(.removeItems, items: [item], permanently: true)
        #expect(report.cleanedIDs == ["x"])
        #expect(FileManager.default.fileExists(atPath: keep.path))
        #expect(!FileManager.default.fileExists(atPath: a.path) && !FileManager.default.fileExists(atPath: b.path))
    }
}

@Suite struct RunningAppsTests {
    private func running(_ names: String...) -> RunningApps {
        RunningApps(bundleIDs: [], keys: RunningApps.keys(for: names))
    }

    @Test func shortNamesMatchOnlyAsAWhole() {
        #expect(running("Arc").matches(folder: "Arc"))
        #expect(running("Arc").matches(folder: "arc"))
        #expect(!running("Arc").matches(folder: "Archives"))
        #expect(!running("Archives").matches(folder: "Arc"))
    }

    @Test func longerNamesMatchByPrefix() {
        #expect(running("T3 Code").matches(folder: "t3code-v2"))
        #expect(running("Google Chrome").matches(folder: "Google"))
        #expect(!running("Google Chrome").matches(folder: "Obsidian"))
    }

    @Test func emptyNamesMatchNothing() {
        #expect(RunningApps.keys(for: ["", "—"]).isEmpty)
        #expect(!running("", "Arc").matches(folder: "—"))
        #expect(!running("", "Arc").matches(folder: "Obsidian"))
    }
}

@Suite struct CommandLineTests {
    @Test func parsesCommands() throws {
        #expect(try Arguments.parse([]).command == .help)
        #expect(try Arguments.parse(["scan", "--help"]).command == .help)
        #expect(try Arguments.parse(["scan"]) == Arguments(command: .scan(path: "~", depth: 1)))
        #expect(try Arguments.parse(["scan", "/tmp", "--depth=3", "--json", "--limit", "5"])
            == Arguments(command: .scan(path: "/tmp", depth: 3), json: true, limit: 5))
        #expect(try Arguments.parse(["large", "--min", "1,5G", "--type", "video", "--name", "clip"]).command
            == .large(path: "~", minSize: 1_500_000_000, kind: .video, name: "clip"))
        #expect(try Arguments.parse(["large", "--name="]) == Arguments.parse(["large"]))
        #expect(try Arguments.parse(["large", "--name", ""]) == Arguments.parse(["large"]))
        #expect(try Arguments.parse(["cleanup", "list", "--risk", "safe"]).command == .cleanupList(category: nil, risk: .safe))
        #expect(try Arguments.parse(["scan", "--", "-odd"]).command == .scan(path: "-odd", depth: 1))
    }

    /// `cleanup run` must stay unknown: this tool is read-only.
    @Test(arguments: [
        ["--json"], ["cleanup"], ["cleanup", "run"], ["trash", "/tmp"], ["scan", "a", "b"], ["scan", "--min", "1G"],
        ["scan", "--depth", "0"], ["scan", "--depth"], ["large", "--min", "--json"], ["large", "--min", "beaucoup"],
        ["large", "--type", "pdf"], ["cleanup", "list", "--category", "inconnue"], ["status", "--limit", "x"],
    ])
    func rejectsWrongUsage(_ raw: [String]) {
        #expect(throws: UsageError.self) { try Arguments.parse(raw) }
    }

    @Test func barsKeepTheirWidthAndProportions() {
        #expect(bar(100, of: 100, width: 4) == "████")
        #expect(bar(50, of: 100, width: 4) == "██  ")
        #expect(bar(60, of: 100, width: 4) == "██▍ ")
        #expect(bar(0, of: 100, width: 4) == "    ")
        #expect(bar(5, of: 0, width: 4) == "    ")
        #expect(bar(200, of: 100, width: 4) == "████")
    }

    @Test func scanReportCountsWhatItLeavesOut() throws {
        func file(_ name: String, _ size: Int64) -> FileNode {
            FileNode(name: name, kind: .file, size: size, modified: nil, itemCount: 1)
        }
        let folder = FileNode(name: "sub", kind: .directory, size: 60, modified: nil, itemCount: 1, children: [file("c", 60)])
        let tree = FileNode(name: "/racine", kind: .directory, size: 100, modified: nil, itemCount: 3,
                            children: [folder, file("a", 30), file("b", 10)])
        let entry = ScanReport.Entry(tree, depth: 1, limit: 1)
        #expect(entry.children?.map(\.path) == ["/racine/sub"])
        #expect(entry.children?.first?.children == nil)
        #expect(entry.omittedCount == 2 && entry.omittedSize == 40)
        // The largest line fills its bar; the others, and what is left out, follow the same scale.
        #expect(entry.lines().map { $0.count { $0 == "█" } } == [0, 20, 13])

        let large = LargeFilesReport(tree: tree, minSize: 20, kind: .all, name: nil, limit: 1, coverage: Coverage(fullDiskAccess: true))
        #expect(large.count == 2 && large.totalSize == 90)
        #expect(large.files.map(\.path) == ["/racine/sub/c"])
    }

    @Test func cleanupReportSeparatesPreselectedItems() throws {
        let category = try #require(CleanupCatalog.all.first { $0.id == "simulators" })
        let items = [CleanupItem(id: "a", name: "A", size: 10, preselected: true),
                     CleanupItem(id: "b", name: "B", size: nil, preselected: false),
                     CleanupItem(id: "c", name: "C", size: 5, preselected: false)]
        let report = CleanupReport.Category(category, .items(items), limit: 2)
        #expect(report.risk == "review" && report.permanent)
        #expect(report.totalSize == 15 && report.preselectedSize == 10)
        #expect(report.items.count == 2 && report.omittedCount == 1 && report.omittedSize == 5)
        #expect(CleanupReport.Category(category, .unavailable("non"), limit: 2).unavailable == "non")
    }
}
