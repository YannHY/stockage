import Foundation
import StockageCore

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
