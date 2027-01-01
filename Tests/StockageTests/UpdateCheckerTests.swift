import Foundation
import os
import Testing
@testable import Stockage

/// Made-up answers only: no test reaches the network.
@Suite struct AppVersionTests {
    @Test(arguments: [("1.1.1", "1.2"), ("1.9", "1.10"), ("v1.1.1", "v1.1.2"), ("1.2", "1.2.1"), ("1.9.9", "2")])
    func ordersVersions(_ older: String, _ newer: String) throws {
        let older = try #require(AppVersion(older)), newer = try #require(AppVersion(newer))
        #expect(older < newer)
        #expect(!(newer < older) && older != newer)
    }

    @Test func missingNumbersCountAsZero() throws {
        let short = try #require(AppVersion("1.2")), long = try #require(AppVersion("v1.2.0"))
        #expect(short == long)
        #expect(!(short < long) && !(long < short))
    }

    @Test(arguments: ["", "v", "1.", ".1", "1..2", "1.2-beta", "-1.2", "+1", "version 2", "99999999999999999999"])
    func rejectsAnythingElse(_ text: String) {
        #expect(AppVersion(text) == nil)
    }
}

@MainActor
@Suite struct UpdateCheckerTests {
    /// Preferences kept in a temporary folder, and a count of the requests the app would have made.
    private final class Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stockage-test-\(UUID().uuidString)")
        let defaults: UserDefaults
        let requests = OSAllocatedUnfairLock(initialState: 0)

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defaults = try #require(UserDefaults(suiteName: folder.appending(path: "reglages").path(percentEncoded: false)))
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        @MainActor func checker(current: String? = "1.1.1", answer: String?) -> UpdateChecker {
            UpdateChecker(defaults: defaults, currentVersion: current) { [requests] in
                requests.withLock { $0 += 1 }
                guard let answer else { throw URLError(.notConnectedToInternet) }
                return Data(answer.utf8)
            }
        }
    }

    private let newer = #"{"tag_name": "v1.2", "name": "Stockage 1.2", "draft": false}"#

    @Test func makesNoRequestUntilTurnedOn() async throws {
        let fixture = try Fixture()
        let checker = fixture.checker(answer: newer)
        #expect(!checker.isAutomatic)
        await checker.checkAtLaunch()
        #expect(fixture.requests.withLock { $0 } == 0)
        #expect(checker.available == nil)
    }

    @Test func checksOnceADayAndRemembersTheAnswer() async throws {
        let fixture = try Fixture()
        let noon = try Date("2026-03-03T12:00:00Z", strategy: .iso8601)
        let first = fixture.checker(answer: newer)
        first.isAutomatic = true
        await first.checkAtLaunch(now: noon)
        #expect(first.available == AppVersion("1.2"))

        let sameDay = fixture.checker(answer: newer)
        #expect(sameDay.isAutomatic)
        await sameDay.checkAtLaunch(now: noon)
        #expect(fixture.requests.withLock { $0 } == 1)
        #expect(sameDay.available == AppVersion("1.2"))

        await sameDay.checkAtLaunch(now: noon.addingTimeInterval(2 * 86_400))
        #expect(fixture.requests.withLock { $0 } == 2)

        // Once updated, the remembered version is no longer news.
        #expect(fixture.checker(current: "1.2", answer: newer).available == nil)
    }

    @Test func answersWhenAskedEvenIfTurnedOff() async throws {
        let fixture = try Fixture()
        #expect(await fixture.checker(answer: newer).check() == .available)
        #expect(await fixture.checker(current: "1.2.0", answer: newer).check() == .upToDate)
        #expect(await fixture.checker(current: "1.3", answer: newer).check() == .upToDate)
    }

    @Test(arguments: [nil, "", "{}", #"{"tag_name": "prochaine"}"#])
    func reportsFailures(_ answer: String?) async throws {
        let checker = try Fixture().checker(answer: answer)
        #expect(await checker.check() == .failed)
        #expect(checker.available == nil && !checker.isChecking)
    }

    @Test func requestSaysNothingAboutTheMac() {
        let request = UpdateChecker.request
        #expect(request.url?.absoluteString == "https://api.github.com/repos/YannHY/stockage/releases/latest")
        #expect(request.allHTTPHeaderFields == ["Accept": "application/vnd.github+json", "User-Agent": "Stockage",
                                                "Accept-Language": "fr"])
        #expect(request.httpBody == nil)
    }
}
