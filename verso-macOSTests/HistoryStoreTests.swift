import Foundation
import Testing
@testable import Verso

struct HistoryStoreTests {
    private func cleanup(_ root: URL) {
        try? FileManager.default.removeItem(at: HistoryStore.directory(ProjectRegistry.canonicalPath(root.path)))
    }

    @Test func wholeProjectRestoreIncludesImagesAndRemovesNewTrackedFiles() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "one")
        let image = folder.url.appendingPathComponent("figure.png")
        try Data([1, 2, 3]).write(to: image)
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))

        try folder.write("main.tex", "two")
        try Data([9]).write(to: image)
        try folder.write("new.tex", "new")
        try Data([4]).write(to: folder.url.appendingPathComponent("new.png"))

        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(result.succeeded)
        #expect(try folder.read("main.tex") == "one")
        #expect(try Data(contentsOf: image) == Data([1, 2, 3]))
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("new.tex").path))
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("new.png").path))
    }

    @Test func restoreRecreatesDeletedFilesWithTheirOriginalFormat() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        let url = folder.url.appendingPathComponent("main.tex")
        let original = Data([0xEF, 0xBB, 0xBF] + Array("a\r\nb\r\n".utf8))
        try original.write(to: url)
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))
        try FileManager.default.removeItem(at: url)

        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(result.succeeded)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func restoreIntoAnEmptyFolderStillWorks() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "content")
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("main.tex"))

        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(result.succeeded)
        #expect(try folder.read("main.tex") == "content")
    }

    @Test func snapshotReportsIndexWriteFailure() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "content")
        let key = ProjectRegistry.canonicalPath(folder.url.path)
        let directory = HistoryStore.directory(key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("index.json"),
                                                withIntermediateDirectories: true)

        let result = HistoryStore.createResult(root: folder.url, reason: "Test")
        #expect(!result.succeeded)
        #expect(result.error != nil)
    }

    @Test func restoreAbortsWhenTheSafetySnapshotFails() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "original")
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))
        try folder.write("main.tex", "changed")

        let key = ProjectRegistry.canonicalPath(folder.url.path)
        let directory = HistoryStore.directory(key)
        let index = directory.appendingPathComponent("index.json")
        try FileManager.default.removeItem(at: index)
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)

        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(!result.succeeded)
        #expect(try folder.read("main.tex") == "changed")
    }

    @Test func corruptBlobsAreRejected() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "content")
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))
        let hash = try #require(snapshot.files["main.tex"])
        let key = ProjectRegistry.canonicalPath(folder.url.path)
        let blob = HistoryStore.directory(key).appendingPathComponent("blobs").appendingPathComponent(hash + ".gz")
        var data = try Data(contentsOf: blob)
        data[data.count - 5] ^= 0xFF
        try data.write(to: blob)

        #expect(HistoryStore.readBlob(key, hash) == nil)
        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(!result.succeeded)
        #expect(try folder.read("main.tex") == "content")
    }

    @Test func snapshotsWarnAboutSkippedLargeFiles() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "small")
        try folder.write("huge.tex", String(repeating: "a", count: 2_000_001))

        let result = HistoryStore.createResult(root: folder.url, reason: "Test")
        #expect(result.succeeded)
        #expect(result.warnings.contains { $0.path == "huge.tex" })
        #expect(result.snapshot?.warnings?.contains { $0.path == "huge.tex" } == true)
    }

    @Test func wholeRestoreAbortsIfACurrentFileCannotBePreserved() throws {
        let folder = try TemporaryFolder()
        defer { cleanup(folder.url) }
        try folder.write("main.tex", "original")
        let big = folder.url.appendingPathComponent("big.png")
        try Data(repeating: 1, count: 10_000_001).write(to: big)
        let snapshot = try #require(HistoryStore.create(root: folder.url, reason: "Test"))
        let replacement = Data(repeating: 2, count: 10_000_001)
        try replacement.write(to: big)

        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(!result.succeeded)
        #expect(try Data(contentsOf: big) == replacement)
    }

    @Test func historyDoesNotFollowSymlinksOutsideTheProject() throws {
        let project = try TemporaryFolder(), outside = try TemporaryFolder()
        defer { cleanup(project.url) }
        try project.write("main.tex", "safe")
        try outside.write("secret.tex", "secret")
        try outside.write("secret.png", "image")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: project.url.appendingPathComponent("link.tex"),
                                  withDestinationURL: outside.url.appendingPathComponent("secret.tex"))
        try fm.createSymbolicLink(at: project.url.appendingPathComponent("linked"),
                                  withDestinationURL: outside.url)

        let files = ProjectFiles.collectFiles(root: project.url) { _ in true }
        #expect(!files.contains("link.tex"))
        #expect(!files.contains("linked/secret.tex"))
        let snapshot = try #require(HistoryStore.create(root: project.url, reason: "Test"))
        #expect(snapshot.files["link.tex"] == nil)
        #expect(snapshot.files["linked/secret.tex"] == nil)
        #expect(snapshot.images?["linked/secret.png"] == nil)
    }
}