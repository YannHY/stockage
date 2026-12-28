import Foundation
import StockageCore

/// What each command prints: encoded as is with --json, or as `text`.
/// The JSON keys are an interface for scripts and agents: add keys, never rename them.
/// A value that is not known is absent.
protocol Report: Encodable, Sendable {
    var text: String { get }
}

private func row(_ size: Int64?, _ label: String) -> String {
    let text = size.map(\.bytes) ?? "—"
    return String(repeating: " ", count: max(0, 10 - text.count)) + text + "  " + label
}

private func omitted(_ count: Int, _ size: Int64, margin: String = "") -> String {
    row(size, margin + "… \(count) de plus (--limit pour les voir)")
}

/// `size` drawn against `largest`, to the eighth of a character, padded so that what follows lines up.
func bar(_ size: Int64, of largest: Int64, width: Int = 20) -> String {
    let share = largest > 0 ? min(1, max(0, Double(size) / Double(largest))) : 0
    let eighths = Int((share * Double(width * 8)).rounded())
    let partial = ["", "▏", "▎", "▍", "▌", "▋", "▊", "▉"][eighths % 8]
    let filled = String(repeating: "█", count: eighths / 8) + partial
    return filled + String(repeating: " ", count: width - filled.count)
}

/// How much of the disk the command could really see.
struct Coverage: Encodable {
    let fullDiskAccess: Bool
    /// When and from which folder the sizes were measured: an earlier scan may be reused.
    var analyzedAt = Date.now
    var analyzedRoot = ""
    /// Folders left out on purpose because Full Disk Access is missing.
    var skippedPaths: [String] = []
    /// In the whole of `analyzedRoot`.
    var unreadableItems = 0

