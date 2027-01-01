import Foundation

/// One node of the scanned tree. Directories keep every subdirectory; files are
/// kept individually only above a size threshold, smaller ones are folded into
/// a single "others" node per directory to keep memory low.
///
/// Built off the main thread, then only read or mutated on the main actor.
package final class FileNode: Identifiable, Hashable, @unchecked Sendable {
    package enum Kind: UInt8, Sendable {
        case directory
        case file
        case others
    }

    package let name: String
    package let kind: Kind
    package let modified: Date?
    package private(set) var size: Int64
    package private(set) var itemCount: Int
    package private(set) var children: [FileNode]
    package weak var parent: FileNode?

    package init(name: String, kind: Kind, size: Int64, modified: Date?, itemCount: Int, children: [FileNode] = []) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modified = modified
        self.itemCount = itemCount
        self.children = children
        for child in children { child.parent = self }
    }

    package static func == (lhs: FileNode, rhs: FileNode) -> Bool { lhs === rhs }
    package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    package var isDirectory: Bool { kind == .directory }
    /// False for the synthetic "others" node, which is not a real item on disk.
    package var isReal: Bool { kind != .others }

    package var url: URL {
        guard let parent else { return URL(filePath: name, directoryHint: .isDirectory) }
        if kind == .others { return parent.url }
        return parent.url.appending(path: name, directoryHint: kind == .directory ? .isDirectory : .notDirectory)
    }

    package var path: String { url.cleanPath }

    package var displayName: String {
        switch kind {
        case .others:
            return itemCount == 1 ? "1 petit fichier" : "\(itemCount.formatted()) petits fichiers"
        case .directory where parent == nil:
            return FileManager.default.displayName(atPath: name)
        default:
            return name
        }
    }

    package var modifiedOrDistant: Date { modified ?? .distantPast }

    /// Folder that holds this item, with the home folder shortened to "~".
    package var locationDescription: String {
        (parent?.path ?? path).abbreviatingHome
    }

    package var ancestors: [FileNode] {
        var chain: [FileNode] = []
        var current: FileNode? = self
        while let node = current {
            chain.append(node)
            current = node.parent
        }
        return chain.reversed()
    }

    package func isDescendant(of other: FileNode) -> Bool {
        var current = parent
        while let node = current {
            if node === other { return true }
            current = node.parent
        }
        return false
    }

    /// Finds a descendant by a relative path such as "Library/Caches".
    package func descendant(_ relativePath: String) -> FileNode? {
        var current: FileNode? = self
        for component in relativePath.split(separator: "/") {
            current = current?.children.first { $0.kind == .directory && $0.name == component }
        }
        return current
    }

    /// Finds the node for an absolute path below this root (folders, or files
    /// big enough to be tracked individually).
    package func node(atPath target: String) -> FileNode? {
        let rootPath = path
        if target == rootPath { return self }
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard target.hasPrefix(prefix) else { return nil }
        var components = target.dropFirst(prefix.count).split(separator: "/")
        guard let last = components.popLast() else { return self }
        var current: FileNode? = self
        for component in components {
            current = current?.children.first { $0.kind == .directory && $0.name == component }
        }
        return current?.children.first { $0.kind != .others && $0.name == last }
    }

    /// Every individually tracked file of at least `minSize` bytes.
    /// Children are sorted by size, so whole subtrees are skipped early.
    package func files(minSize: Int64) -> [FileNode] {
        var result: [FileNode] = []
        var stack: [FileNode] = [self]
        while let node = stack.popLast() {
            for child in node.children {
                if child.size < minSize { break }
                switch child.kind {
                case .file: result.append(child)
                case .directory: stack.append(child)
                case .others: break
                }
            }
        }
        return result
    }

    /// Removes a child (after it was deleted on disk) and updates sizes up the chain.
    /// Siblings are sorted again, because `files(minSize:)` relies on their order.
    package func remove(_ child: FileNode) {
        guard let index = children.firstIndex(where: { $0 === child }) else { return }
        children.remove(at: index)
        child.parent = nil
        var current: FileNode? = self
        while let node = current {
            node.size -= child.size
            node.itemCount -= child.itemCount
            // The node has its new size by now, so its parent can put it back in order.
            node.parent?.children.sort { $0.size > $1.size }
            current = node.parent
        }
    }
}

extension URL {
    /// Absolute path without percent-encoding and without a trailing slash.
    package var cleanPath: String {
        let raw = standardizedFileURL.path(percentEncoded: false)
        if raw.count > 1 && raw.hasSuffix("/") { return String(raw.dropLast()) }
        return raw
    }
}

extension String {
    package var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}

extension Int64 {
    /// "12,3 Go" — decimal units, like the Finder.
    package var bytes: String { formatted(.byteCount(style: .file)) }
}
