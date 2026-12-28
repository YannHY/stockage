import Foundation
import StockageCore

/// Results go to stdout, everything else to stderr.
/// Exit codes: 0 success, 1 failure, 64 wrong usage (EX_USAGE).
@main
struct StockageCommand {
    static func main() async {
        DiskScanner.disableDatalessMaterialization()
        do {
            let arguments = try Arguments.parse(Array(CommandLine.arguments.dropFirst()))
            guard let report = try await run(arguments) else {
                print(Arguments.help)
                return
            }
            print(arguments.json ? try json(report) : report.text)
        } catch let error as UsageError {
            fail("\(error.message)\nAide : stockage --help", code: EX_USAGE)
        } catch {
            fail(error.localizedDescription, code: 1)
        }
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data("stockage : \(message)\n".utf8))
        exit(code)
    }

    static func json(_ report: any Report) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(report), as: UTF8.self)
    }

    /// nil means: show the help.
    static func run(_ arguments: Arguments) async throws -> (any Report)? {
        let access = Permissions.hasFullDiskAccess
        switch arguments.command {
        case .help:
            return nil

        case .status:
            guard let volume = VolumeInfo.read() else { throw ScanFailure(message: "Impossible de lire l'état du disque.") }
            return StatusReport(volume, fullDiskAccess: access)

        case .scan(let path, let depth):
            let (tree, coverage) = try scan(path, fullDiskAccess: access)
            return ScanReport(root: .init(tree, depth: depth, limit: arguments.limit), coverage: coverage)

        case .large(let path, let minSize, let kind, let name):
            let (tree, coverage) = try scan(path, fileThreshold: minSize, fullDiskAccess: access)
            return LargeFilesReport(tree: tree, minSize: minSize, kind: kind, name: name, limit: arguments.limit,
                                    coverage: coverage)

        case .cleanupList(let category, let risk):
            let categories = CleanupCatalog.all.filter {
                (category == nil || $0.id == category) && (risk == nil || $0.risk == risk)
            }
            let context = CleanupContext(home: FileManager.default.homeDirectoryForCurrentUser, hasFullDiskAccess: access)
            let results = await discover(categories, context)
            return CleanupReport(categories: categories.compactMap { category in
                results[category.id].map { .init(category, $0, limit: arguments.limit) }
            }, fullDiskAccess: access)
        }
    }

    private static func scan(_ path: String, fileThreshold: Int64? = nil,
                             fullDiskAccess: Bool) throws -> (FileNode, Coverage) {
        let url = URL(filePath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.cleanPath) else {
            throw ScanFailure(message: "« \(path) » n'existe pas.")
        }
        var options = ScanOptions(home: FileManager.default.homeDirectoryForCurrentUser, hasFullDiskAccess: fullDiskAccess)
        if let fileThreshold { options.fileThreshold = fileThreshold }
        let prefix = url.cleanPath == "/" ? "/" : url.cleanPath + "/"
        let skipped = options.excludedPaths.filter { $0.hasPrefix(prefix) }.sorted()
        // The data volume also shows up as /Users, /Applications…: from the root it would count twice.
        if url.cleanPath == "/" { options.excludedPaths.insert("/System/Volumes/Data") }
        let progress = ScanProgress()
        let tree = try DiskScanner.buildTree(root: url, options: options, progress: progress)
        return (tree, Coverage(fullDiskAccess: fullDiskAccess, skippedPaths: skipped,
                               unreadableItems: progress.snapshot.errors))
    }

    private static func discover(_ categories: [CleanupCategory], _ context: CleanupContext) async -> [String: DiscoverResult] {
        await withTaskGroup(of: (String, DiscoverResult).self) { group in
            for category in categories {
                group.addTask { (category.id, category.discover(context)) }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }
}
