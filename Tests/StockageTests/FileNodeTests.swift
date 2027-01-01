import Testing
@testable import StockageCore

/// In-memory trees only: nothing is read from or removed on disk.
@Suite struct FileNodeTests {
    private let megabyte: Int64 = 1_000_000

    private func file(_ name: String, megabytes: Int64) -> FileNode {
        FileNode(name: name, kind: .file, size: megabytes * megabyte, modified: nil, itemCount: 1)
    }

    private func smallFiles(megabytes: Int64) -> FileNode {
        FileNode(name: "", kind: .others, size: megabytes * megabyte, modified: nil, itemCount: 5)
    }

    /// Children must be given biggest first, as the scanner does.
    private func folder(_ name: String, _ children: [FileNode]) -> FileNode {
        FileNode(name: name, kind: .directory, size: children.reduce(0) { $0 + $1.size }, modified: nil,
                 itemCount: children.reduce(0) { $0 + $1.itemCount }, children: children)
    }

    @Test func removingAFileKeepsOtherLargeFilesListed() {
        let removed = file("a.mov", megabytes: 900)
        let a = folder("A", [removed, smallFiles(megabytes: 10)])
        let b = folder("B", [file("b.mov", megabytes: 500)])
        let root = folder("/exemple", [a, b])
        #expect(Set(root.files(minSize: 100 * megabyte).map(\.name)) == ["a.mov", "b.mov"])

        a.remove(removed)

        #expect(root.files(minSize: 100 * megabyte).map(\.name) == ["b.mov"])
        #expect(root.children.map(\.name) == ["B", "A"])
        #expect(root.size == 510 * megabyte)
        #expect(root.itemCount == 6)
    }

    @Test func removingADeeplyNestedFileReordersEveryLevel() {
        let removed = file("a.mov", megabytes: 900)
        let deep = folder("deep", [removed, smallFiles(megabytes: 10)])
        let middle = folder("middle", [deep, folder("sibling", [file("c.mov", megabytes: 200)])])
        let a = folder("A", [middle])
        let b = folder("B", [file("b.mov", megabytes: 500)])
        let root = folder("/exemple", [a, b])

        deep.remove(removed)

        #expect(Set(root.files(minSize: 100 * megabyte).map(\.name)) == ["b.mov", "c.mov"])
        #expect(middle.children.map(\.name) == ["sibling", "deep"])
        #expect(root.children.map(\.name) == ["B", "A"])
        #expect(root.size == 710 * megabyte)
        #expect(root.itemCount == 7)
    }
}
