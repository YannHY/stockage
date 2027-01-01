import AppKit
import Observation
import StockageCore
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview, explorer, largeFiles, cleanup
    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "Vue d'ensemble"
        case .explorer: "Explorer"
        case .largeFiles: "Gros fichiers"
        case .cleanup: "Nettoyage"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "chart.pie"
        case .explorer: "square.split.2x2"
        case .largeFiles: "doc.text.magnifyingglass"
        case .cleanup: "sparkles"
        }
    }
}

enum SidebarSelection: Hashable {
    case section(SidebarItem)
    case place(URL)
}

struct SidebarPlace: Identifiable {
    let url: URL
    let title: String
    let symbol: String
    var id: URL { url }
}

struct VolumeEntry: Identifiable {
    let url: URL
    let name: String
    let available: Int64?
    let isInternal: Bool
    var id: URL { url }
}

struct CategoryEntry: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let color: Color
    /// nil until measured.
    let size: Int64?
    let url: URL?
}

struct FolderEntry: Identifiable {
    let url: URL
    let name: String
    let location: String
    let size: Int64
    var id: URL { url }
}

/// What the overview can say about the folders since an earlier scan.
enum FolderHistory {
    case nothingToCompare
    case changes(FolderChanges)
}

struct DeletionRequest {
    let urls: [URL]
    let size: Int64?

    var title: String {
        if urls.count == 1, let url = urls.first {
            return "Mettre « \(FileManager.default.displayName(atPath: url.cleanPath)) » à la corbeille ?"
        }
        return "Mettre \(urls.count) éléments à la corbeille ?"
    }

    var message: String {
        let prefix = size.map { "\($0.bytes). " } ?? ""
        return prefix + "L'espace revient quand vous videz la corbeille."
    }
}

struct UserMessage: Identifiable {
    let id = UUID()
    let title: String
    let body: String
}

struct ScanSummary {
    let date: Date
    let duration: TimeInterval
    let files: Int
    let errors: Int
}

@MainActor
@Observable
final class AppModel {
    enum ScanState: Equatable {
        case idle, scanning, done
        case failed(String)
    }

    let home = FileManager.default.homeDirectoryForCurrentUser
    let cleanup = CleanupModel()
    let updates = UpdateChecker()
    let explorer: ExplorerModel

    var section: SidebarItem = .overview
    /// True when the user picked the Explorer row itself: the sidebar then keeps
    /// it highlighted instead of jumping to the folder the explorer happens to show.
    private var explorerRowPicked = false
    var volume: VolumeInfo? = VolumeInfo.read()
    var volumes: [VolumeEntry] = []
    var hasFullDiskAccess = Permissions.hasFullDiskAccess

    var scanState: ScanState = .idle
    var progress = ScanProgress.Snapshot()
    var lastScan: ScanSummary?
    /// Full scan of the home folder: feeds the overview, large files and known sizes.
    var tree: FileNode?
    /// Bumped whenever the tree is mutated in place, so views refresh.
    var revision = 0
    /// True after a cleanup touched files that the current tree still shows.
    var treeIsStale = false
    var applicationsSize: Int64?
    /// Simulator runtime disk images, stored outside the home folder.
    var simulatorRuntimesSize: Int64?

    /// nil until the current tree has been compared with an earlier snapshot.
    var history: FolderHistory?
    var isConfirmingSnapshotErasure = false

    var pendingDeletion: DeletionRequest?
    var message: UserMessage?

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private let snapshots = SnapshotStore()
    /// The snapshot `history` compares the tree with.
    @ObservationIgnored private var reference: FolderSnapshot?
    /// Counts erasures, so that a snapshot read just before one is not shown after it.
    @ObservationIgnored private var erasures = 0

    init() {
        explorer = ExplorerModel(url: home)
        explorer.knownSize = { [weak self] path in self?.knownSize(atPath: path) }
        explorer.excludedPaths = { [weak self] in
            guard let self else { return [] }
            return ScanOptions(home: self.home, hasFullDiskAccess: self.hasFullDiskAccess).excludedPaths
        }
    }

    var isScanning: Bool { scanState == .scanning }
    var treeIsHome: Bool { tree?.path == home.cleanPath }

