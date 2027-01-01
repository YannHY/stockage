import Foundation
import Testing
@testable import Stockage
@testable import StockageCore

private let gigabyte: Int64 = 1_000_000_000
private let utc = TimeZone(identifier: "UTC")!
private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar
}()
/// 1 June 2026, noon UTC.
private let now = Date(timeIntervalSince1970: 1_780_315_200)

private func snapshot(daysAgo: Int = 0, access: Bool = true, total: Int64 = 0, _ folders: [String: Int64] = [:]) -> FolderSnapshot {
    FolderSnapshot(date: calendar.date(byAdding: .day, value: -daysAgo, to: now)!, hasFullDiskAccess: access,
                   totalSize: total, folders: folders)
}

@Suite struct FolderChangesTests {
    private func grown(_ before: [String: Int64], _ after: [String: Int64]) -> [String: Int64] {
        func total(_ folders: [String: Int64]) -> Int64 { folders.filter { !$0.key.contains("/") }.values.reduce(0, +) }
        let changes = FolderChanges(from: snapshot(daysAgo: 30, total: total(before), before), to: snapshot(total: total(after), after))
        return Dictionary(uniqueKeysWithValues: changes.folders.map { ($0.path, $0.growth) })
    }

    @Test func showsASimpleGrowthAndTheTotal() {
        let changes = FolderChanges(from: snapshot(daysAgo: 30, total: 10 * gigabyte, ["Movies": 4 * gigabyte]),
                                    to: snapshot(total: 9 * gigabyte, ["Movies": 6 * gigabyte]))
        #expect(changes.folders == [.init(path: "Movies", growth: 2 * gigabyte)])
        #expect(changes.totalChange == -gigabyte)
        #expect(changes.since == snapshot(daysAgo: 30).date)
    }

    @Test func doesNotRepeatParents() {
        #expect(grown(["Movies": 5 * gigabyte, "Movies/Montages": gigabyte, "Movies/Montages/Vacances": gigabyte],
                      ["Movies": 17 * gigabyte, "Movies/Montages": 13 * gigabyte, "Movies/Montages/Vacances": 13 * gigabyte])
            == ["Movies/Montages/Vacances": 12 * gigabyte])
    }

    @Test func showsFilesAddedToAParentAndToItsSubfolder() {
        #expect(grown(["Movies": 5 * gigabyte, "Movies/Montages": gigabyte],
                      ["Movies": 10 * gigabyte, "Movies/Montages": 4 * gigabyte])
            == ["Movies": 2 * gigabyte, "Movies/Montages": 3 * gigabyte])
    }

    @Test func gathersSmallGrowthsInTheirParent() {
        let after = Dictionary(uniqueKeysWithValues: (1...3).map { ("Music/\($0)", Int64(300_000_000)) })
        #expect(grown([:], after.merging(["Music": 900_000_000]) { $1 }) == ["Music": 900_000_000])
    }

    @Test func findsAGrowthHiddenByADrop() {
        #expect(grown(["Documents": 10 * gigabyte, "Documents/A": 2 * gigabyte, "Documents/B": 8 * gigabyte],
                      ["Documents": 10 * gigabyte, "Documents/A": 7 * gigabyte, "Documents/B": 3 * gigabyte])
            == ["Documents/A": 5 * gigabyte])
    }

    @Test func countsANewFolderFromZero() {
        #expect(grown([:], ["Nouveau": gigabyte]) == ["Nouveau": gigabyte])
    }

    @Test func showsFilesAddedDirectlyToTheHomeFolder() {
        let changes = FolderChanges(from: snapshot(daysAgo: 1, total: gigabyte), to: snapshot(total: 3 * gigabyte))
        #expect(changes.folders == [.init(path: "", growth: 2 * gigabyte)])
    }

    @Test func ignoresSmallGrowthsAndKeepsTheFiveLargest() {
        #expect(grown(["A": gigabyte], ["A": gigabyte + 499_999_999]).isEmpty)
        #expect(grown(["A": gigabyte], ["A": gigabyte + 500_000_000]) == ["A": 500_000_000])
        let after = Dictionary(uniqueKeysWithValues: (1...7).map { ("\($0)", Int64($0) * gigabyte) })
        #expect(Set(grown([:], after).keys) == ["3", "4", "5", "6", "7"])
    }

    @Test func describesDatesAndSigns() {
        func title(_ month: Int, _ day: Int) -> String {
            let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
            let old = FolderSnapshot(date: date, hasFullDiskAccess: true, totalSize: 0, folders: [:])
            return FolderChanges(from: old, to: old).title
        }
        #expect(title(3, 3) == "Depuis le 3 mars")
        #expect(title(3, 1) == "Depuis le 1er mars")
        #expect((2 * gigabyte).signedBytes == "+ " + (2 * gigabyte).bytes)
        #expect((-2 * gigabyte).signedBytes == "- " + (2 * gigabyte).bytes)
        #expect(Int64(0).signedBytes == Int64(0).bytes)
    }
}

@Suite struct FolderSnapshotTests {
    private func folder(_ name: String, _ children: [FileNode]) -> FileNode {
        FileNode(name: name, kind: .directory, size: children.reduce(0) { $0 + $1.size }, modified: nil,
                 itemCount: children.count, children: children)
    }
    private func file(_ name: String, _ size: Int64) -> FileNode {
        FileNode(name: name, kind: .file, size: size, modified: nil, itemCount: 1)
    }

