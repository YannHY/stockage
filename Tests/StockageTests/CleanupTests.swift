import Foundation
import Synchronization
import Testing
@testable import Stockage
@testable import StockageCore

/// Stands in for CleanupExecutor: notes what it is asked and never touches a file.
private final class FakeExecutor: Sendable {
    private struct State {
        var calls: [[String]] = []
        var isOpen = false
    }
    private let state = Mutex(State())

    var calls: [[String]] { state.withLock { $0.calls } }
    func letGo() { state.withLock { $0.isOpen = true } }

    /// Each call waits for `letGo`.
    func run(_ items: [CleanupItem]) -> CleanupExecutor.Report {
        state.withLock { $0.calls.append(items.map(\.id)) }
        while !state.withLock({ $0.isOpen }) { usleep(1_000) }
        return CleanupExecutor.Report(cleanedIDs: Set(items.map(\.id)))
    }
}

/// None of these items has a file: nothing here could delete anything.
@MainActor
@Suite struct CleanupModelTests {
    private let fake = FakeExecutor()

    private func makeModel(running: RunningApps = RunningApps(bundleIDs: [], keys: [])) -> CleanupModel {
        CleanupModel(execute: { [fake] _, items, _ in fake.run(items) }, runningApps: { running })
    }

    @discardableResult
    private func add(_ id: String, to category: String, of model: CleanupModel, size: Int64 = 1,
                     selected: Bool = true, closedApp: AppReference? = nil) -> CleanupItem {
        let item = CleanupItem(id: id, name: id, size: size, preselected: false, closedApp: closedApp)
        model.states[category] = .ready(model.states[category, default: .idle].items + [item])
        model.setSelected(item, selected)
        return item
    }

    @Test func cleansOnlyWhatWasConfirmed() async throws {
        let model = makeModel()
        add("confirme", to: "app-caches", of: model)
        let late = add("tardif", to: "old-downloads", of: model, selected: false)
        let cleaning = Task { [plan = model.plan] in await model.clean(plan, permanently: true) }
        while fake.calls.isEmpty { try await Task.sleep(for: .milliseconds(1)) }

        model.setSelected(late, true)
        // Neither a new search nor a second cleanup may start meanwhile.
        model.analyze(CleanupContext(home: URL(filePath: "/inexistant"), hasFullDiskAccess: false))
        #expect(!model.isAnalyzing)
        #expect(await model.clean(model.plan, permanently: true).cleanedIDs.isEmpty)

        fake.letGo()
        #expect(await cleaning.value.cleanedIDs == ["confirme"])
        #expect(fake.calls == [["confirme"]])
        #expect(!model.isCleaning)
        #expect(model.states["app-caches"]?.items.isEmpty == true)
        #expect(model.states["old-downloads"]?.items.map(\.id) == ["tardif"])
    }

    @Test func emptiesTheTrashBeforeMovingAnythingThere() async {
        let model = makeModel()
        add("cache", to: "app-caches", of: model)
        add("corbeille", to: "trash", of: model)
        add("ancien", to: "old-downloads", of: model)
        fake.letGo()
        _ = await model.clean(model.plan, permanently: false)
        #expect(fake.calls == [["corbeille"], ["cache"], ["ancien"]])
    }

    @Test func sparesAnAppOpenedSinceTheSearch() async {
        let model = makeModel(running: RunningApps(bundleIDs: ["com.exemple.ouverte"], keys: []))
        add("ouverte", to: "app-caches", of: model, closedApp: AppReference(bundleID: "com.exemple.ouverte"))
        add("fermee", to: "app-caches", of: model, closedApp: AppReference(bundleID: "com.exemple.fermee"))
        // Already open during the search: the user chose it knowingly.
        add("choisie", to: "app-caches", of: model)
        fake.letGo()
        let report = await model.clean(model.plan, permanently: true)
        #expect(fake.calls == [["fermee", "choisie"]])
        #expect(report.failures.count == 1 && report.failures[0].hasPrefix("ouverte : "))
    }

    @Test func onlySafeCategoriesCountAsSafe() {
        let model = makeModel()
        add("sauvegarde", to: "ios-backups", of: model, size: 2_000)
        #expect(model.safeSelectedSize == 0)
        add("cache", to: "app-caches", of: model, size: 30)
        #expect(model.safeSelectedSize == 30)
        #expect(model.selectedSize == 2_030)
    }

    @Test func confirmationNamesWhatIsPermanent() {
        let model = makeModel()
        add("cache", to: "app-caches", of: model)
        #expect(model.plan.hasRemovableItems)
        #expect(!model.plan.message.contains("définitive"))
        add("brew", to: "homebrew", of: model)
        #expect(model.plan.count == 2)
        #expect(model.plan.message.hasSuffix("Suppression définitive dans tous les cas : Homebrew."))
    }
}

@Suite struct CleanupReportTests {
    @Test func separatesTheTrashFromWhatIsGone() {
        var report = CleanupExecutor.Report(cleanedIDs: ["a"], trashedBytes: 10_000_000, usedTrash: true)
        report.merge(.init(cleanedIDs: ["b"], deletedBytes: 50_000_000))
        let text = report.summary(freed: 0)
        #expect(text.contains("\(Int64(10_000_000).bytes) déplacés vers la corbeille"))
        #expect(text.contains("\(Int64(50_000_000).bytes) supprimés définitivement"))
    }

    /// The item has no file, so nothing is removed.
    @Test func doesNotMentionTheTrashWhenNothingWentThere() {
        let item = CleanupItem(id: "a", name: "a", size: 10, preselected: false)
        let report = CleanupExecutor.run(.removeItems, items: [item], permanently: false)
        #expect(report.cleanedIDs.isEmpty && !report.usedTrash)
        #expect(!report.summary(freed: 0).contains("corbeille"))
    }

    /// Runs a fake tool, never tmutil.
    @Test func tellsWhichSnapshotFailed() throws {
        let tool = FileManager.default.temporaryDirectory.appending(path: "stockage-outil-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tool) }
        try Data("#!/bin/sh\n[ \"$1 $2\" != 'deletelocalsnapshots 2026-01-01-000000' ]\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.cleanPath)
        let command = CleanupExecutor.snapshotCommand(["2026-01-01-000000", "2026-01-02-000000"], tool: tool.cleanPath)
        let output = Shell.run("/bin/sh", ["-c", command])
        #expect(output.succeeded)
        #expect(CleanupExecutor.failedSnapshots(in: output.stdout) == ["2026-01-01-000000"])
        #expect(CleanupExecutor.failedSnapshots(in: "a\rstockage-echec b\rc") == ["b"])
    }
}