    var places: [SidebarPlace] {
        [
            SidebarPlace(url: home, title: "Départ", symbol: "house"),
            SidebarPlace(url: URL(filePath: "/Applications", directoryHint: .isDirectory), title: "Applications", symbol: "square.grid.2x2"),
            SidebarPlace(url: home.appending(path: "Desktop", directoryHint: .isDirectory), title: "Bureau", symbol: "menubar.dock.rectangle"),
            SidebarPlace(url: home.appending(path: "Documents", directoryHint: .isDirectory), title: "Documents", symbol: "doc"),
            SidebarPlace(url: home.appending(path: "Downloads", directoryHint: .isDirectory), title: "Téléchargements", symbol: "arrow.down.circle"),
            SidebarPlace(url: home.appending(path: "Library", directoryHint: .isDirectory), title: "Bibliothèque", symbol: "books.vertical"),
        ]
    }

    /// The sidebar highlights a folder or volume while the explorer shows it.
    var sidebarSelection: SidebarSelection? {
        get {
            if section == .explorer, !explorerRowPicked {
                let current = explorer.url.cleanPath
                if let volume = volumes.first(where: { $0.url.cleanPath == current }) { return .place(volume.url) }
                if let place = places.first(where: { $0.url.cleanPath == current }) { return .place(place.url) }
            }
            return .section(section)
        }
        set {
            switch newValue {
            case .section(let item):
                section = item
                explorerRowPicked = item == .explorer
            case .place(let url): explore(url)
            case nil: break
            }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        refreshVolumes()
        explorer.start()
        scanHome()
        measureApplications()
        analyzeCleanup()
        Task { await updates.checkAtLaunch() }
    }

    /// Asked from the menu: always answers, unlike the check at launch.
    func checkForUpdates() {
        Task {
            switch await updates.check() {
            case .available:
                section = .overview
            case .upToDate:
                message = UserMessage(title: "Stockage est à jour", body: updates.current.map { "Vous utilisez la version \($0)." } ?? "")
            case .failed:
                message = UserMessage(title: "Impossible de vérifier les mises à jour",
                                      body: "Vérifiez votre connexion à Internet, puis réessayez.")
            }
        }
    }

    func appDidBecomeActive() {
        let access = Permissions.hasFullDiskAccess
        if access != hasFullDiskAccess {
            hasFullDiskAccess = access
            // Not the same folders are measured any more.
            scanHome()
            analyzeCleanup()
        }
        refreshVolumes()
    }

    func refreshVolumes() {
        volume = VolumeInfo.read()
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
                                      .volumeAvailableCapacityForImportantUsageKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        volumes = urls.compactMap { url -> VolumeEntry? in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.volumeIsBrowsable != false else { return nil }
            return VolumeEntry(url: url, name: values?.volumeLocalizedName ?? url.lastPathComponent,
                               available: values?.volumeAvailableCapacityForImportantUsage,
                               isInternal: values?.volumeIsInternal ?? true)
        }
        .sorted { lhs, rhs in
            let l = lhs.url.cleanPath == "/" ? 0 : 1, r = rhs.url.cleanPath == "/" ? 0 : 1
            return l != r ? l < r : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func explore(_ url: URL) {
        section = .explorer
        explorerRowPicked = false
        explorer.go(to: url)
    }

    func chooseFolderToExplore() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = explorer.url
        panel.prompt = "Explorer"
        if panel.runModal() == .OK, let url = panel.url { explore(url) }
    }

    // MARK: Sizes

    func size(of place: SidebarPlace) -> Int64? {
        knownSize(atPath: place.url.cleanPath)
    }

    func knownSize(atPath path: String) -> Int64? {
        if path == "/Applications" { return applicationsSize }
        guard treeIsHome, !treeIsStale else { return nil }
        return tree?.node(atPath: path)?.size
    }

    // MARK: Scanning

    func scanHome() {
        scanTask?.cancel()
        scanState = .scanning
        progress = .init()
        let root = home
        let tracker = ScanProgress()
        let access = hasFullDiskAccess
        let scanOptions = ScanOptions(home: home, hasFullDiskAccess: access)
        let started = Date.now

        scanTask = Task { [weak self] in
            let poller = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.progress = tracker.snapshot
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer { poller.cancel() }
            do {
                let (node, sizes) = try await withTaskCancellationHandler {
                    try await Task.detached(priority: .userInitiated) {
                        let node = try DiskScanner.buildTree(root: root, options: scanOptions, progress: tracker)
                        return (node, FolderSnapshot(tree: node, date: .now, hasFullDiskAccess: access))
                    }.value
                } onCancel: {
                    tracker.cancel()
                }
                // Cancelled just as the scan ended: neither shown nor recorded.
                try Task.checkCancellation()
                guard let self else { return }
                let snapshot = tracker.snapshot
                self.progress = snapshot
                self.tree = node
                self.revision += 1
                self.history = nil
                self.treeIsStale = false
                self.scanState = .done
                self.lastScan = ScanSummary(date: .now, duration: Date.now.timeIntervalSince(started),
                                            files: snapshot.files, errors: snapshot.errors)
                self.refreshVolumes()
                self.explorer.scanDidFinish()

                let erasures = self.erasures
                let reference = await self.snapshots.record(sizes)
                guard !Task.isCancelled else { return }
                self.reference = erasures == self.erasures ? reference : nil
                self.compareWithReference()
            } catch is CancellationError {
                // A newer scan replaced this one.
            } catch {
                self?.scanState = .failed(error.localizedDescription)
            }
        }
    }

    /// Compares the tree as it is now, without what was moved to the Trash since the scan.
    private func compareWithReference() {
        guard let tree, treeIsHome else { return }
        guard let reference else {
            history = .nothingToCompare
            return
        }
        let current = FolderSnapshot(tree: tree, date: .now, hasFullDiskAccess: reference.hasFullDiskAccess)
        history = .changes(FolderChanges(from: reference, to: current))
    }

    func eraseSnapshots() {
        erasures += 1
        reference = nil
        if history != nil { history = .nothingToCompare }
        Task {
            if await !snapshots.eraseAll() {
                message = UserMessage(title: "Certains relevés n'ont pas pu être effacés",
                                      body: "Réessayez depuis le menu Analyse.")
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        scanState = tree == nil ? .idle : .done
    }

    func refreshAll() {
        refreshVolumes()
        scanHome()
        measureApplications()
        analyzeCleanup()
    }

    func measureApplications() {
        Task {
            applicationsSize = await Task.detached(priority: .utility) {
                DiskScanner.allocatedSize(of: URL(filePath: "/Applications"))
            }.value
        }
        Task {
            simulatorRuntimesSize = await Task.detached(priority: .utility) {
                CleanupCatalog.simulatorRuntimeList().reduce(Int64(0)) { $0 + $1.size }
            }.value
        }
    }

    // MARK: Deleting

    func requestDeletion(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var total: Int64? = 0
        for url in urls {
            let size = explorer.items.first(where: { $0.url.cleanPath == url.cleanPath })?.size
                ?? (treeIsHome ? tree?.node(atPath: url.cleanPath)?.size : nil)
            if let size, let current = total { total = current + size } else { total = nil }
        }
        pendingDeletion = DeletionRequest(urls: urls, size: total)
    }

    func confirmDeletion() {
        guard let request = pendingDeletion else { return }
        pendingDeletion = nil
        let urls = request.urls
        Task {
            let failures = await Task.detached { FileOps.remove(urls, permanently: false) }.value
            let removed = urls.filter { failures[$0] == nil }
            for url in removed {
                if treeIsHome, let node = tree?.node(atPath: url.cleanPath) {
                    node.parent?.remove(node)
                }
            }
            explorer.didRemove(removed)
            revision += 1
            if history != nil { compareWithReference() }
            refreshVolumes()
            if !failures.isEmpty {
                message = UserMessage(title: "Certains éléments n'ont pas pu être mis à la corbeille",
                                      body: failures.values.sorted().joined(separator: "\n"))
            }
        }
    }

    // MARK: Cleanup

    func analyzeCleanup() {
        cleanup.analyze(CleanupContext(home: home, hasFullDiskAccess: hasFullDiskAccess))
    }

    func runCleanup(permanently: Bool) {
        Task {
            let before = VolumeInfo.read()
            let report = await cleanup.clean(permanently: permanently)
            refreshVolumes()
            treeIsStale = true
            explorer.cleanupDidFinish()
            let freed = max(0, (volume?.availableForImportantUsage ?? 0) - (before?.availableForImportantUsage ?? 0))

            var lines: [String] = []
            if report.usedTrash {
                lines.append("\(report.cleanedBytes.bytes) déplacés vers la corbeille. Videz-la pour récupérer cet espace.")
            }
            if freed > 0 {
                lines.append("Espace disque récupéré : \(freed.bytes).")
            }
            if !report.failures.isEmpty {
                lines.append("Non nettoyés :\n" + report.failures.prefix(12).joined(separator: "\n"))
                let others = report.failures.count - 12
                if others > 0 { lines.append("… et \(others) autre\(others > 1 ? "s" : "").") }
            }
            if lines.isEmpty {
                let count = report.cleanedIDs.count
                lines.append("\(count) élément\(count > 1 ? "s" : "") nettoyé\(count > 1 ? "s" : "").")
            }
            message = UserMessage(title: report.failures.isEmpty ? "Nettoyage terminé" : "Nettoyage terminé avec des erreurs",
                                  body: lines.joined(separator: "\n\n"))
            analyzeCleanup()
        }
    }

    // MARK: Overview

    /// Categories in a fixed order. Their total is what is physically on the
    /// disk (purgeable data included, since the home scan counts iCloud copies
    /// and caches too); "Système et autres" is the remainder.
    var categories: [CategoryEntry] {
        _ = revision
        let scanned = treeIsHome ? tree : nil
        func size(_ path: String) -> Int64? {
            guard let scanned else { return nil }
            return scanned.descendant(path)?.size ?? 0
        }
        func sum(_ values: Int64?...) -> Int64? {
            var total: Int64 = 0
            for value in values {
                guard let value else { return nil }
                total += value
            }
            return total
        }
        func url(_ path: String) -> URL { home.appending(path: path, directoryHint: .isDirectory) }

        let developerHome = sum(size("Library/Developer"), size("Developer"))
        let appData = sum(size("Library/Application Support"), size("Library/Containers"), size("Library/Group Containers"))
        let media = sum(size("Movies"), size("Music"), size("Pictures"))
        let homeParts = sum(size("Documents"), size("Desktop"), size("Downloads"), media, size("Library/Mobile Documents"),
                            developerHome, appData, size("Library/Caches"))
        var rest: Int64?
        if let scanned, let homeParts { rest = max(0, scanned.size - homeParts) }
        let runtimes = simulatorRuntimesSize ?? 0
        let developer = developerHome.map { $0 + runtimes }
        var system: Int64?
        if let scanned, let apps = applicationsSize, let volume {
            system = max(0, volume.occupied - scanned.size - apps - runtimes)
        }

        return [
            CategoryEntry(id: "apps", title: "Applications", symbol: "square.grid.2x2.fill", color: .blue,
                          size: applicationsSize, url: URL(filePath: "/Applications", directoryHint: .isDirectory)),
            CategoryEntry(id: "documents", title: "Documents", symbol: "doc.fill", color: .orange,
                          size: size("Documents"), url: url("Documents")),
            CategoryEntry(id: "desktop", title: "Bureau", symbol: "menubar.dock.rectangle", color: .yellow,
                          size: size("Desktop"), url: url("Desktop")),
            CategoryEntry(id: "downloads", title: "Téléchargements", symbol: "arrow.down.circle.fill", color: .green,
                          size: size("Downloads"), url: url("Downloads")),
            CategoryEntry(id: "media", title: "Films, musique et photos", symbol: "play.rectangle.fill", color: .red,
                          size: media, url: nil),
            CategoryEntry(id: "icloud", title: "iCloud Drive", symbol: "icloud.fill", color: .cyan,
                          size: size("Library/Mobile Documents"), url: url("Library/Mobile Documents")),
            CategoryEntry(id: "developer", title: "Développement", symbol: "hammer.fill", color: .indigo,
                          size: developer, url: url("Library/Developer")),
            CategoryEntry(id: "appdata", title: "Données des apps", symbol: "shippingbox.fill", color: .purple,
                          size: appData, url: url("Library/Application Support")),
            CategoryEntry(id: "caches", title: "Caches", symbol: "clock.arrow.circlepath", color: .brown,
                          size: size("Library/Caches"), url: url("Library/Caches")),
            CategoryEntry(id: "rest", title: "Reste du dossier personnel", symbol: "house.fill", color: .teal,
                          size: rest, url: home),
            CategoryEntry(id: "system", title: "Système et autres", symbol: "gearshape.fill", color: .gray,
                          size: system, url: URL(filePath: "/", directoryHint: .isDirectory)),
        ]
    }

    /// The biggest folders one level inside each top-level folder of home
    /// (~/Library/Developer, ~/.ollama/models…): specific enough to act on.
    var biggestFolders: [FolderEntry] {
        _ = revision
        guard let tree, treeIsHome else { return [] }
        var candidates: [FileNode] = []
        for top in tree.children where top.kind == .directory {
            candidates += top.children.filter { $0.kind == .directory }
        }
        return candidates.sorted { $0.size > $1.size }.prefix(10).map { node in
            FolderEntry(url: node.url, name: node.name,
                        location: node.parent?.path.abbreviatingHome ?? "", size: node.size)
        }
    }
}
