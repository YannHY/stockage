import AppKit
import StockageCore

// What changes the Mac or its settings stays in the app: the command-line tool
// only links StockageCore, so it cannot delete anything.

extension Permissions {
    @MainActor static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension Shell {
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
