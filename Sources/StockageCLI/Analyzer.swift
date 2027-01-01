import Foundation
import StockageCore

/// Runs the commands. Scans and cleanup searches are kept for a while, so that a
/// long-lived server answers follow-up questions at once.
actor Analyzer {
    /// Kept results older than this are computed again.
    static let lifetime: TimeInterval = 15 * 60

    /// An analysis that outlived the time a caller was ready to wait. It keeps running.
    struct StillRunning: LocalizedError {
        let progress: ScanProgress.Snapshot?
        var errorDescription: String? {
            let done = progress.map { " (\($0.files.formatted()) fichiers, \($0.bytes.bytes) jusqu'ici)" } ?? ""
            return "Analyse en cours\(done). Elle continue : refaites le même appel, sans refresh, pour obtenir le résultat."
        }
    }

    private struct Scan {
        let path: String
        let fileThreshold: Int64
        let fullDiskAccess: Bool
        let started = Date.now
        let progress = ScanProgress()
        let task: Task<FileNode, Error>

        init(path: String, options: ScanOptions, fullDiskAccess: Bool) {
            self.path = path
            self.fullDiskAccess = fullDiskAccess
            fileThreshold = options.fileThreshold
            let progress = progress
            task = Task.detached(priority: .userInitiated) {
                try DiskScanner.buildTree(root: URL(filePath: path), options: options, progress: progress)
            }
        }
    }

    private struct Search {
        let categories: Set<String>
        let fullDiskAccess: Bool
        let started = Date.now
        let task: Task<[String: DiscoverResult], Never>
    }

    private let home: URL
    /// How long a call may take before it throws StillRunning; nil waits for the end.
    private let patience: Duration?
    /// Asked at each call: results kept from before a change are not used.
    private let hasFullDiskAccess: @Sendable () -> Bool
    private var scans: [Scan] = []
    private var searches: [Search] = []

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, patience: Duration? = nil,
         hasFullDiskAccess: @escaping @Sendable () -> Bool = { Permissions.hasFullDiskAccess }) {
        self.home = home
        self.patience = patience
        self.hasFullDiskAccess = hasFullDiskAccess
    }

    /// `refresh` ignores kept results.
    func run(_ command: Command, limit: Int, refresh: Bool = false) async throws -> any Report {
        let access = hasFullDiskAccess()
        switch command {
        case .help, .mcp:
            throw UsageError(message: "Cette commande ne produit pas de résultat.")

        case .status:
            guard let volume = VolumeInfo.read() else { throw ScanFailure(message: "Impossible de lire l'état du disque.") }
            return StatusReport(volume, fullDiskAccess: access)

        case .scan(let path, let depth):
            let (node, coverage) = try await tree(path, minSize: nil, fullDiskAccess: access, refresh: refresh)
            return ScanReport(root: .init(node, depth: depth, limit: limit), coverage: coverage)

        case .large(let path, let minSize, let kind, let name):
            let (node, coverage) = try await tree(path, minSize: minSize, fullDiskAccess: access, refresh: refresh)
            return LargeFilesReport(tree: node, minSize: minSize, kind: kind, name: name, limit: limit, coverage: coverage)

        case .cleanupList(let category, let risk):
            let categories = CleanupCatalog.all.filter {
                (category == nil || $0.id == category) && (risk == nil || $0.risk == risk)
            }
            let (results, date) = try await search(categories, fullDiskAccess: access, refresh: refresh)
            return CleanupReport(categories: categories.compactMap { category in
                results[category.id].map { .init(category, $0, limit: limit) }
            }, fullDiskAccess: access, analyzedAt: date)
        }
    }

    // MARK: Folders

    private func tree(_ path: String, minSize: Int64?, fullDiskAccess: Bool,
                      refresh: Bool) async throws -> (FileNode, Coverage) {
        let url = URL(filePath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        let target = url.cleanPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDirectory) else {
            throw ScanFailure(message: "« \(path) » n'existe pas.")
        }
        // Only the large command gives a size: it lists the files of a folder.
        guard minSize == nil || isDirectory.boolValue else {
            throw ScanFailure(message: "« \(path) » est un fichier : indiquez un dossier.")
        }

        var options = ScanOptions(home: home, hasFullDiskAccess: fullDiskAccess)
        // One tree serves both commands, unless smaller files are wanted.
        if let minSize, minSize < options.fileThreshold { options.fileThreshold = minSize }
        let prefix = target == "/" ? "/" : target + "/"
        let skipped = options.excludedPaths.filter { $0.hasPrefix(prefix) }.sorted()

        func result(_ scan: Scan, _ node: FileNode) -> (FileNode, Coverage) {
            (node, Coverage(fullDiskAccess: fullDiskAccess, analyzedAt: scan.started, analyzedRoot: scan.path,
                            skippedPaths: skipped, unreadableItems: scan.progress.snapshot.errors))
        }

        scans.removeAll { -$0.started.timeIntervalSinceNow > Self.lifetime }
        if refresh { scans.removeAll { Self.contains($0.path, target) || Self.contains(target, $0.path) } }
        let usable = scans.filter {
            $0.fileThreshold == options.fileThreshold && $0.fullDiskAccess == fullDiskAccess && Self.covers($0.path, target)
        }
        for scan in usable.sorted(by: { $0.path.count > $1.path.count }) {
            // Absent when the bigger scan left this folder out, or when it is new.
            if let node = try await finish(scan).node(atPath: target) { return result(scan, node) }
        }
        let scan = Scan(path: target, options: options, fullDiskAccess: fullDiskAccess)
        scans.append(scan)
        return result(scan, try await finish(scan))
    }

    private func finish(_ scan: Scan) async throws -> FileNode {
        do {
            return try await wait(for: scan.task) { scan.progress.snapshot }
        } catch let error as StillRunning {
            throw error
        } catch {
            scans.removeAll { $0.progress === scan.progress }
            throw error
        }
    }

    static func contains(_ folder: String, _ path: String) -> Bool {
        folder == path || folder == "/" || path.hasPrefix(folder + "/")
    }

    /// True when a scan of `root` also measured `path`: same volume, since scans
    /// stay on one, and outside /System, partly left out of a scan of the root.
    static func covers(_ root: String, _ path: String) -> Bool {
        if root == path { return true }
        guard contains(root, path), !contains("/System", path) || contains("/System/Volumes/Data", root) else { return false }
        var a = stat(), b = stat()
        return lstat(root, &a) == 0 && lstat(path, &b) == 0 && a.st_dev == b.st_dev
    }

    // MARK: Cleanup

    private func search(_ categories: [CleanupCategory], fullDiskAccess: Bool,
                        refresh: Bool) async throws -> ([String: DiscoverResult], Date) {
        let wanted = Set(categories.map(\.id))
        searches.removeAll { -$0.started.timeIntervalSinceNow > Self.lifetime || refresh }
        if let search = searches.last(where: { $0.fullDiskAccess == fullDiskAccess && $0.categories.isSuperset(of: wanted) }) {
            return (try await wait(for: search.task), search.started)
        }
        let context = CleanupContext(home: home, hasFullDiskAccess: fullDiskAccess)
        let search = Search(categories: wanted, fullDiskAccess: fullDiskAccess, task: Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: (String, DiscoverResult).self) { group in
                for category in categories {
                    group.addTask { (category.id, category.discover(context)) }
                }
                return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
            }
        })
        searches.append(search)
        return (try await wait(for: search.task), search.started)
    }

    // MARK: Waiting

    private func wait<T: Sendable, E: Error>(for task: Task<T, E>,
                                             progress: @Sendable () -> ScanProgress.Snapshot? = { nil }) async throws -> T {
        guard let patience else { return try await task.value }
        // Both sides feed one stream: leaving early must not wait for, or cancel, the analysis.
        let (results, continuation) = AsyncStream<Result<T, Error>?>.makeStream()
        let work = Task { continuation.yield(await task.result.mapError { $0 }) }
        let timer = Task {
            try await Task.sleep(for: patience)
            continuation.yield(nil)
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        for await result in results {
            guard let result else { break }
            return try result.get()
        }
        throw StillRunning(progress: progress())
    }
}