    @Test func keepsBigFoldersOnlyAndPackagesWhole() {
        let tree = folder("/maison", [
            folder("Pictures", [folder("Photos.photoslibrary", [folder("originals", [file("a.heic", gigabyte)])])]),
            folder("Projet 1.2", [folder("Rendus", [file("b.mov", 50_000_000)]), folder("Notes", [file("c.txt", 49_999_999)])]),
            file("d.dmg", gigabyte),
        ])
        let result = FolderSnapshot(tree: tree, date: now, hasFullDiskAccess: false)
        #expect(result.folders == ["Pictures": gigabyte, "Pictures/Photos.photoslibrary": gigabyte,
                                   "Projet 1.2": 99_999_999, "Projet 1.2/Rendus": 50_000_000])
        #expect(result.totalSize == tree.size && !result.hasFullDiskAccess)
    }

    @Test func readsItsOwnFormatOnly() throws {
        let original = snapshot(total: 5, ["Été/Montages": 3])
        let data = try original.encoded()
        #expect(FolderSnapshot.decode(data) == original)
        let text = String(decoding: data, as: UTF8.self)
        #expect(FolderSnapshot.decode(Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)) == nil)
        #expect(FolderSnapshot.decode(Data(text.replacingOccurrences(of: "\"totalSize\":5", with: "\"totalSize\":-5").utf8)) == nil)
        #expect(FolderSnapshot.decode(Data("pas un relevé".utf8)) == nil)
    }

    @Test func comparesWithTheClosestToThirtyDaysAgo() {
        let today = snapshot()
        func age(_ days: [Int]) -> Date? {
            today.reference(among: days.map { snapshot(daysAgo: $0) }, calendar: calendar)?.date
        }
        #expect(age([1, 12, 28, 45, 80]) == snapshot(daysAgo: 28).date)
        #expect(age([1, 2]) == snapshot(daysAgo: 2).date)
        #expect(age([0]) == nil)
        #expect(age([]) == nil)
    }

    @Test func comparesOnlyWithTheSameDiskAccess() {
        let others = [snapshot(daysAgo: 30, access: false), snapshot(daysAgo: 3)]
        #expect(snapshot().reference(among: others, calendar: calendar)?.date == others[1].date)
        #expect(snapshot().reference(among: [others[0]], calendar: calendar) == nil)
    }
}

@Suite struct SnapshotStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: "stockage-releves-\(UUID().uuidString)")
    private var store: SnapshotStore { SnapshotStore(directory: directory, timeZone: utc) }
    private func names() -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.cleanPath)) ?? [])
    }
    private func permissions(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.cleanPath)[.posixPermissions] as? Int
    }

    @Test func keepsOnePrivateSnapshotPerDay() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await store.record(snapshot(daysAgo: 1, total: 1)) == nil)
        #expect(await store.record(snapshot(total: 2)) == snapshot(daysAgo: 1, total: 1))
        #expect(await store.record(snapshot(total: 3)) == snapshot(daysAgo: 1, total: 1))
        #expect(names() == ["releve-2026-05-31.json", "releve-2026-06-01.json"])
        let today = directory.appending(path: "releve-2026-06-01.json")
        #expect(FolderSnapshot.decode(try Data(contentsOf: today))?.totalSize == 3)
        #expect(try permissions(directory) == 0o700)
        #expect(try permissions(today) == 0o600)
    }

    @Test func ignoresAnUnreadableSnapshot() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await store.record(snapshot(daysAgo: 2))
        try Data("abîmé".utf8).write(to: directory.appending(path: "releve-2026-05-02.json"))
        #expect(await store.record(snapshot())?.date == snapshot(daysAgo: 2).date)
    }

    @Test func saysWhenSnapshotsCannotBeErased() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // No folder yet: nothing to erase.
        #expect(await store.eraseAll())
        _ = await store.record(snapshot())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.cleanPath)
        let erased = await store.eraseAll()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.cleanPath)
        #expect(!erased)
        #expect(names().count == 1)
    }

    /// Deletes for real, but only inside this test's temporary folder.
    @Test func deletesItsOwnSnapshotsAndNothingElse() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        for age in [91, 90, 10] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let day = snapshot(daysAgo: age).date.formatted(.iso8601.year().month().day())
            try snapshot(daysAgo: age).encoded().write(to: directory.appending(path: "releve-\(day).json"))
        }
        let folder = directory.appending(path: "releve-2020-01-01.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appending(path: "contenu.txt"))
        let target = directory.appending(path: "notes.txt")
        try Data("a".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: directory.appending(path: "releve-2020-01-02.json"), withDestinationURL: target)
        try Data("a".utf8).write(to: directory.appending(path: "releve-2020-01-03.json.bak"))
        let others: Set<String> = ["releve-2020-01-01.json", "releve-2020-01-02.json", "releve-2020-01-03.json.bak", "notes.txt"]

        #expect(await store.record(snapshot()) != nil)
        #expect(names() == others.union(["releve-2026-03-03.json", "releve-2026-05-22.json", "releve-2026-06-01.json"]))
        #expect(await store.eraseAll())
        #expect(names() == others)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "contenu.txt").cleanPath))
    }
}
