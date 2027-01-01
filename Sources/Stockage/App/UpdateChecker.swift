import Foundation
import Observation

/// "1.2", "v1.10.3"…
struct AppVersion: Comparable, CustomStringConvertible {
    private let parts: [Int]

    /// nil for anything but numbers separated by dots, with an optional leading "v".
    init?(_ text: String) {
        let fields = (text.hasPrefix("v") ? text.dropFirst() : text[...]).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { field in
            field.allSatisfy { $0.isASCII && $0.isNumber } ? Int(field) : nil
        }
        guard numbers.count == fields.count else { return nil }
        parts = numbers
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    /// A missing number counts as zero: 1.2 and 1.2.0 are the same version.
    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    private static func differingParts(_ lhs: Self, _ rhs: Self) -> (Int, Int)? {
        (0..<max(lhs.parts.count, rhs.parts.count)).lazy
            .map { (lhs.part($0), rhs.part($0)) }
            .first { $0 != $1 }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { differingParts(lhs, rhs) == nil }
    static func < (lhs: Self, rhs: Self) -> Bool { differingParts(lhs, rhs).map { $0 < $1 } ?? false }
}

/// The app's only network access: asks GitHub for the number of the latest release, and
/// never without the user's consent. It downloads nothing and sends nothing about the Mac.
@MainActor
@Observable
final class UpdateChecker {
    enum Outcome: Equatable {
        case upToDate, available, failed
    }

    /// Opened in the browser. Never taken from the answer.
    static let releasesPage = URL(string: "https://github.com/YannHY/stockage/releases/latest")!

    private enum Key {
        static let automatic = "checksForUpdates"
        static let lastCheck = "lastUpdateCheck"
        static let latest = "latestKnownVersion"
    }

    /// Off until the user turns it on.
    var isAutomatic: Bool {
        didSet { defaults.set(isAutomatic, forKey: Key.automatic) }
    }
    private(set) var isChecking = false
    private var latest: AppVersion?

    let current: AppVersion?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable () async throws -> Data

    init(defaults: UserDefaults = .standard,
         currentVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
         fetch: @escaping @Sendable () async throws -> Data = UpdateChecker.fetchLatestRelease) {
        self.defaults = defaults
        self.fetch = fetch
        current = currentVersion.flatMap(AppVersion.init)
        isAutomatic = defaults.bool(forKey: Key.automatic)
        // Remembered, so that the news stays visible between two daily checks.
        latest = defaults.string(forKey: Key.latest).flatMap(AppVersion.init)
    }

    /// The latest version, when it is newer than this one.
    var available: AppVersion? {
        guard let latest, let current, latest > current else { return nil }
        return latest
    }

    /// At most one request a day, and none unless the user asked for automatic checks.
    /// A failure stays silent.
    func checkAtLaunch(now: Date = .now) async {
        guard isAutomatic else { return }
        if let last = defaults.object(forKey: Key.lastCheck) as? Date, Calendar.current.isDate(last, inSameDayAs: now) { return }
        defaults.set(now, forKey: Key.lastCheck)
        _ = await check()
    }

    func check() async -> Outcome {
        guard current != nil, !isChecking else { return .failed }
        isChecking = true
        defer { isChecking = false }
        guard let data = try? await fetch(), let version = Self.version(from: data) else { return .failed }
        latest = version
        defaults.set(version.description, forKey: Key.latest)
        return available == nil ? .upToDate : .available
    }

    nonisolated static func version(from data: Data) -> AppVersion? {
        struct Release: Decodable { let tag_name: String }
        return (try? JSONDecoder().decode(Release.self, from: data)).flatMap { AppVersion($0.tag_name) }
    }

    nonisolated static var request: URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/YannHY/stockage/releases/latest")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // By default, these two would give the versions of the app and of macOS, and the user's languages.
        request.setValue("Stockage", forHTTPHeaderField: "User-Agent")
        request.setValue("fr", forHTTPHeaderField: "Accept-Language")
        return request
    }

    nonisolated private static func fetchLatestRelease() async throws -> Data {
        // Ephemeral: no cookie or cache is kept on disk.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
