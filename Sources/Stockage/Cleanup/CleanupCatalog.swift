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
    /// What actually gets removed when it differs from `url` (several cache
    /// folders of one app, the contents of a folder that must stay).
    var removalURLs: [URL]? = nil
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
    case brewCleanup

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
        "go-build", "ms-playwright", "pnpm", "uv", "node-gyp", "electron", "pypoetry", "composer",
    ]

    /// System caches that hold state rather than throwaway data: never offered.
    static let protectedCacheNames: Set<String> = [
        "com.apple.containermanagerd", "com.apple.homed", "com.apple.HomeKit", "com.apple.ap.adprivacyd",
        "com.apple.Siri", "com.apple.siri", "com.apple.familycircled", "com.apple.nsurlsessiond",
        "com.apple.bird", "CloudKit", "com.apple.akd",
        // Persistent browser profiles used by Playwright's MCP server, logins included.
        "ms-playwright-mcp",
    ]

    /// Folders Chromium-based browsers and Electron apps rebuild on launch.
    static let chromiumCacheNames: Set<String> = [
        "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
        "GrShaderCache", "ShaderCache",
    ]

    static let incompleteDownloadExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload"]

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso", "ipsw"]

    static let all: [CleanupCategory] = [
        // MARK: Système
        CleanupCategory(
            id: "app-caches", group: .system,
            title: "Caches des applications",
            explanation: "Fichiers temporaires que les apps recréent au besoin.",
            symbol: "shippingbox", risk: .safe, action: .removeItems
        ) { ctx in appCaches(ctx) },
        CleanupCategory(
            id: "browser-caches", group: .system,
            title: "Caches des navigateurs et apps Electron",
            explanation: "Shaders et code compilé de Chrome, Brave, VS Code, Slack, Discord… recréés au lancement. Les apps ouvertes restent décochées.",
            symbol: "globe", risk: .safe, action: .removeItems
        ) { ctx in browserCaches(ctx) },
        CleanupCategory(
            id: "container-caches", group: .system,
            title: "Caches des apps du Mac App Store",
            explanation: "Les apps « sandboxées » rangent leurs caches dans leur conteneur.",
            symbol: "square.stack.3d.up", risk: .safe, action: .removeItems
        ) { ctx in containerCaches(ctx) },
        CleanupCategory(
            id: "logs", group: .system,
            title: "Journaux et rapports de plantage",
            explanation: "Historique technique des apps, utile seulement pour le débogage.",
            symbol: "doc.plaintext", risk: .safe, action: .removeItems
        ) { ctx in logs(ctx) },
        CleanupCategory(
            id: "mail-downloads", group: .system,
            title: "Pièces jointes de Mail",
            explanation: "Copies des pièces jointes ouvertes il y a plus de 30 jours ; les originaux restent dans les messages.",
            symbol: "paperclip", risk: .safe, action: .removeItems
        ) { ctx in mailDownloads(ctx) },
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
            explanation: "Supprime aussi les apps installées et leurs données, définitivement. Les simulateurs indisponibles (runtime supprimé) sont signalés dans la liste.",
            symbol: "ipad.and.iphone", risk: .review, action: .deleteSimulators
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
            explanation: "npm, pip, SwiftPM, Gradle, modules Clang… retéléchargés ou recompilés à la demande.",
            symbol: "archivebox", risk: .safe, action: .removeItems
        ) { ctx in developerCaches(ctx) },
        CleanupCategory(
            id: "homebrew", group: .developer,
            title: "Homebrew",
            explanation: "Anciennes versions des paquets et téléchargements de plus de 30 jours (brew cleanup --prune=30).",
            symbol: "mug", risk: .safe, action: .brewCleanup
        ) { _ in homebrew() },
        CleanupCategory(
            id: "tool-versions", group: .developer,
            title: "Anciennes versions d'outils",
            explanation: "Versions précédentes gardées par les outils qui se mettent à jour seuls. La version en service est conservée.",
            symbol: "clock.badge.xmark", risk: .safe, action: .removeItems
        ) { ctx in oldToolVersions(ctx) },
        CleanupCategory(
            id: "project-deps", group: .developer,
            title: "Dépendances de projets",
            explanation: "node_modules, .venv, .build, .next, Pods, target, caches de tests… réinstallables ou régénérés depuis chaque projet.",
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
            explanation: "Cache de build de plus de 7 jours et images sans étiquette. Ne touche ni aux conteneurs, ni aux volumes. Docker doit être lancé.",
            symbol: "cube.transparent", risk: .safe, action: .dockerPrune
        ) { ctx in docker(ctx) },

        // MARK: Fichiers personnels
        CleanupCategory(
            id: "installers", group: .personal,
            title: "Images disque et installeurs",
            explanation: "Fichiers .dmg, .pkg, .xip, firmwares .ipsw et anciens installeurs de macOS, inutiles une fois l'installation faite.",
            symbol: "opticaldiscdrive", risk: .review, action: .removeItems
        ) { ctx in installers(ctx) },
        CleanupCategory(
            id: "incomplete-downloads", group: .personal,
            title: "Téléchargements inachevés",
            explanation: "Fichiers .download, .crdownload, .part laissés par un téléchargement interrompu.",
            symbol: "arrow.down.circle.dotted", risk: .safe, action: .removeItems
        ) { ctx in incompleteDownloads(ctx) },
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
                    payload: device.udid, preselected: false))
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
            (".npm/_cacache", "npm"),
            ("Library/Caches/Yarn", "Yarn"),
            ("Library/pnpm/store", "pnpm"),
            (".bun/install/cache", "Bun"),
            ("Library/Caches/pip", "pip"),
            (".cache/uv", "uv"),
            ("Library/Caches/pypoetry", "Poetry"),
            ("Library/Caches/composer", "Composer"),
            (".composer/cache", "Composer"),
            ("Library/Caches/node-gyp", "node-gyp"),
            (".cache/node-gyp", "node-gyp"),
            ("Library/Caches/electron", "Electron (téléchargements)"),
            (".cache/electron", "Electron (téléchargements)"),
            (".cache/pre-commit", "pre-commit"),
            ("Library/Caches/org.swift.swiftpm", "Swift Package Manager"),
            ("Library/Caches/CocoaPods", "CocoaPods"),
            ("Library/Caches/com.apple.dt.Xcode", "Xcode"),
            ("Library/Developer/CoreSimulator/Caches", "Simulateurs (caches)"),
            ("Library/Developer/Xcode/UserData/Previews", "Aperçus SwiftUI"),
            ("Library/Developer/XCTestDevices", "Appareils de test Xcode"),
            ("Library/Developer/Xcode/Products", "Xcode — Products"),
            (".gradle/caches", "Gradle"),
            (".gradle/daemon", "Gradle (journaux du démon)"),
            (".cargo/registry/cache", "Cargo"),
            ("Library/Caches/go-build", "Go"),
        ]
        let fm = FileManager.default
        var items = caches.compactMap { relative, name -> CleanupItem? in
            let url = ctx.home.appending(path: relative)
            guard fm.fileExists(atPath: url.cleanPath) else { return nil }
            return item(url, name: name, detail: "~/" + relative, preselected: true)
        }
        // Precompiled Clang modules shared by Xcode and swift build, in /var/folders.
        if let clang = DarwinDirectory.cache?.appending(path: "clang", directoryHint: .isDirectory),
           fm.fileExists(atPath: clang.cleanPath) {
            items.append(item(clang, name: "Modules Clang précompilés", detail: "Recompilés au prochain build", preselected: true))
        }
        return .items(items.filter { ($0.size ?? 0) >= 1_000_000 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func homebrew() -> DiscoverResult {
        guard let brew = Shell.find("brew") else { return .items([]) }
        let output = Shell.run(brew, ["cleanup", "-n", "--prune=30"], environment: brewEnvironment)
        guard output.succeeded else { return .unavailable("brew cleanup a échoué") }
        let text = output.stdout + output.stderr
        // Homebrew counts in binary units (1 KB = 1024 bytes).
        guard let size = SizeText.bytes(in: text, after: "would free approximately", base: 1024), size > 0 else {
            return .items([])
        }
        let count = text.split(separator: "\n").filter { $0.hasPrefix("Would remove") }.count
        return .items([CleanupItem(id: "brew-cleanup", name: "Anciennes versions et téléchargements",
                                   detail: count > 0 ? "\(count) élément\(count > 1 ? "s" : "")" : nil,
                                   url: nil, size: size, date: nil, payload: nil, preselected: true)])
    }

    static let brewEnvironment = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1",
                                  "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_COLOR": "1"]

    /// Tools that keep every downloaded release side by side, with the symlink
    /// that points at the one in use.
    static let versionedTools: [(name: String, versions: String, link: String)] = [
        ("Claude Code", ".local/share/claude/versions", ".local/bin/claude"),
    ]

    static func oldToolVersions(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        var items: [CleanupItem] = []
        for tool in versionedTools {
            let dir = ctx.home.appending(path: tool.versions)
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                  urls.count > 1 else { continue }
            let current = ctx.home.appending(path: tool.link).resolvingSymlinksInPath().cleanPath
            // The newest release is kept too, in case it was installed but not yet switched to.
            let newest = urls.max { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for url in urls where url.cleanPath != current && url != newest {
                items.append(item(url, name: "\(tool.name) \(url.lastPathComponent)", detail: "~/" + tool.versions,
                                  preselected: true))
            }
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func projectDependencies(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        let candidates = ["Developer", "Projects", "Projets", "Code", "code", "src", "dev", "Sites", "GitHub", "repos",
                          "Documents", "Desktop",
                          // Worktrees made by coding agents.
                          ".codex/worktrees", ".claude/worktrees", ".t3/worktrees"]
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
            case ".next", ".nuxt", ".turbo", ".parcel-cache", ".svelte-kit", ".angular", ".expo":
                return sibling("package.json")
            case ".pytest_cache", ".mypy_cache", ".ruff_cache": return true
            case ".dart_tool": return sibling("pubspec.yaml")
            case "DerivedData":
                let entries = (try? fm.contentsOfDirectory(atPath: parent)) ?? []
                return entries.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") || $0 == "Package.swift" }
            default: return false
            }
        }
        let items = paths.map { path -> CleanupItem in
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let project = url.deletingLastPathComponent()
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let recent = modified.map { $0 > .now.addingTimeInterval(-7 * 24 * 3600) } ?? false
            return item(url, name: "\(project.lastPathComponent) / \(url.lastPathComponent)",
                        detail: project.cleanPath.abbreviatingHome + (recent ? " · utilisé cette semaine" : ""),
                        preselected: false)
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

    private struct DockerUsage: Decodable {
        let type: String
        let reclaimable: String
        enum CodingKeys: String, CodingKey {
            case type = "Type", reclaimable = "Reclaimable"
        }
    }

    /// Only what Docker rebuilds by itself: build cache older than a week and
    /// untagged images. Containers, volumes and tagged images are left alone.
    static func docker(_ ctx: CleanupContext) -> DiscoverResult {
        guard let docker = Shell.find("docker") else { return .items([]) }
        let usage = Shell.run(docker, ["system", "df", "--format", "{{json .}}"])
        guard usage.succeeded else { return .unavailable("Lancez Docker pour l'analyser") }
        let rows = usage.stdout.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(DockerUsage.self, from: Data($0.utf8))
        }
        var items: [CleanupItem] = []
        if let build = rows.first(where: { $0.type == "Build Cache" }),
           let reclaimable = SizeText.parse(build.reclaimable, base: 1000), reclaimable > 0 {
            items.append(CleanupItem(id: "docker:builder", name: "Cache de build de plus de 7 jours",
                                     detail: "Jusqu'à \(reclaimable.bytes) ; le cache récent est gardé",
                                     url: nil, size: nil, date: nil, payload: "builder", preselected: true))
        }
        let dangling = Shell.run(docker, ["images", "--filter", "dangling=true", "--quiet"])
        let count = dangling.stdout.split(separator: "\n").count
        if dangling.succeeded, count > 0 {
            items.append(CleanupItem(id: "docker:images", name: "Images sans étiquette",
                                     detail: "\(count) image\(count > 1 ? "s" : "") remplacée\(count > 1 ? "s" : "") par un build plus récent",
                                     url: nil, size: nil, date: nil, payload: "images", preselected: true))
        }
        return .items(items)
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
        // Full macOS installers left in /Applications after an upgrade.
        if let apps = try? fm.contentsOfDirectory(at: URL(filePath: "/Applications"), includingPropertiesForKeys: nil) {
            for url in apps where url.lastPathComponent.hasPrefix("Install macOS") && url.pathExtension == "app" {
                items.append(item(url, name: url.deletingPathExtension().lastPathComponent, detail: "/Applications",
                                  preselected: false))
            }
        }
        // iPhone and iPad firmware downloaded by the Finder.
        let iTunes = ctx.home.appending(path: "Library/iTunes")
        for folder in (try? fm.contentsOfDirectory(at: iTunes, includingPropertiesForKeys: nil)) ?? []
        where folder.lastPathComponent.hasSuffix("Software Updates") {
            for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension.lowercased() == "ipsw" {
                items.append(item(url, detail: "~/Library/iTunes", preselected: false))
            }
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func incompleteDownloads(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        let limit = Date.now.addingTimeInterval(-2 * 24 * 3600)
        var items: [CleanupItem] = []
        for folder in ["Downloads", "Desktop"] {
            let dir = ctx.home.appending(path: folder)
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for url in urls where incompleteDownloadExtensions.contains(url.pathExtension.lowercased()) {
                var entry = item(url, detail: "~/" + folder, preselected: false)
                // A recent one may still be downloading.
                let stale = entry.date.map { $0 < limit } ?? true
                entry.preselected = stale
                if !stale { entry.detail = "~/\(folder) · peut-être encore en cours" }
                items.append(entry)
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

    static func appCaches(_ ctx: CleanupContext) -> DiscoverResult {
        let result = childItems(of: ctx.home.appending(path: "Library/Caches"), minSize: 5_000_000,
                                exclude: developerCacheNames.union(protectedCacheNames), preselected: true,
                                rename: prettyBundleName)
        guard case .items(let items) = result else { return result }
        let running = RunningApps.current()
        return .items(items.map { entry in
            guard let url = entry.url else { return entry }
            let name = url.lastPathComponent
            guard running.contains(bundleID: name) || running.matches(folder: entry.name) else { return entry }
            var copy = entry
            copy.preselected = false
            copy.detail = "App ouverte : quittez-la avant de nettoyer"
            return copy
        })
    }

    static func logs(_ ctx: CleanupContext) -> DiscoverResult {
        let result = childItems(of: ctx.home.appending(path: "Library/Logs"), minSize: 500_000, preselected: true)
        guard case .items(var items) = result else { return result }
        // System crash reports are readable and writable by administrators.
        let reports = URL(filePath: "/Library/Logs/DiagnosticReports", directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        let limit = Date.now.addingTimeInterval(-7 * 24 * 3600)
        let old = ((try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: Array(keys))) ?? [])
            .compactMap { url -> (URL, Int64)? in
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let date = values.contentModificationDate, date < limit else { return nil }
                return (url, Int64(values.totalFileAllocatedSize ?? 0))
            }
        if !old.isEmpty {
            items.append(CleanupItem(id: "system-diagnostics", name: "Rapports de diagnostic du système",
                                     detail: "\(old.count) rapports de plus de 7 jours · /Library/Logs/DiagnosticReports",
                                     url: reports, size: old.reduce(0) { $0 + $1.1 }, date: nil, payload: nil,
                                     preselected: true, removalURLs: old.map(\.0)))
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    static func mailDownloads(_ ctx: CleanupContext) -> DiscoverResult {
        guard ctx.hasFullDiskAccess else { return .unavailable(fullDiskAccessRequired) }
        let dir = ctx.home.appending(path: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads")
        guard FileManager.default.fileExists(atPath: dir.cleanPath) else { return .items([]) }
        if RunningApps.current().contains(bundleID: "com.apple.mail") {
            return .unavailable("Quittez Mail pour analyser ses pièces jointes")
        }
        let result = childItems(of: dir, minSize: 100_000, preselected: true)
        guard case .items(let items) = result else { return result }
        let limit = Date.now.addingTimeInterval(-30 * 24 * 3600)
        return .items(items.filter { ($0.date ?? .now) < limit })
    }

    /// Chromium and Electron rebuild these folders on launch. One item per app,
    /// grouping every profile's caches.
    static func browserCaches(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        let support = ctx.home.appending(path: "Library/Application Support")
        let running = RunningApps.current()
        let vendorNames = ["Google": "Google Chrome", "BraveSoftware": "Brave", "Microsoft Edge": "Microsoft Edge"]
        var items: [CleanupItem] = []

        for app in (try? fm.contentsOfDirectory(at: support, includingPropertiesForKeys: nil)) ?? [] {
            let folder = app.lastPathComponent
            guard !folder.hasPrefix("com.apple."), !folder.hasPrefix("."), folder != "MobileSync" else { continue }
            var model: [String] = []
            let caches = DiskScanner.findDirectories(roots: [app.cleanPath], maxDepth: 4) { name, path in
                if name == "OptGuideOnDeviceModel" { model.append(path); return true }
                if chromiumCacheNames.contains(name) { return true }
                guard name == "Cache" else { return false }
                // A generic name: only when it sits next to Chromium's own caches.
                let parent = (path as NSString).deletingLastPathComponent
                return fm.fileExists(atPath: parent + "/GPUCache") || fm.fileExists(atPath: parent + "/Code Cache")
            }.filter { !model.contains($0) }

            // Electron apps often use a lowercase folder: "obsidian" → "Obsidian".
            let name = vendorNames[folder] ?? (folder == folder.lowercased() ? folder.prefix(1).uppercased() + folder.dropFirst() : folder)
            let isRunning = running.matches(folder: name) || running.matches(folder: folder)
            let urls = caches.map { URL(filePath: $0, directoryHint: .isDirectory) }
            let size = urls.reduce(Int64(0)) { $0 + DiskScanner.allocatedSize(of: $1) }
            if size >= 5_000_000 {
                items.append(CleanupItem(id: "browser:" + app.cleanPath, name: name,
                                         detail: isRunning ? "App ouverte : quittez-la avant de nettoyer"
                                                           : "\(urls.count) dossier\(urls.count > 1 ? "s" : "") de cache",
                                         url: app, size: size, date: nil, payload: nil,
                                         preselected: !isRunning, removalURLs: urls))
            }
            for path in model {
                let url = URL(filePath: path, directoryHint: .isDirectory)
                items.append(item(url, name: "\(name) — modèle d'IA local",
                                  detail: "Gemini Nano, retéléchargé si une fonction d'IA de Chrome le demande",
                                  preselected: false))
            }
        }

        // Copies of browser bundles macOS keeps to check their signature; they
        // pile up when the browser updates itself.
        if let clones = DarwinDirectory.user?.deletingLastPathComponent().appending(path: "X", directoryHint: .isDirectory),
           let urls = try? fm.contentsOfDirectory(at: clones, includingPropertiesForKeys: nil) {
            for url in urls where url.lastPathComponent.hasSuffix(".code_sign_clone") {
                let bundleID = String(url.lastPathComponent.dropLast(".code_sign_clone".count))
                let appName = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?
                    .deletingPathExtension().lastPathComponent ?? bundleID
                let isRunning = running.contains(bundleID: bundleID)
                items.append(item(url, name: "\(appName) — copies de vérification",
                                  detail: isRunning ? "App ouverte : quittez-la avant de nettoyer" : "Copies de l'app gardées par macOS",
                                  preselected: !isRunning))
            }
        }
        return .items(items.filter { ($0.size ?? 0) >= 5_000_000 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
    }

    /// ~/Library/Containers/<app>/Data/Library/Caches. The Caches folder itself
    /// is part of the container's layout: only its contents are removed.
    static func containerCaches(_ ctx: CleanupContext) -> DiscoverResult {
        let fm = FileManager.default
        let base = ctx.home.appending(path: "Library/Containers")
        guard ctx.hasFullDiskAccess else {
            return fm.fileExists(atPath: base.cleanPath) ? .unavailable(fullDiskAccessRequired) : .items([])
        }
        let running = RunningApps.current()
        var items: [CleanupItem] = []
        for container in (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? [] {
            let bundleID = container.lastPathComponent
            guard !protectedCacheNames.contains(bundleID), bundleID != "com.docker.docker" else { continue }
            let caches = container.appending(path: "Data/Library/Caches", directoryHint: .isDirectory)
            guard let contents = try? fm.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil),
                  !contents.isEmpty else { continue }
            let size = DiskScanner.allocatedSize(of: caches)
            guard size >= 5_000_000 else { continue }
            let isRunning = running.contains(bundleID: bundleID)
            items.append(CleanupItem(id: "container:" + bundleID, name: prettyBundleName(container),
                                     detail: isRunning ? "App ouverte : quittez-la avant de nettoyer" : bundleID,
                                     url: caches, size: size, date: nil, payload: nil,
                                     preselected: !isRunning, removalURLs: contents))
        }
        return .items(items.sorted { ($0.size ?? 0) > ($1.size ?? 0) })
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
            func targets(_ item: CleanupItem) -> [URL] { item.removalURLs ?? item.url.map { [$0] } ?? [] }
            let failures = FileOps.remove(items.flatMap(targets), permanently: permanently)
            report.failures = Array(failures.values)
            succeed(items.filter { item in
                let urls = targets(item)
                return !urls.isEmpty && urls.allSatisfy { failures[$0] == nil }
            })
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
            for item in items {
                let arguments = item.payload == "builder"
                    ? ["builder", "prune", "--force", "--filter", "until=168h"]
                    : ["image", "prune", "--force"]
                let output = Shell.run(docker, arguments)
                if output.succeeded {
                    report.cleanedIDs.insert(item.id)
                    report.cleanedBytes += SizeText.bytes(in: output.stdout, after: "reclaimed space:", base: 1000) ?? 0
                } else {
                    report.failures.append("Docker : \(output.message)")
                }
            }

        case .brewCleanup:
            guard let brew = Shell.find("brew") else {
                report.failures.append("Homebrew : commande « brew » introuvable.")
                break
            }
            let output = Shell.run(brew, ["cleanup", "--prune=30"], environment: CleanupCatalog.brewEnvironment)
            if output.succeeded {
                report.cleanedIDs.formUnion(items.map(\.id))
                let text = output.stdout + output.stderr
                report.cleanedBytes += SizeText.bytes(in: text, after: "has freed approximately", base: 1024)
                    ?? items.reduce(0) { $0 + ($1.size ?? 0) }
            } else {
                report.failures.append("Homebrew : \(output.message)")
            }
        }
        return report
    }
}
