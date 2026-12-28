import AppKit
import Foundation

struct VolumeInfo: Sendable, Equatable {
    var name: String
    var total: Int64
    /// Truly free right now.
    var available: Int64
    /// Free once macOS drops purgeable data (caches, local snapshots, iCloud copies…).
    var availableForImportantUsage: Int64

    var purgeable: Int64 { max(0, availableForImportantUsage - available) }
    /// What Finder and System Settings call "used": purgeable data counts as available.
    var used: Int64 { max(0, total - availableForImportantUsage) }
    /// Everything physically on the disk right now, purgeable data included.
    var occupied: Int64 { max(0, total - available) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static func read(_ url: URL = URL(filePath: "/")) -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys), let total = values.volumeTotalCapacity else { return nil }
        let available = Int64(values.volumeAvailableCapacity ?? 0)
        let important = values.volumeAvailableCapacityForImportantUsage ?? available
        return VolumeInfo(name: values.volumeLocalizedName ?? "Macintosh HD", total: Int64(total),
                          available: available, availableForImportantUsage: max(important, available))
    }
}

enum Permissions {
    /// Full Disk Access cannot be queried directly: probe files that only
    /// FDA-granted apps can open. Opening them never triggers a prompt.
    static var hasFullDiskAccess: Bool {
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

    @MainActor static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum Shell {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
        var succeeded: Bool { status == 0 }
        var message: String {
            let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : text
        }
    }

    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:]) -> Output {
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
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData, as: UTF8.self))
    }

    /// Locates a command-line tool outside of the app's minimal PATH.
    static func find(_ tool: String) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
                    "/Applications/Docker.app/Contents/Resources/bin"]
        return dirs.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func appleScript(_ source: String) -> Output {
        run("/usr/bin/osascript", ["-e", source])
    }

    /// Runs a shell command after the standard macOS administrator prompt.
    static func runAsAdministrator(_ command: String) -> Output {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return appleScript("do shell script \"\(escaped)\" with administrator privileges")
    }
}

/// Apps open right now: their caches are left unselected, as deleting files
/// under a running app can make it misbehave.
struct RunningApps: Sendable {
    let bundleIDs: Set<String>
    /// Normalized app names, bundle names and last bundle-ID components:
    /// "T3 Code (Beta)", "com.t3tools.t3code" → "t3codebeta", "t3code".
    let keys: Set<String>

    static func current() -> RunningApps {
        let apps = NSWorkspace.shared.runningApplications
        var keys: Set<String> = []
        for app in apps {
            let candidates = [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
                              app.bundleIdentifier?.split(separator: ".").last.map(String.init)]
            keys.formUnion(candidates.compactMap { $0.map(normalize) }.filter { $0.count >= 4 })
        }
        return RunningApps(bundleIDs: Set(apps.compactMap(\.bundleIdentifier).map { $0.lowercased() }), keys: keys)
    }

    static func normalize(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    func contains(bundleID: String) -> Bool { bundleIDs.contains(bundleID.lowercased()) }

    /// Loose on purpose: a false match only leaves a cache unselected.
    /// "t3code-v2" matches T3 Code, "Google" matches Google Chrome.
    func matches(folder: String) -> Bool {
        let name = Self.normalize(folder)
        guard name.count >= 4 else { return keys.contains(name) }
        return keys.contains { $0 == name || name.hasPrefix($0) || $0.hasPrefix(name) }
    }
}

/// Per-user temporary folders under /var/folders.
enum DarwinDirectory {
    static var cache: URL? { read(_CS_DARWIN_USER_CACHE_DIR) }
    static var user: URL? { read(_CS_DARWIN_USER_DIR) }

    private static func read(_ name: Int32) -> URL? {
        let length = confstr(name, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(name, &buffer, length) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}

enum SizeText {
    /// Reads the first size after `marker` in command output, such as
    /// "would free approximately 634.2MB" (Homebrew) or "reclaimed space: 1.2GB" (Docker).
    static func bytes(in text: String, after marker: String, base: Double) -> Int64? {
        guard let range = text.range(of: marker, options: .caseInsensitive) else { return nil }
        return parse(String(text[range.upperBound...]), base: base)
    }

    static func parse(_ text: String, base: Double) -> Int64? {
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

enum FileOps {
    /// Returns the items that failed, with a readable reason.
    static func remove(_ urls: [URL], permanently: Bool) -> [URL: String] {
        var failures: [URL: String] = [:]
        for url in urls {
            do {
                if permanently {
                    try FileManager.default.removeItem(at: url)
                } else {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            } catch {
                failures[url] = "\(url.lastPathComponent) : \(error.localizedDescription)"
            }
        }
        return failures
    }

    @MainActor static func reveal(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @MainActor static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    @MainActor static func copyPaths(_ urls: [URL]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.cleanPath).joined(separator: "\n"), forType: .string)
    }
}

@MainActor
enum IconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(forPath path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 32, height: 32)
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
