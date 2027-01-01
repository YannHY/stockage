import Foundation
import Synchronization

package struct ScanOptions: Sendable {
    /// Files at least this large get their own node; smaller ones are aggregated.
    package var fileThreshold: Int64 = 1_000_000
    /// Directories that are not entered (absolute paths, no trailing slash).
    package var excludedPaths: Set<String> = []

    package init() {}

    /// Without Full Disk Access, macOS asks for permission once per app
    /// container: skip them rather than flooding the user with prompts.
    package init(home: URL, hasFullDiskAccess: Bool) {
        guard !hasFullDiskAccess else { return }
        let library = home.appending(path: "Library")
        excludedPaths = [library.appending(path: "Containers").cleanPath,
                         library.appending(path: "Group Containers").cleanPath]
    }
}

/// Thread-safe progress shared between the scanning thread and the UI.
package final class ScanProgress: Sendable {
    package struct Snapshot: Sendable, Equatable {
        package var files = 0
        package var directories = 0
        package var bytes: Int64 = 0
        package var errors = 0
        package var currentPath = ""

        package init() {}
    }

    private let state = Mutex(Snapshot())
    private let cancelled = Atomic<Bool>(false)

    package init() {}

    package var snapshot: Snapshot { state.withLock { $0 } }
    package var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    package func cancel() { cancelled.store(true, ordering: .relaxed) }

    package func add(files: Int, directories: Int, bytes: Int64, errors: Int, currentPath: String) {
        state.withLock {
            $0.files += files
            $0.directories += directories
            $0.bytes += bytes
            $0.errors += errors
            if !currentPath.isEmpty { $0.currentPath = currentPath }
        }
    }
}

package struct ScanFailure: LocalizedError {
    package let message: String
    package var errorDescription: String? { message }

    package init(message: String) { self.message = message }
}

