import Foundation
import Observation
import StockageCore

struct ExplorerItem: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    /// nil while a folder is still being measured.
    var size: Int64?
    let modified: Date?

    var id: URL { url }
    var canEnter: Bool { isDirectory && !isPackage }
}

/// Browses any folder instantly: the listing shows up at once, then folder
/// sizes arrive one by one (from the home scan when it already knows them,
/// otherwise measured on the fly, four at a time).
@MainActor
@Observable
final class ExplorerModel {
    private(set) var url: URL
    private(set) var items: [ExplorerItem] = []
    private(set) var isListing = false
    private(set) var pending = 0
    private(set) var error: String?
    private(set) var backStack: [URL] = []
    private(set) var forwardStack: [URL] = []
    var selection = Set<URL>()
    var search = ""

    /// Sizes already known from a full scan, by absolute path.
    @ObservationIgnored var knownSize: ((String) -> Int64?)?
    /// Folders left out of the sizes, as in the full scan: see ScanOptions.
    @ObservationIgnored var excludedPaths: () -> Set<String> = { [] }
    @ObservationIgnored private var cache: [String: Int64] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var token: ScanProgress?

    init(url: URL) {
        self.url = url
    }

    var title: String {
        url.cleanPath == "/" ? (VolumeInfo.read()?.name ?? "Macintosh HD") : FileManager.default.displayName(atPath: url.cleanPath)
    }

    var isMeasuring: Bool { isListing || pending > 0 }
    var totalSize: Int64 { items.reduce(Int64(0)) { $0 + ($1.size ?? 0) } }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }
    var parentURL: URL? { url.cleanPath == "/" ? nil : url.deletingLastPathComponent() }

    /// Largest first; folders still being measured at the end.
    var sortedItems: [ExplorerItem] {
        items.sorted { a, b in
            switch (a.size, b.size) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    var visibleItems: [ExplorerItem] {
        let sorted = sortedItems
        guard !search.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    // MARK: Navigation

    func start() {
        if items.isEmpty && !isListing { load() }
    }

    func go(to newURL: URL) {
        guard newURL.cleanPath != url.cleanPath else {
            start()
            return
        }
        backStack.append(url)
        forwardStack = []
        url = newURL
        search = ""
        load()
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(url)
        url = previous
        load()
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(url)
        url = next
        load()
    }

    func goUp() {
        if let parentURL { go(to: parentURL) }
    }

    /// Measures the current folder again, ignoring every cached size below it.
    func reload() {
        let path = url.cleanPath
        let prefix = path == "/" ? "/" : path + "/"
        cache = cache.filter { $0.key != path && !$0.key.hasPrefix(prefix) }
        load(useKnownSizes: false)
    }

    /// Called when a full scan finishes: its sizes replace the ones measured before.
    func scanDidFinish() {
        cache = cache.filter { knownSize?($0.key) == nil }
        if items.contains(where: { $0.isDirectory && $0.size == nil }) {
            load()
        } else {
            // In place, to keep the selection.
            for index in items.indices where items[index].isDirectory {
                if let size = knownSize?(items[index].url.cleanPath) { items[index].size = size }
            }
        }
    }

    /// Called after a cleanup, which may have removed files anywhere.
    func cleanupDidFinish() {
        cache = [:]
        load()
    }

    /// Called after items were moved to the Trash, wherever they were.
    func didRemove(_ urls: [URL]) {
        let removed = urls.map(\.cleanPath)
        func related(_ key: String) -> Bool {
            removed.contains { path in
                key == path || key.hasPrefix(path + "/") || path.hasPrefix(key == "/" ? "/" : key + "/")
            }
        }
        cache = cache.filter { !related($0.key) }
        let removedSet = Set(removed)
        items.removeAll { removedSet.contains($0.url.cleanPath) }
        selection = selection.filter { !removedSet.contains($0.cleanPath) }
        // A listed folder that contained a removed item must be measured again.
        if items.contains(where: { item in removed.contains { $0.hasPrefix(item.url.cleanPath + "/") } }) {
            load(useKnownSizes: false)
        }
    }

    // MARK: Loading

    private func load(useKnownSizes: Bool = true) {
        task?.cancel()
        token?.cancel()
        let target = url
        let token = ScanProgress()
        self.token = token
        let excluded = excludedPaths()
        items = []
        selection = []
        error = nil
        pending = 0
        isListing = true

        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.list(target) }.value
            guard let self, !Task.isCancelled else { return }
            self.isListing = false
            var entries: [ExplorerItem]
            switch result {
            case .failure(let error):
                self.error = error.localizedDescription
                return
            case .success(let list):
                entries = list
            }
            for index in entries.indices where entries[index].isDirectory {
                let path = entries[index].url.cleanPath
                entries[index].size = self.cache[path] ?? (useKnownSizes ? self.knownSize?(path) : nil)
            }
            self.items = entries

            let queue = entries.filter { $0.isDirectory && $0.size == nil }.map(\.url)
            self.pending = queue.count
            await withTaskGroup(of: (URL, Int64).self) { group in
                var iterator = queue.makeIterator()
                for _ in 0..<4 {
                    guard let next = iterator.next() else { break }
                    group.addTask { (next, await Self.measure(next, excluded, token)) }
                }
                for await (measured, size) in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    self.cache[measured.cleanPath] = size
                    if let index = self.items.firstIndex(where: { $0.url == measured }) {
                        self.items[index].size = size
                    }
                    self.pending -= 1
                    if let next = iterator.next() {
                        group.addTask { (next, await Self.measure(next, excluded, token)) }
                    }
                }
            }
            if !Task.isCancelled && self.pending == 0 {
                self.cache[target.cleanPath] = self.totalSize
            }
        }
    }

    nonisolated private static func measure(_ url: URL, _ excluded: Set<String>, _ token: ScanProgress) async -> Int64 {
        await Task.detached(priority: .utility) {
            DiskScanner.allocatedSize(of: url, excludedPaths: excluded, cancel: token)
        }.value
    }

    nonisolated private static func list(_ url: URL) -> Result<[ExplorerItem], Error> {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                      .fileAllocatedSizeKey, .contentModificationDateKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)
            return .success(urls.map { child in
                let values = try? child.resourceValues(forKeys: Set(keys))
                let isLink = values?.isSymbolicLink ?? false
                let isDirectory = !isLink && (values?.isDirectory ?? false)
                let fileSize = Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
                return ExplorerItem(url: child, name: child.lastPathComponent, isDirectory: isDirectory,
                                    isPackage: values?.isPackage ?? false, size: isDirectory ? nil : fileSize,
                                    modified: values?.contentModificationDate)
            })
        } catch {
            return .failure(error)
        }
    }
}
