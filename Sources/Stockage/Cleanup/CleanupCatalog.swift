import AppKit
import Foundation

struct CleanupItem: Identifiable, Sendable, Hashable {
    let id: String
    var name: String
    var detail: String?
    var url: URL?
    /// nil when the size cannot be known (local snapshots, unreadable Trash).
    var size: Int64?
    var date: Date?
    /// Extra data for special actions (simulator UDID, snapshot date).
    var payload: String?
    var preselected: Bool
}

enum CleanupRisk: Sendable {
    case safe, review

    var label: String {
        switch self {
        case .safe: "Sans risque"
        case .review: "À vérifier"
        }
    }
}

enum CleanupGroup: String, CaseIterable, Identifiable, Sendable {
    case system = "Système"
    case developer = "Développement"
    case personal = "Fichiers personnels"
    var id: Self { self }
}

enum CleanupAction: Sendable {
    case removeItems
    case emptyTrash
    case deleteSimulators
    case deleteRuntimes
    case deleteSnapshots
    case dockerPrune

    /// Actions that cannot go through the Trash.
    var isAlwaysPermanent: Bool { self != .removeItems }
}

struct CleanupContext: Sendable {
    let home: URL
    let hasFullDiskAccess: Bool
}

enum DiscoverResult: Sendable {
    case items([CleanupItem])
    case unavailable(String)
}

struct CleanupCategory: Identifiable, Sendable {
    let id: String
    let group: CleanupGroup
    let title: String
    let explanation: String
    let symbol: String
    let risk: CleanupRisk
    let action: CleanupAction
    let discover: @Sendable (CleanupContext) -> DiscoverResult
}

enum CleanupCatalog {
    static let fullDiskAccessRequired = "Nécessite l'accès complet au disque"

    /// Package-manager caches listed under "Développement" rather than with app caches.
    static let developerCacheNames: Set<String> = [
        "Homebrew", "pip", "Yarn", "CocoaPods", "org.swift.swiftpm", "com.apple.dt.Xcode",
        "go-build", "ms-playwright", "pnpm", "uv",
    ]

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso", "ipsw"]

