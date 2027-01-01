import AppKit
import Foundation
import os

package struct VolumeInfo: Sendable, Equatable {
    package var name: String
    package var total: Int64
    /// Truly free right now.
    package var available: Int64
    /// Free once macOS drops purgeable data (caches, local snapshots, iCloud copies…).
    package var availableForImportantUsage: Int64

    package var purgeable: Int64 { max(0, availableForImportantUsage - available) }
    /// What Finder and System Settings call "used": purgeable data counts as available.
    package var used: Int64 { max(0, total - availableForImportantUsage) }
    /// Everything physically on the disk right now, purgeable data included.
    package var occupied: Int64 { max(0, total - available) }
    package var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    package static func read(_ url: URL = URL(filePath: "/")) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys), let total = values.volumeTotalCapacity else { return nil }
        let available = Int64(values.volumeAvailableCapacity ?? 0)
        let important = values.volumeAvailableCapacityForImportantUsage ?? available
        return VolumeInfo(name: values.volumeLocalizedName ?? "Macintosh HD", total: Int64(total),
                          available: available, availableForImportantUsage: max(important, available))
    }
}

package enum Permissions {
    /// Full Disk Access cannot be queried directly: probe files that only
    /// FDA-granted apps can open. Opening them never triggers a prompt.
    package static var hasFullDiskAccess: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.cleanPath
        let probes = [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist",
        ]
        for probe in probes {
            let fd = open(probe, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
        }
        return false
    }
}

package enum Shell {
    package struct Output: Sendable {
        package let status: Int32
        package let stdout: String
        package let stderr: String
        package var succeeded: Bool { status == 0 }
        package var message: String {
            let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : text
        }
    }

    package static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) -> Output {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return Output(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        // Both pipes must be drained at once: a tool blocks as soon as one is full.
        let errHandle = err.fileHandleForReading
        let errBox = OSAllocatedUnfairLock(initialState: Data())
        let errDone = DispatchSemaphore(value: 0)
        let reader = Thread {
            let data = errHandle.readDataToEndOfFile()
            errBox.withLock { $0 = data }
            errDone.signal()
        }
        reader.start()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        let errData = errBox.withLock { $0 }
        process.waitUntilExit()
        return Output(status: process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData, as: UTF8.self))
    }

    /// Locates a command-line tool outside of the app's minimal PATH.
    package static func find(_ tool: String) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
                    "/Applications/Docker.app/Contents/Resources/bin"]
        return dirs.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// What tells which app some caches belong to.
package struct AppReference: Sendable, Hashable {
    package var bundleID: String?
    /// Names to compare loosely with the open apps.
    package var folders: [String] = []
}

/// Apps open right now: their caches are left unselected, as deleting files
/// under a running app can make it misbehave.
package struct RunningApps: Sendable {
    package let bundleIDs: Set<String>
    /// Normalized app names, bundle names and last bundle-ID components:
    /// "T3 Code (Beta)", "com.t3tools.t3code" → "t3codebeta", "t3code".
    package let keys: Set<String>

    package static func current() -> RunningApps {
        // NSWorkspace.runningApplications never changes in a process without an
        // interface, such as the MCP server: ask about each process instead.
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        let apps = pids.prefix(Int(max(0, count))).compactMap(NSRunningApplication.init(processIdentifier:))
        let names = apps.flatMap { app in
            [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
             app.bundleIdentifier?.split(separator: ".").last.map(String.init)].compactMap { $0 }
        }
        return RunningApps(bundleIDs: Set(apps.compactMap(\.bundleIdentifier).map { $0.lowercased() }), keys: keys(for: names))
    }

    /// Short names are kept too: `matches` only compares them as a whole.
    static func keys(for names: [String]) -> Set<String> {
        Set(names.map(normalize).filter { !$0.isEmpty })
    }

    package static func normalize(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    package func contains(bundleID: String) -> Bool { bundleIDs.contains(bundleID.lowercased()) }

    package func isOpen(_ app: AppReference) -> Bool {
        app.bundleID.map(contains) == true || app.folders.contains(where: matches)
    }

    /// Loose on purpose: a false match only leaves a cache unselected.
    /// "t3code-v2" matches T3 Code, "Google" matches Google Chrome.
    /// Under 4 characters, only the same name matches: "Arc" is not "Archives".
    package func matches(folder: String) -> Bool {
        let name = Self.normalize(folder)
        guard name.count >= 4 else { return keys.contains(name) }
        return keys.contains { $0 == name || ($0.count >= 4 && name.hasPrefix($0)) || $0.hasPrefix(name) }
    }
}

/// Per-user temporary folders under /var/folders.
package enum DarwinDirectory {
    package static var cache: URL? { read(_CS_DARWIN_USER_CACHE_DIR) }
    package static var user: URL? { read(_CS_DARWIN_USER_DIR) }

    private static func read(_ name: Int32) -> URL? {
        let length = confstr(name, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(name, &buffer, length) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}

package enum SizeText {
    /// Reads the first size after `marker` in command output, such as
    /// "would free approximately 634.2MB" (Homebrew) or "reclaimed space: 1.2GB" (Docker).
    package static func bytes(in text: String, after marker: String, base: Double) -> Int64? {
        guard let range = text.range(of: marker, options: .caseInsensitive) else { return nil }
        return parse(String(text[range.upperBound...]), base: base)
    }

    package static func parse(_ text: String, base: Double) -> Int64? {
        guard let match = text.firstMatch(of: #/([0-9]+(?:[.,][0-9]+)?)\s*([kKMGT]?)i?B/#),
              let value = Double(match.1.replacingOccurrences(of: ",", with: ".")) else { return nil }
        let exponent: Double = switch match.2.uppercased() {
        case "K": 1
        case "M": 2
        case "G": 3
        case "T": 4
        default: 0
        }
        return Int64(value * pow(base, exponent))
    }
}
