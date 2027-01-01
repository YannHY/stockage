import Foundation
import StockageCore

/// Keeps one folder snapshot per day, in a folder only the user can read.
/// The only files it ever deletes are its own snapshots, recognized by their name.
actor SnapshotStore {
    /// Snapshots older than this many days are deleted.
    static let lifetime = 90

    private let directory: URL
    private let calendar: Calendar

    /// Not in Caches, which the app offers to clean.
    init(directory: URL = .applicationSupportDirectory.appending(path: "Stockage", directoryHint: .isDirectory),
         timeZone: TimeZone = .current) {
        self.directory = directory
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    /// Saves today's snapshot over an earlier one of the same day, and returns the one to compare it with.
    /// A failure only means there will be less to compare: it must not get in the way of the scan.
    func record(_ snapshot: FolderSnapshot) -> FolderSnapshot? {
        if let limit = calendar.date(byAdding: .day, value: -Self.lifetime, to: calendar.startOfDay(for: snapshot.date)) {
            for file in (try? files()) ?? [] where file.day < limit { Self.delete(file.url) }
        }
        let saved = ((try? files()) ?? []).compactMap { file in (try? Data(contentsOf: file.url)).flatMap(FolderSnapshot.decode) }
        let reference = snapshot.reference(among: saved, calendar: calendar)
        try? save(snapshot)
        return reference
    }

    /// Returns false when some snapshots could not be deleted.
    func eraseAll() -> Bool {
        guard let files = try? files() else { return false }
        return files.reduce(true) { Self.delete($1.url) && $0 }
    }

    // MARK: Files

    private var dayStyle: Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
    }

    private func save(_ snapshot: FolderSnapshot) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.cleanPath)
        let url = directory.appending(path: "releve-\(snapshot.date.formatted(dayStyle)).json", directoryHint: .notDirectory)
        try snapshot.encoded().write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.cleanPath)
    }

    /// Regular files named "releve-2026-03-03.json"; anything else in the folder is ignored.
    /// Throws when the folder cannot be read, which is not the same as holding nothing.
    private func files() throws -> [(url: URL, day: Date)] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return urls.compactMap { url in
            guard let match = url.lastPathComponent.wholeMatch(of: #/releve-([0-9]{4}-[0-9]{2}-[0-9]{2})\.json/#),
                  let day = try? dayStyle.parse(String(match.1)),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            return (url, day)
        }
    }

    /// unlink, unlike removeItem, can never delete a folder and its contents.
    @discardableResult
    private static func delete(_ url: URL) -> Bool { unlink(url.cleanPath) == 0 }
}