    static let all: [CleanupCategory] = [
        // MARK: Système
        CleanupCategory(
            id: "app-caches", group: .system,
            title: "Caches des applications",
            explanation: "Fichiers temporaires que les apps recréent au besoin.",
            symbol: "shippingbox", risk: .safe, action: .removeItems
        ) { ctx in
            childItems(of: ctx.home.appending(path: "Library/Caches"), minSize: 5_000_000,
                       exclude: developerCacheNames, preselected: true, rename: prettyBundleName)
        },
        CleanupCategory(
            id: "logs", group: .system,
            title: "Journaux et rapports de plantage",
            explanation: "Historique technique des apps, utile seulement pour le débogage.",
            symbol: "doc.plaintext", risk: .safe, action: .removeItems
        ) { ctx in
            childItems(of: ctx.home.appending(path: "Library/Logs"), minSize: 500_000, preselected: true)
        },
        CleanupCategory(
            id: "mail-downloads", group: .system,
            title: "Pièces jointes de Mail",
            explanation: "Copies des pièces jointes ouvertes depuis Mail ; les originaux restent dans les messages.",
            symbol: "paperclip", risk: .safe, action: .removeItems
        ) { ctx in
            guard ctx.hasFullDiskAccess else { return .unavailable(fullDiskAccessRequired) }
            return childItems(of: ctx.home.appending(path: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"),
                              minSize: 100_000, preselected: true)
        },
        CleanupCategory(
            id: "snapshots", group: .system,
            title: "Instantanés Time Machine locaux",
            explanation: "Comptés comme « purgeables » : macOS les supprime seul quand l'espace manque. Demande le mot de passe administrateur.",
            symbol: "clock.arrow.circlepath", risk: .review, action: .deleteSnapshots
        ) { _ in localSnapshots() },
        CleanupCategory(
            id: "trash", group: .system,
            title: "Corbeille",
            explanation: "Son contenu occupe toujours le disque tant qu'elle n'est pas vidée.",
            symbol: "trash", risk: .review, action: .emptyTrash
        ) { ctx in trash(ctx) },

        // MARK: Développement
        CleanupCategory(
            id: "derived-data", group: .developer,
            title: "Xcode — DerivedData",
            explanation: "Produits de compilation intermédiaires, régénérés au prochain build.",
            symbol: "hammer", risk: .safe, action: .removeItems
        ) { ctx in
            childItems(of: ctx.home.appending(path: "Library/Developer/Xcode/DerivedData"), minSize: 1_000_000,
                       preselected: true, rename: stripDerivedDataHash)
        },
        CleanupCategory(
            id: "device-support", group: .developer,
            title: "Xcode — Symboles des appareils",
            explanation: "Téléchargés pour chaque version d'iOS branchée ; Xcode les retélécharge si besoin.",
            symbol: "iphone", risk: .safe, action: .removeItems
        ) { ctx in deviceSupport(ctx) },
        CleanupCategory(
            id: "simulators", group: .developer,
            title: "Simulateurs",
            explanation: "Les simulateurs indisponibles (runtime supprimé) sont présélectionnés.",
            symbol: "ipad.and.iphone", risk: .safe, action: .deleteSimulators
        ) { ctx in simulators(ctx) },
        CleanupCategory(
            id: "simulator-runtimes", group: .developer,
            title: "Runtimes des simulateurs",
            explanation: "Une image par version d'iOS, watchOS… (8 Go environ). Supprimez les versions que vous ne testez plus ; Xcode peut les retélécharger.",
            symbol: "square.stack.3d.down.right", risk: .review, action: .deleteRuntimes
        ) { _ in
            let runtimes = simulatorRuntimeList()
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: "fr_FR")
            return .items(runtimes.map { runtime in
                CleanupItem(id: "runtime:\(runtime.id)", name: runtime.name,
                            detail: runtime.lastUsed.map { "Utilisé " + formatter.localizedString(for: $0, relativeTo: .now) } ?? "Jamais utilisé",
                            url: nil, size: runtime.size, date: nil, payload: runtime.id, preselected: false)
            })
        },
        CleanupCategory(
            id: "dev-caches", group: .developer,
            title: "Caches des gestionnaires de paquets",
            explanation: "Homebrew, npm, pip, SwiftPM, Gradle… retéléchargés à la demande.",
            symbol: "archivebox", risk: .safe, action: .removeItems
        ) { ctx in developerCaches(ctx) },
        CleanupCategory(
            id: "project-deps", group: .developer,
            title: "Dépendances de projets",
            explanation: "node_modules, .venv, .build, Pods, target… réinstallables depuis chaque projet.",
            symbol: "folder.badge.gearshape", risk: .review, action: .removeItems
        ) { ctx in projectDependencies(ctx) },
        CleanupCategory(
            id: "xcode-archives", group: .developer,
            title: "Xcode — Archives",
            explanation: "Builds archivés pour la distribution. Gardez ceux dont vous avez besoin pour symboliser des plantages.",
            symbol: "archivebox.fill", risk: .review, action: .removeItems
        ) { ctx in xcodeArchives(ctx) },
        CleanupCategory(
            id: "docker", group: .developer,
            title: "Docker",
            explanation: "Supprime images, conteneurs arrêtés et caches inutilisés (docker system prune). Docker doit être lancé.",
            symbol: "cube.transparent", risk: .review, action: .dockerPrune
        ) { ctx in docker(ctx) },

        // MARK: Fichiers personnels
        CleanupCategory(
            id: "installers", group: .personal,
            title: "Images disque et installeurs",
            explanation: "Fichiers .dmg, .pkg, .xip… inutiles une fois l'app installée.",
            symbol: "opticaldiscdrive", risk: .review, action: .removeItems
        ) { ctx in installers(ctx) },
        CleanupCategory(
            id: "old-downloads", group: .personal,
            title: "Vieux téléchargements",
            explanation: "Éléments arrivés dans Téléchargements il y a plus de 90 jours.",
            symbol: "arrow.down.circle", risk: .review, action: .removeItems
        ) { ctx in oldDownloads(ctx) },
        CleanupCategory(
            id: "ios-backups", group: .personal,
            title: "Sauvegardes iPhone et iPad",
            explanation: "Sauvegardes locales faites par le Finder. Vérifiez qu'une sauvegarde iCloud existe avant de supprimer.",
            symbol: "iphone.gen3", risk: .review, action: .removeItems
        ) { ctx in iosBackups(ctx) },
    ]