/// Walks the file system with fts(3): fast, does not follow symlinks, stays on
/// one volume, and counts allocated blocks (the real space used on disk).
package enum DiskScanner {
    private static let ftsOptions = FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR
    /// st_flags bit of iCloud / File Provider items whose content is not on this Mac.
    private static let datalessFlag: UInt32 = 0x4000_0000 // SF_DATALESS

    /// Listing an iCloud folder that is not downloaded makes macOS fetch it,
    /// which can block a scan for minutes. Turn that off for the whole app:
    /// such folders then fail fast instead, and take no local space anyway.
    package static func disableDatalessMaterialization() {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    /// The data volume is mounted in /System/Volumes/Data, and its folders also show up
    /// as /Users, /Applications… From the root it would count twice, and /System would
    /// seem to hold everything.
    static func isDuplicateDataVolume(_ path: String, scanRoot: String) -> Bool {
        path == "/System/Volumes/Data" && (scanRoot == "/" || scanRoot == "/System")
    }

    private static func isDataless(_ st: stat) -> Bool {
        st.st_flags & datalessFlag != 0
    }

    private final class DirectoryBuilder {
        let name: String
        let level: Int
        let modified: Date?
        var excluded = false
        var size: Int64
        var itemCount = 0
        var children: [FileNode] = []
        var smallSize: Int64 = 0
        var smallCount = 0

        init(name: String, level: Int, ownSize: Int64, modified: Date?) {
            self.name = name
            self.level = level
            self.size = ownSize
            self.modified = modified
        }

        func makeNode() -> FileNode {
            if smallCount > 0 {
                children.append(FileNode(name: "", kind: .others, size: smallSize, modified: nil, itemCount: smallCount))
            }
            children.sort { $0.size > $1.size }
            return FileNode(name: name, kind: .directory, size: size, modified: modified, itemCount: itemCount, children: children)
        }

        func add(_ node: FileNode) {
            children.append(node)
            size += node.size
            itemCount += node.itemCount
        }

        func addSmallFile(size fileSize: Int64) {
            smallSize += fileSize
            smallCount += 1
            size += fileSize
            itemCount += 1
        }
    }

    package static func buildTree(root: URL, options: ScanOptions, progress: ScanProgress) throws -> FileNode {
        let rootPath = root.cleanPath
        // The root may be a link, such as /tmp: follow that one only.
        return try withFTS(rootPath, options: ftsOptions | FTS_COMFOLLOW) { fts in
            var stack: [DirectoryBuilder] = []
            var result: FileNode?
            var seenInodes = Set<UInt64>()
            var pendingFiles = 0, pendingDirs = 0, pendingErrors = 0, pendingEntries = 0
            var pendingBytes: Int64 = 0
            var lastDirectory = ""

            func finalizeTop() {
                let builder = stack.removeLast()
                if builder.excluded { return }
                let node = builder.makeNode()
                if let parent = stack.last { parent.add(node) } else { result = node }
            }

            func flush() {
                progress.add(files: pendingFiles, directories: pendingDirs, bytes: pendingBytes,
                             errors: pendingErrors, currentPath: lastDirectory)
                pendingFiles = 0; pendingDirs = 0; pendingErrors = 0; pendingBytes = 0; pendingEntries = 0
            }

            while let entry = fts_read(fts) {
                if progress.isCancelled { throw CancellationError() }
                let e = entry.pointee
                let level = Int(e.fts_level)
                let info = Int32(e.fts_info)
                pendingEntries += 1

                switch info {
                case FTS_D:
                    // Any directory still open at this level or deeper is complete.
                    while let top = stack.last, top.level >= level { finalizeTop() }
                    let path = String(cString: e.fts_path)
                    let st = e.fts_statp.pointee
                    let name = level == 0 ? path : String(cString: e.fts_path + (Int(e.fts_pathlen) - Int(e.fts_namelen)))
                    let builder = DirectoryBuilder(name: name, level: level, ownSize: Int64(st.st_blocks) * 512,
                                                   modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
                    if level > 0 && (options.excludedPaths.contains(path) || isDuplicateDataVolume(path, scanRoot: rootPath)) {
                        builder.excluded = true
                        fts_set(fts, entry, FTS_SKIP)
                    } else if isDataless(st) {
                        fts_set(fts, entry, FTS_SKIP)
                    }
                    stack.append(builder)
                    pendingDirs += 1
                    lastDirectory = path

                case FTS_DP, FTS_DNR:
                    if info == FTS_DNR { pendingErrors += 1 }
                    while let top = stack.last, top.level > level { finalizeTop() }
                    if let top = stack.last, top.level == level { finalizeTop() }

                case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                    while let top = stack.last, top.level >= level { finalizeTop() }
                    let st = e.fts_statp.pointee
                    if st.st_nlink > 1 && !seenInodes.insert(st.st_ino).inserted { continue }
                    let size = Int64(st.st_blocks) * 512
                    let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                    let name = String(cString: e.fts_path + (Int(e.fts_pathlen) - Int(e.fts_namelen)))
                    guard let parent = stack.last else {
                        // The scan root itself is a file.
                        result = FileNode(name: String(cString: e.fts_path), kind: .file, size: size, modified: modified, itemCount: 1)
                        continue
                    }
                    if size >= options.fileThreshold {
                        parent.add(FileNode(name: name, kind: .file, size: size, modified: modified, itemCount: 1))
                    } else {
                        parent.addSmallFile(size: size)
                    }
                    pendingFiles += 1
                    pendingBytes += size

                case FTS_NS, FTS_ERR:
                    pendingErrors += 1

                default:
                    break // FTS_DC (cycle), FTS_DOT
                }

                if pendingEntries >= 4096 { flush() }
            }

            while !stack.isEmpty { finalizeTop() }
            flush()
            guard let result else { throw ScanFailure(message: "Impossible de lire « \(rootPath.abbreviatingHome) ».") }
            return result
        }
    }

    /// Space actually allocated on disk by a file or folder (like `du -s`), without
    /// the folders in `excludedPaths`. `url` itself is always measured.
    package static func allocatedSize(of url: URL, excludedPaths: Set<String> = [], cancel: ScanProgress? = nil) -> Int64 {
        let path = url.cleanPath
        return (try? withFTS(path) { fts in
            var total: Int64 = 0
            var seenInodes = Set<UInt64>()
            while let entry = fts_read(fts) {
                if cancel?.isCancelled == true { break }
                let e = entry.pointee
                switch Int32(e.fts_info) {
                case FTS_D, FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                    let st = e.fts_statp.pointee
                    if Int32(e.fts_info) == FTS_D {
                        // Paths are only built near the root, where the data volume is, or to compare them.
                        if e.fts_level <= 3 || !excludedPaths.isEmpty {
                            let current = String(cString: e.fts_path)
                            if isDuplicateDataVolume(current, scanRoot: path) || (e.fts_level > 0 && excludedPaths.contains(current)) {
                                fts_set(fts, entry, FTS_SKIP)
                                continue
                            }
                        }
                        if isDataless(st) { fts_set(fts, entry, FTS_SKIP) }
                    }
                    if Int32(e.fts_info) != FTS_D, st.st_nlink > 1, !seenInodes.insert(st.st_ino).inserted { continue }
                    total += Int64(st.st_blocks) * 512
                default:
                    break
                }
            }
            return total
        }) ?? 0
    }

    /// Finds directories matching `match` under the given roots without entering
    /// them (used to spot node_modules, .venv, .build…). Hidden folders, packages
    /// and ~/Library are skipped.
    package static func findDirectories(roots: [String], maxDepth: Int,
                                match: (_ name: String, _ path: String) -> Bool) -> [String] {
        var found: [String] = []
        let skippedNames: Set<String> = ["Library", ".git", ".Trash", "Applications"]
        let packageExtensions: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "xcarchive", "framework", "bundle"]
        for root in roots {
            _ = try? withFTS(root) { fts in
                while let entry = fts_read(fts) {
                    let e = entry.pointee
                    guard Int32(e.fts_info) == FTS_D else { continue }
                    let level = Int(e.fts_level)
                    if level == 0 { continue }
                    let path = String(cString: e.fts_path)
                    let name = String(cString: e.fts_path + (Int(e.fts_pathlen) - Int(e.fts_namelen)))
                    if match(name, path) {
                        found.append(path)
                        fts_set(fts, entry, FTS_SKIP)
                    } else if isDataless(e.fts_statp.pointee) || level >= maxDepth || name.hasPrefix(".") || skippedNames.contains(name)
                                || packageExtensions.contains((name as NSString).pathExtension.lowercased()) {
                        fts_set(fts, entry, FTS_SKIP)
                    }
                }
                return ()
            }
        }
        return found
    }

    private static func withFTS<T>(_ path: String, options: Int32 = ftsOptions, _ body: (UnsafeMutablePointer<FTS>) throws -> T) throws -> T {
        guard let cPath = strdup(path) else { throw ScanFailure(message: "Mémoire insuffisante.") }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        let opened = argv.withUnsafeMutableBufferPointer { buffer in
            fts_open(buffer.baseAddress, options, nil)
        }
        guard let fts = opened else { throw ScanFailure(message: "Impossible d'ouvrir « \(path.abbreviatingHome) ».") }
        defer { fts_close(fts) }
        return try body(fts)
    }
}