    var note: String? {
        var parts: [String] = []
        if !skippedPaths.isEmpty {
            parts.append("Sans l'accès complet au disque, non comptés : "
                + skippedPaths.map(\.abbreviatingHome).joined(separator: ", ") + ".")
        }
        if unreadableItems > 0 { parts.append("Éléments illisibles : \(unreadableItems).") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

struct StatusReport: Report {
    let volume: String
    let total: Int64
    let used: Int64
    let purgeable: Int64
    let free: Int64
    /// Free space once macOS drops purgeable data: what the Finder calls available.
    let available: Int64
    let fullDiskAccess: Bool

    init(_ info: VolumeInfo, fullDiskAccess: Bool) {
        volume = info.name
        total = info.total
        used = info.used
        purgeable = info.purgeable
        free = info.available
        available = info.availableForImportantUsage
        self.fullDiskAccess = fullDiskAccess
    }

    var text: String {
        [
            "\(volume) — \(total.bytes)",
            row(used, "utilisés"),
            row(available, "disponibles (comme dans le Finder)"),
            "            dont \(free.bytes) déjà vides",
            "            et \(purgeable.bytes) que macOS libère au besoin",
            "Accès complet au disque : \(fullDiskAccess ? "oui" : "non")",
        ].joined(separator: "\n")
    }
}

struct ScanReport: Report {
    struct Entry: Encodable {
        let path: String
        /// "directory", "file", or "smallFiles": the files under 1 MB of `path`, together.
        let kind: String
        let size: Int64
        let items: Int
        let modified: Date?
        var children: [Entry]?
        var omittedCount = 0
        var omittedSize: Int64 = 0

        init(_ node: FileNode, depth: Int, limit: Int) {
            path = node.path
            kind = switch node.kind {
            case .directory: "directory"
            case .file: "file"
            case .others: "smallFiles"
            }
            size = node.size
            items = node.itemCount
            modified = node.modified
            guard node.isDirectory, depth > 0 else { return }
            children = node.children.prefix(limit).map { Entry($0, depth: depth - 1, limit: limit) }
            let rest = node.children.dropFirst(limit)
            omittedCount = rest.count
            omittedSize = rest.reduce(0) { $0 + $1.size }
        }

        /// Bars share one scale, the largest line under the root, so any two can be compared.
        /// The root has none: it is the whole.
        func lines(indent: Int = 0, largest: Int64? = nil) -> [String] {
            let largest = largest ?? max(children?.map(\.size).max() ?? 0, omittedSize)
            func column(_ size: Int64) -> String { largest > 0 ? bar(size, of: largest) + "  " : "" }
            let label = switch kind {
            case "smallFiles": "\(items) petit\(items > 1 ? "s" : "") fichier\(items > 1 ? "s" : "")"
            case "directory" where indent > 0: (path as NSString).lastPathComponent + "/"
            case "directory": path.abbreviatingHome
            default: (path as NSString).lastPathComponent
            }
            let margin = String(repeating: "  ", count: indent)
            var result = [row(size, column(indent > 0 ? size : 0) + margin + label)]
            for child in children ?? [] { result += child.lines(indent: indent + 1, largest: largest) }
            if omittedCount > 0 {
                result.append(omitted(omittedCount, omittedSize, margin: column(omittedSize) + margin + "  "))
            }
            return result
        }
    }

    let root: Entry
    let coverage: Coverage

    var text: String { (root.lines() + [coverage.note.map { "\n" + $0 }].compactMap { $0 }).joined(separator: "\n") }
}

struct LargeFilesReport: Report {
    struct File: Encodable {
        let path: String
        let size: Int64
        let modified: Date?
    }

    let root: String
    let minSize: Int64
    let count: Int
    let totalSize: Int64
    let files: [File]
    let coverage: Coverage

    init(tree: FileNode, minSize: Int64, kind: FileKindFilter, name: String?, limit: Int, coverage: Coverage) {
        let matches = tree.files(minSize: minSize)
            .filter { kind.matches($0.name) && (name.map($0.name.localizedCaseInsensitiveContains) ?? true) }
            .sorted { $0.size > $1.size }
        root = tree.path
        self.minSize = minSize
        count = matches.count
        totalSize = matches.reduce(0) { $0 + $1.size }
        files = matches.prefix(limit).map { File(path: $0.path, size: $0.size, modified: $0.modified) }
        self.coverage = coverage
    }

    var text: String {
        var lines = ["\(root.abbreviatingHome) — \(count) fichier\(count > 1 ? "s" : "") d'au moins \(minSize.bytes), \(totalSize.bytes)"]
        lines += files.map { row($0.size, $0.path.abbreviatingHome) }
        if count > files.count {
            lines.append(omitted(count - files.count, totalSize - files.reduce(0) { $0 + $1.size }))
        }
        if let note = coverage.note { lines.append("\n" + note) }
        return lines.joined(separator: "\n")
    }
}

struct CleanupReport: Report {
    struct Item: Encodable {
        let id: String
        let name: String
        let detail: String?
        let path: String?
        /// Absent when macOS or the tool does not tell.
        let size: Int64?
        let date: Date?
        /// Ticked by default in the app: safe, and its app is not running.
        let preselected: Bool
    }

    struct Category: Encodable {
        let id: String
        let title: String
        let explanation: String
        /// "safe" or "review".
        let risk: String
        /// True when cleaning deletes at once instead of using the Trash.
        let permanent: Bool
        /// Why the category could not be analyzed.
        let unavailable: String?
        let totalSize: Int64
        let preselectedSize: Int64
        let items: [Item]
        let omittedCount: Int
        let omittedSize: Int64

        init(_ category: CleanupCategory, _ result: DiscoverResult, limit: Int) {
            var found: [CleanupItem] = []
            var reason: String?
            switch result {
            case .items(let items): found = items
            case .unavailable(let text): reason = text
            }
            func sum(_ items: some Sequence<CleanupItem>) -> Int64 { items.reduce(0) { $0 + ($1.size ?? 0) } }
            id = category.id
            title = category.title
            explanation = category.explanation
            risk = category.risk == .safe ? "safe" : "review"
            permanent = category.action.isAlwaysPermanent
            unavailable = reason
            totalSize = sum(found)
            preselectedSize = sum(found.filter(\.preselected))
            items = found.prefix(limit).map {
                Item(id: $0.id, name: $0.name, detail: $0.detail, path: $0.url?.cleanPath, size: $0.size,
                     date: $0.date, preselected: $0.preselected)
            }
            omittedCount = found.count - items.count
            omittedSize = sum(found.dropFirst(limit))
        }
    }

    let totalSize: Int64
    let preselectedSize: Int64
    let categories: [Category]
    let fullDiskAccess: Bool
    let analyzedAt: Date

    init(categories: [Category], fullDiskAccess: Bool, analyzedAt: Date) {
        totalSize = categories.reduce(0) { $0 + $1.totalSize }
        preselectedSize = categories.reduce(0) { $0 + $1.preselectedSize }
        self.categories = categories
        self.analyzedAt = analyzedAt
        self.fullDiskAccess = fullDiskAccess
    }

    var text: String {
        var lines: [String] = []
        for category in categories where !category.items.isEmpty || category.unavailable != nil {
            let risk = (category.risk == "safe" ? CleanupRisk.safe : .review).label
            lines.append("\(category.title) [\(category.id)] — \(risk)")
            if let reason = category.unavailable { lines.append("  " + reason) }
            for item in category.items {
                lines.append(row(item.size, (item.preselected ? "✓ " : "  ") + item.name + (item.detail.map { " — \($0)" } ?? "")))
            }
            if category.omittedCount > 0 { lines.append(omitted(category.omittedCount, category.omittedSize)) }
            lines.append("")
        }
        lines.append("Total : \(totalSize.bytes), dont \(preselectedSize.bytes) cochés d'office dans l'app (✓).")
        return lines.joined(separator: "\n")
    }
}