    // MARK: - Helpers

    static func item(_ url: URL, name: String? = nil, detail: String? = nil, date: Date? = nil,
                     preselected: Bool) -> CleanupItem {
        let resolvedDate = date ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return CleanupItem(id: url.cleanPath, name: name ?? url.lastPathComponent, detail: detail, url: url,
                           size: DiskScanner.allocatedSize(of: url), date: resolvedDate, preselected: preselected)
    }

    static func childItems(of dir: URL, minSize: Int64, exclude: Set<String> = [], preselected: Bool,
                           rename: (URL) -> String = { $0.lastPathComponent }) -> DiscoverResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.cleanPath) else { return .items([]) }
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return .unavailable("Accès refusé")
        }
        let items = urls
            .filter { !exclude.contains($0.lastPathComponent) && $0.lastPathComponent != ".DS_Store" }
            .map { item($0, name: rename($0), preselected: preselected) }
            .filter { ($0.size ?? 0) >= minSize }
            .sorted { ($0.size ?? 0) > ($1.size ?? 0) }
        return .items(items)
    }

    /// "com.tinyspeck.slackmacgap" → "Slack" when the app is installed.
    static func prettyBundleName(_ url: URL) -> String {
        let name = url.lastPathComponent
        guard name.split(separator: ".").count >= 3,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) else { return name }
        return appURL.deletingPathExtension().lastPathComponent
    }

    /// "MyApp-ahsjdkfhqwueiryt…" → "MyApp".
    static func stripDerivedDataHash(_ url: URL) -> String {
        let name = url.lastPathComponent
        guard let dash = name.lastIndex(of: "-"), name.distance(from: dash, to: name.endIndex) > 20 else { return name }
        return String(name[..<dash])
    }

    // MARK: - Categories

    static func deviceSupport(_ ctx: CleanupContext) -> DiscoverResult {
        let base = ctx.home.appending(path: "Library/Developer/Xcode")
        var items: [CleanupItem] = []
        for platform in ["iOS", "watchOS", "tvOS", "visionOS", "macOS"] {
            let dir = base.appending(path: "\(platform) DeviceSupport")
            guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for url in urls where url.lastPathComponent != ".DS_Store" {
                items.append(item(url, name: "\(platform) — \(url.lastPathComponent)", preselected: true))
            }
        }
        return .items(items.filter { ($0.size ?? 0) > 0 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    private struct SimulatorList: Decodable {
        struct Device: Decodable {
            let udid: String
            let name: String
            let isAvailable: Bool?
            let dataPath: String?
            let lastBootedAt: String?
        }
        let devices: [String: [Device]]
    }

    static func simulators(_ ctx: CleanupContext) -> DiscoverResult {
        let devicesDir = ctx.home.appending(path: "Library/Developer/CoreSimulator/Devices")
        guard FileManager.default.fileExists(atPath: devicesDir.cleanPath) else { return .items([]) }
        let output = Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "--json"])
        guard output.succeeded, let list = try? JSONDecoder().decode(SimulatorList.self, from: Data(output.stdout.utf8)) else {
            return .unavailable("simctl indisponible")
        }
        let iso = ISO8601DateFormatter()
        var items: [CleanupItem] = []
        for (runtime, devices) in list.devices {
            let runtimeName = prettyRuntime(runtime)
            for device in devices {
                let dir = devicesDir.appending(path: device.udid)
                let size = DiskScanner.allocatedSize(of: dir)
                guard size > 0 else { continue }
                let unavailable = device.isAvailable == false
                items.append(CleanupItem(
                    id: "sim:\(device.udid)", name: "\(device.name) — \(runtimeName)",
                    detail: unavailable ? "Indisponible" : nil, url: dir, size: size,
                    date: device.lastBootedAt.flatMap { iso.date(from: $0) },
                    payload: device.udid, preselected: unavailable))
            }
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-0" → "iOS 26.0".
    static func prettyRuntime(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return last }
        return "\(platform) " + parts.dropFirst().joined(separator: ".")
    }

    struct SimulatorRuntime: Sendable {
        let id: String
        let name: String
        let size: Int64
        let lastUsed: Date?
    }

    private struct RuntimeEntry: Decodable {
        let identifier: String
        let version: String?
        let build: String?
        let sizeBytes: Int64?
        let lastUsedAt: String?
        let deletable: Bool?
        let platformIdentifier: String?
    }

    /// Runtime disk images managed by `simctl runtime` (outside the home folder).
    static func simulatorRuntimeList() -> [SimulatorRuntime] {
        let output = Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list", "--json"])
        guard output.succeeded,
              let entries = try? JSONDecoder().decode([String: RuntimeEntry].self, from: Data(output.stdout.utf8)) else { return [] }
        let platforms = ["iphonesimulator": "iOS", "watchsimulator": "watchOS", "appletvsimulator": "tvOS", "xrsimulator": "visionOS"]
        let iso = ISO8601DateFormatter()
        return entries.values
            .filter { $0.deletable != false }
            .map { entry in
                let platformKey = entry.platformIdentifier?.split(separator: ".").last.map(String.init) ?? ""
                let platform = platforms[platformKey] ?? platformKey
                let name = "\(platform) \(entry.version ?? "?")" + (entry.build.map { " (\($0))" } ?? "")
                return SimulatorRuntime(id: entry.identifier, name: name, size: entry.sizeBytes ?? 0,
                                        lastUsed: entry.lastUsedAt.flatMap { iso.date(from: $0) })
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func developerCaches(_ ctx: CleanupContext) -> DiscoverResult {
        let caches: [(String, String)] = [
            ("Library/Caches/Homebrew", "Homebrew"),
            (".npm/_cacache", "npm"),
            ("Library/Caches/Yarn", "Yarn"),
            ("Library/pnpm/store", "pnpm"),
            (".bun/install/cache", "Bun"),
            ("Library/Caches/pip", "pip"),
            (".cache/uv", "uv"),
            ("Library/Caches/org.swift.swiftpm", "Swift Package Manager"),
            ("Library/Caches/CocoaPods", "CocoaPods"),
            ("Library/Caches/com.apple.dt.Xcode", "Xcode"),
            ("Library/Developer/CoreSimulator/Caches", "Simulateurs (caches)"),
            ("Library/Developer/Xcode/UserData/Previews", "Aperçus SwiftUI"),
            (".gradle/caches", "Gradle"),
            (".cargo/registry/cache", "Cargo"),
            ("Library/Caches/go-build", "Go"),
            ("Library/Caches/ms-playwright", "Playwright (navigateurs)"),
        ]
        let fm = FileManager.default
        let items = caches.compactMap { relative, name -> CleanupItem? in
            let url = ctx.home.appending(path: relative)
            guard fm.fileExists(atPath: url.cleanPath) else { return nil }
            return item(url, name: name, detail: "~/" + relative, preselected: true)
        }
        return .items(items.filter { ($0.size ?? 0) >= 1_000_000 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func projectDependencies(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        let candidates = ["Developer", "Projects", "Projets", "Code", "code", "src", "dev", "Sites", "GitHub", "repos",
                          "Documents", "Desktop"]
        let roots = candidates.map { ctx.home.appending(path: $0).cleanPath }.filter { fm.fileExists(atPath: $0) }
        let paths = DiskScanner.findDirectories(roots: roots, maxDepth: 6) { name, path in
            let parent = (path as NSString).deletingLastPathComponent
            func sibling(_ file: String) -> Bool { fm.fileExists(atPath: parent + "/" + file) }
            switch name {
            case "node_modules": return true
            case ".venv", "venv": return fm.fileExists(atPath: path + "/pyvenv.cfg")
            case ".build": return sibling("Package.swift")
            case "Pods": return sibling("Podfile")
            case "target": return sibling("Cargo.toml")
            default: return false
            }
        }
        let items = paths.map { path -> CleanupItem in
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let project = url.deletingLastPathComponent()
            return item(url, name: "\(project.lastPathComponent) / \(url.lastPathComponent)",
                        detail: project.cleanPath.abbreviatingHome, preselected: false)
        }
        return .items(items.filter { ($0.size ?? 0) >= 1_000_000 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func xcodeArchives(_ ctx: CleanupContext) -> DiscoverResult {
        let base = ctx.home.appending(path: "Library/Developer/Xcode/Archives")
        let fm = FileManager.default
        guard let days = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return .items([]) }
        var items: [CleanupItem] = []
        for day in days {
            guard let archives = try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: nil) else { continue }
            for archive in archives where archive.pathExtension == "xcarchive" {
                items.append(item(archive, name: archive.deletingPathExtension().lastPathComponent,
                                  detail: day.lastPathComponent, preselected: false))
            }
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func docker(_ ctx: CleanupContext) -> DiscoverResult {
        let dataDir = ctx.home.appending(path: "Library/Containers/com.docker.docker")
        guard ctx.hasFullDiskAccess else {
            return Shell.find("docker") == nil ? .items([]) : .unavailable(fullDiskAccessRequired)
        }
        guard FileManager.default.fileExists(atPath: dataDir.cleanPath) else { return .items([]) }
        let disk = dataDir.appending(path: "Data/vms/0/data/Docker.raw")
        let target = FileManager.default.fileExists(atPath: disk.cleanPath) ? disk : dataDir
        var entry = item(target, name: "Données Docker inutilisées", detail: "Taille totale du disque virtuel Docker", preselected: false)
        entry.payload = "docker"
        return .items([entry])
    }

    static func localSnapshots() -> DiscoverResult {
        let output = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        guard output.succeeded else { return .unavailable("tmutil indisponible") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let items = output.stdout.split(separator: "\n").compactMap { line -> CleanupItem? in
            guard let start = line.range(of: "com.apple.TimeMachine.")?.upperBound,
                  let end = line.range(of: ".local", range: start..<line.endIndex)?.lowerBound else { return nil }
            let stamp = String(line[start..<end])
            let date = formatter.date(from: stamp)
            let title = date.map { "Instantané du " + $0.formatted(date: .abbreviated, time: .shortened) } ?? stamp
            return CleanupItem(id: "snap:\(stamp)", name: title, detail: "Taille non communiquée par macOS",
                               url: nil, size: nil, date: date, payload: stamp, preselected: false)
        }
        return .items(items)
    }

    static func trash(_ ctx: CleanupContext) -> DiscoverResult {
        let url = ctx.home.appending(path: ".Trash")
        if let contents = try? FileManager.default.contentsOfDirectory(atPath: url.cleanPath) {
            let visible = contents.filter { $0 != ".DS_Store" }
            guard !visible.isEmpty else { return .items([]) }
            let size = DiskScanner.allocatedSize(of: url)
            return .items([CleanupItem(id: "trash", name: "Vider la corbeille",
                                       detail: "\(visible.count) élément\(visible.count > 1 ? "s" : "")",
                                       url: url, size: size, date: nil, payload: nil, preselected: false)])
        }
        return .items([CleanupItem(id: "trash", name: "Vider la corbeille",
                                   detail: "Taille inconnue sans l'accès complet au disque",
                                   url: nil, size: nil, date: nil, payload: nil, preselected: false)])
    }

    static func installers(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        var items: [CleanupItem] = []
        for folder in ["Downloads", "Desktop", "Documents"] {
            let dir = ctx.home.appending(path: folder)
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for url in urls where installerExtensions.contains(url.pathExtension.lowercased()) {
                items.append(item(url, detail: "~/" + folder, preselected: false))
            }
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func oldDownloads(_ ctx: CleanupContext) -> DiscoverResult {
        let dir = ctx.home.appending(path: "Downloads")
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys),
                                                                       options: [.skipsHiddenFiles]) else {
            return FileManager.default.fileExists(atPath: dir.cleanPath) ? .unavailable("Accès refusé") : .items([])
        }
        let limit = Date.now.addingTimeInterval(-90 * 24 * 3600)
        let items = urls.compactMap { url -> CleanupItem? in
            guard !installerExtensions.contains(url.pathExtension.lowercased()) else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            guard let added = values?.addedToDirectoryDate ?? values?.contentModificationDate, added < limit else { return nil }
            return item(url, detail: "Ajouté le " + added.formatted(date: .abbreviated, time: .omitted), date: added, preselected: false)
        }
        return .items(items.filter { ($0.size ?? 0) > 0 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func iosBackups(_ ctx: CleanupContext) -> DiscoverResult {
        let dir = ctx.home.appending(path: "Library/Application Support/MobileSync/Backup")
        guard ctx.hasFullDiskAccess else {
            return FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().cleanPath)
                ? .unavailable(fullDiskAccessRequired) : .items([])
        }
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return .items([]) }
        let items = urls.compactMap { url -> CleanupItem? in
            guard url.lastPathComponent != ".DS_Store" else { return nil }
            let info = NSDictionary(contentsOf: url.appending(path: "Info.plist"))
            let device = info?["Device Name"] as? String ?? url.lastPathComponent
            let date = info?["Last Backup Date"] as? Date
            return item(url, name: device, detail: info?["Product Name"] as? String, date: date, preselected: false)
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }
}

/// Runs a cleanup action off the main thread.
enum CleanupExecutor {
    struct Report: Sendable {
        var cleanedIDs: Set<String> = []
        var cleanedBytes: Int64 = 0
        var failures: [String] = []
        var usedTrash = false

        mutating func merge(_ other: Report) {
            cleanedIDs.formUnion(other.cleanedIDs)
            cleanedBytes += other.cleanedBytes
            failures += other.failures
            usedTrash = usedTrash || other.usedTrash
        }
    }

    static func run(_ action: CleanupAction, items: [CleanupItem], permanently: Bool) -> Report {
        var report = Report()
        func succeed(_ list: [CleanupItem]) {
            for item in list {
                report.cleanedIDs.insert(item.id)
                report.cleanedBytes += item.size ?? 0
            }
        }

        switch action {
        case .removeItems:
            let urls = items.compactMap(\.url)
            let failures = FileOps.remove(urls, permanently: permanently)
            report.failures = Array(failures.values)
            succeed(items.filter { $0.url.map { failures[$0] == nil } ?? false })
            report.usedTrash = !permanently

        case .emptyTrash:
            let output = Shell.appleScript("tell application \"Finder\" to empty trash")
            if output.succeeded { succeed(items) } else { report.failures.append("Corbeille : \(output.message)") }

        case .deleteSimulators:
            let udids = items.compactMap(\.payload)
            let output = Shell.run("/usr/bin/xcrun", ["simctl", "delete"] + udids)
            if output.succeeded { succeed(items) } else { report.failures.append("Simulateurs : \(output.message)") }

        case .deleteRuntimes:
            for item in items {
                guard let id = item.payload else { continue }
                let output = Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "delete", id])
                if output.succeeded { succeed([item]) } else { report.failures.append("\(item.name) : \(output.message)") }
            }

        case .deleteSnapshots:
            let command = items.compactMap(\.payload)
                .map { "/usr/bin/tmutil deletelocalsnapshots \($0)" }
                .joined(separator: "; ")
            let output = Shell.runAsAdministrator(command)
            if output.succeeded { succeed(items) } else { report.failures.append("Instantanés : \(output.message)") }

        case .dockerPrune:
            guard let docker = Shell.find("docker") else {
                report.failures.append("Docker : commande « docker » introuvable.")
                break
            }
            let output = Shell.run(docker, ["system", "prune", "-f"])
            if output.succeeded {
                report.cleanedIDs.formUnion(items.map(\.id))
            } else {
                report.failures.append("Docker : \(output.message)")
            }
        }
        return report
    }
}
