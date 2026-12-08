import Foundation
import Testing
@testable import Verso

struct UpgradeTests {
    @Test func projectConfigFromThePreviousVersionIsPreserved() throws {
        let folder = try TemporaryFolder()
        try folder.write("thesis.tex", "\\documentclass{article}\n")
        try folder.write(".verso/project.json", #"""
        {
          "mainFile" : "thesis.tex",
          "compiler" : "xelatex",
          "shellEscape" : true,
          "autoCompile" : true,
          "spellEnabled" : false,
          "migratedFromOpenLeaf" : true
        }
        """#)

        let config = try #require(ProjectConfig.read(root: folder.url))
        #expect(config.mainFile == "thesis.tex")
        #expect(config.compiler == .xelatex)
        #expect(config.shellEscape)
        #expect(config.autoCompile)
        #expect(!config.spellEnabled)
    }

    @Test func legacySnapshotFromThePreviousVersionRestoresTextAndImages() throws {
        let folder = try TemporaryFolder()
        defer {
            let key = ProjectRegistry.canonicalPath(folder.url.path)
            try? FileManager.default.removeItem(at: HistoryStore.directory(key))
        }
        try folder.write("main.tex", "current")
        try Data([9]).write(to: folder.url.appendingPathComponent("figure.png"))
        try Data([7]).write(to: folder.url.appendingPathComponent("new.png"))

        let key = ProjectRegistry.canonicalPath(folder.url.path)
        let directory = HistoryStore.directory(key)
        let blobs = directory.appendingPathComponent("blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)

        let text = "legacy text"
        let textHash = HistoryStore.hash(text)
        try Gzip.compress(Data(text.utf8)).write(to: blobs.appendingPathComponent(textHash + ".gz"))
        let image = Data([1, 2, 3])
        let imageHash = HistoryStore.hash(image.base64EncodedString())
        try Gzip.compress(Data(image.base64EncodedString().utf8))
            .write(to: blobs.appendingPathComponent(imageHash + ".gz"))
        let legacy = Snapshot(id: "legacy", timestamp: 1, files: ["main.tex": textHash],
                              images: ["figure.png": imageHash], formats: nil, warnings: nil,
                              label: nil, reason: "Legacy")
        try JSONEncoder().encode([legacy]).write(to: directory.appendingPathComponent("index.json"))

        let snapshot = try #require(HistoryStore.list(key).first)
        let result = HistoryStore.restoreResult(root: folder.url, snapshot: snapshot)
        #expect(result.succeeded)
        #expect(try folder.read("main.tex") == "legacy text")
        #expect(try Data(contentsOf: folder.url.appendingPathComponent("figure.png")) == image)
        // Legacy snapshots did not record images, so an image added later is not
        // treated as a deletion during a whole-project restore.
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("new.png").path))
    }

    @Test func projectRegistryKeepsUIStateFromThePreviousVersion() throws {
        let folder = try TemporaryFolder()
        let registryFile = folder.url.appendingPathComponent("projects.json")
        let legacyFile = folder.url.appendingPathComponent("config.json")
        let marker = folder.url.appendingPathComponent(".migrated")
        let entry = RegistryEntry(
            path: "/tmp/legacy-project",
            name: "Legacy Project",
            lastOpened: 1234,
            tags: ["thesis"],
            uiState: ProjectUIState(openTabs: ["main.tex", "chapter.tex"],
                                    activeTab: "chapter.tex",
                                    cursorLocation: 42,
                                    sidebarVisible: true,
                                    pdfVisible: false,
                                    problemsVisible: true))
        try JSONEncoder().encode([entry]).write(to: registryFile)

        let registry = ProjectRegistry(registryFile: registryFile,
                                       legacyConfigFile: legacyFile,
                                       migrationMarker: marker)
        #expect(registry.entries.first?.name == "Legacy Project")
        #expect(registry.entries.first?.tags == ["thesis"])
        #expect(registry.entries.first?.uiState?.openTabs == ["main.tex", "chapter.tex"])
        #expect(registry.entries.first?.uiState?.activeTab == "chapter.tex")
    }
}