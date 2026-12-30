import Foundation
import UniformTypeIdentifiers

/// Folder sizes at the end of a scan of the home folder, kept to show later what has grown.
/// Holds folder names and sizes only, never a file name.
package struct FolderSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let minFolderSize: Int64 = 50_000_000
    /// How far back a comparison ideally looks.
    static let idealAge = 30

    package let version: Int
    package let date: Date
    /// Without it, whole folders are skipped: only snapshots with the same access compare.
    package let hasFullDiskAccess: Bool
    package let totalSize: Int64
    /// Sizes by path relative to the home folder, such as "Library/Caches".
    package let folders: [String: Int64]

    package init(date: Date, hasFullDiskAccess: Bool, totalSize: Int64, folders: [String: Int64]) {
        version = Self.currentVersion
        self.date = date
        self.hasFullDiskAccess = hasFullDiskAccess
        self.totalSize = totalSize
        self.folders = folders
    }

    package init(tree: FileNode, date: Date, hasFullDiskAccess: Bool) {
        var folders: [String: Int64] = [:]
        var stack: [(node: FileNode, prefix: String)] = [(tree, "")]
        while let (node, prefix) = stack.popLast() {
            for child in node.children where child.isDirectory && child.size >= Self.minFolderSize {
                let path = prefix + child.name
                folders[path] = child.size
                if !Self.isPackage(child.name) { stack.append((child, path + "/")) }
            }
        }
        self.init(date: date, hasFullDiskAccess: hasFullDiskAccess, totalSize: tree.size, folders: folders)
    }

    /// Told from the name alone (.app, .photoslibrary…), without reading the disk.
    private static func isPackage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return false }
        return UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) ?? false
    }

    // MARK: Format

    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// nil when the data is damaged or comes from another version of the format.
    package static func decode(_ data: Data) -> FolderSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(FolderSnapshot.self, from: data), snapshot.version == currentVersion else { return nil }
        // Also keeps the comparison's arithmetic far from an overflow.
        let plausible: ClosedRange<Int64> = 0...1_000_000_000_000_000_000
        guard plausible.contains(snapshot.totalSize), snapshot.folders.values.allSatisfy(plausible.contains) else { return nil }
        return snapshot
    }

    // MARK: Choice

    /// The snapshot to compare with: from an earlier day, made with the same access
    /// to the disk, and the closest to 30 days ago.
    package func reference(among snapshots: [FolderSnapshot], calendar: Calendar = .current) -> FolderSnapshot? {
        let today = calendar.startOfDay(for: date)
        guard let ideal = calendar.date(byAdding: .day, value: -Self.idealAge, to: date) else { return nil }
        return snapshots
            .filter { $0.hasFullDiskAccess == hasFullDiskAccess && $0.date < today }
            .min { abs($0.date.timeIntervalSince(ideal)) < abs($1.date.timeIntervalSince(ideal)) }
    }
}

/// What has grown between two snapshots.
package struct FolderChanges: Equatable, Sendable {
    package struct Folder: Equatable, Sendable {
        /// Relative to the home folder; empty for the home folder itself.
        package let path: String
        /// The part of the growth that its own listed subfolders do not explain.
        package let growth: Int64
    }

    static let minGrowth: Int64 = 500_000_000
    static let maxFolders = 5

    package let since: Date
    /// Change of the whole home folder, up or down.
    package let totalChange: Int64
    /// Largest growth first.
    package let folders: [Folder]

    package init(from reference: FolderSnapshot, to current: FolderSnapshot) {
        // Deepest first, so that a growth is shown where it happened and not again in every
        // parent. Folders that barely changed count too: a drop may hide a growth inside them.
        let paths = current.folders.keys
            .map { (path: $0, depth: $0.count { $0 == "/" }) }
            .sorted { $0.depth > $1.depth }
            .map(\.path)
        var explained: [String: Int64] = [:]
        var grown: [Folder] = []

        func visit(_ path: String, growth: Int64) -> Int64 {
            let known = explained[path] ?? 0
            let own = growth - known
            guard own >= Self.minGrowth else { return known }
            grown.append(Folder(path: path, growth: own))
            return known + own
        }

        for path in paths {
            let growth = (current.folders[path] ?? 0) - (reference.folders[path] ?? 0)
            let parent = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
            explained[parent, default: 0] += visit(path, growth: growth)
        }
        since = reference.date
        totalChange = current.totalSize - reference.totalSize
        _ = visit("", growth: totalChange)
        folders = Array(grown.sorted { $0.growth != $1.growth ? $0.growth > $1.growth : $0.path < $1.path }.prefix(Self.maxFolders))
    }
}
