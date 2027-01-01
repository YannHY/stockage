import Foundation
import StockageCore

/// Runs a cleanup action off the main thread.
enum CleanupExecutor {
    struct Report: Sendable {
        var cleanedIDs: Set<String> = []
        /// Moved to the Trash: still on the disk.
        var trashedBytes: Int64 = 0
        /// Gone for good. Sizes macOS does not tell, such as snapshots, are not counted.
        var deletedBytes: Int64 = 0
        var failures: [String] = []
        var usedTrash = false

        mutating func merge(_ other: Report) {
            cleanedIDs.formUnion(other.cleanedIDs)
            trashedBytes += other.trashedBytes
            deletedBytes += other.deletedBytes
            failures += other.failures
            usedTrash = usedTrash || other.usedTrash
        }

        /// `freed` is how much the available space of the disk has grown.
        func summary(freed: Int64) -> String {
            var lines: [String] = []
            if usedTrash {
                lines.append("\(trashedBytes.bytes) déplacés vers la corbeille. Videz-la pour récupérer cet espace.")
                if deletedBytes > 0 { lines.append("\(deletedBytes.bytes) supprimés définitivement.") }
            }
            if freed > 0 {
                lines.append("Espace disque récupéré : \(freed.bytes).")
            }
            if !failures.isEmpty {
                lines.append("Non nettoyés :\n" + failures.prefix(12).joined(separator: "\n"))
                let others = failures.count - 12
                if others > 0 { lines.append("… et \(others) autre\(others > 1 ? "s" : "").") }
            }
            if lines.isEmpty {
                let count = cleanedIDs.count
                lines.append("\(count) élément\(count > 1 ? "s" : "") nettoyé\(count > 1 ? "s" : "").")
            }
            return lines.joined(separator: "\n\n")
        }
    }

    static func run(_ action: CleanupAction, items: [CleanupItem], permanently: Bool) -> Report {
        var report = Report()
        let toTrash = !permanently && !action.isAlwaysPermanent
        func succeed(_ list: [CleanupItem]) {
            for item in list {
                report.cleanedIDs.insert(item.id)
                if toTrash { report.trashedBytes += item.size ?? 0 } else { report.deletedBytes += item.size ?? 0 }
            }
            if toTrash, !list.isEmpty { report.usedTrash = true }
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
            let output = Shell.runAsAdministrator(snapshotCommand(items.compactMap(\.payload)))
            if output.succeeded {
                let failed = failedSnapshots(in: output.stdout)
                succeed(items.filter { !failed.contains($0.payload ?? "") })
                report.failures += items.filter { failed.contains($0.payload ?? "") }.map { "\($0.name) : non supprimé par macOS." }
            } else {
                report.failures.append("Instantanés : \(output.message)")
            }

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
                    report.deletedBytes += SizeText.bytes(in: output.stdout, after: "reclaimed space:", base: 1000) ?? 0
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
                report.deletedBytes += SizeText.bytes(in: text, after: "has freed approximately", base: 1024)
                    ?? items.reduce(0) { $0 + ($1.size ?? 0) }
            } else {
                report.failures.append("Homebrew : \(output.message)")
            }
        }
        return report
    }

    // MARK: Snapshots

    private static let snapshotFailure = "stockage-echec "

    /// One command for a single password prompt. Each failure is printed, since
    /// the exit status would only tell about the last snapshot.
    static func snapshotCommand(_ stamps: [String], tool: String = "/usr/bin/tmutil") -> String {
        stamps.map { "\(tool) deletelocalsnapshots \($0) || echo \(snapshotFailure)\($0)" }.joined(separator: "; ")
    }

    /// AppleScript turns line feeds into carriage returns.
    static func failedSnapshots(in output: String) -> Set<String> {
        Set(output.split(whereSeparator: \.isNewline).filter { $0.hasPrefix(snapshotFailure) }
            .map { String($0.dropFirst(snapshotFailure.count)) })
    }
}
