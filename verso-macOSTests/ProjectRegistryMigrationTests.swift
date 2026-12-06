import Foundation
import Testing
@testable import Verso

@MainActor
private func makeRegistry(_ folder: TemporaryFolder) -> ProjectRegistry {
    ProjectRegistry(
        registryFile: folder.url.appendingPathComponent("projects.json"),
        legacyConfigFile: folder.url.appendingPathComponent("config.json"),
        migrationMarker: folder.url.appendingPathComponent(".legacy-projects-imported")
    )
}

@MainActor
struct ProjectRegistryMigrationTests {
    @Test func mergesLegacyProjectsOnceIntoAnExistingRegistry() throws {
        let folder = try TemporaryFolder()
        let legacy = folder.url.appendingPathComponent("config.json")
        try Data(#"{"projects":[{"path":"/Users/me/Old","name":"Old","lastOpened":1,"tags":["old"]}]}"#.utf8)
            .write(to: legacy)
        let current = RegistryEntry(path: "/Users/me/Current", name: "Current", lastOpened: 2, tags: [], uiState: nil)
        try JSONEncoder().encode([current]).write(to: folder.url.appendingPathComponent("projects.json"))

        let registry = makeRegistry(folder)
        #expect(Set(registry.entries.map(\.name)) == ["Current", "Old"])
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(".legacy-projects-imported").path))

        // Removing an imported project must not bring it back on the next start.
        registry.remove("/Users/me/Old")
        let reloaded = makeRegistry(folder)
        #expect(reloaded.entries.map(\.name) == ["Current"])
    }

    @Test func emptyOrBrokenRegistryStillImportsLegacyProjects() throws {
        for contents in ["", "[]", "not json"] {
            let folder = try TemporaryFolder()
            try folder.write("config.json", #"{"projects":[{"path":"/Users/me/Old","name":"Old"}]}"#)
            try folder.write("projects.json", contents)
            let registry = makeRegistry(folder)
            #expect(registry.entries.map(\.name) == ["Old"])
        }
    }
}

@MainActor
struct LegacyMigrationTests {
    @Test func takesOverTheProjectListOfVerso1() throws {
        let folder = try TemporaryFolder()
        let config = try folder.write("config.json", """
            {"firstRunDone":true,"projects":[
              {"path":"/Users/me/Thesis","name":"Thesis","lastOpened":1700000000000,"tags":["uni"],
               "uiState":{"sidebarSize":20,"activeTab":null,"pdfZoomMode":"fitWidth"}},
              {"path":"/Users/me/Paper"}]}
            """)
        let entries = ProjectRegistry.legacyEntries(configFile: config)
        #expect(entries.map(\.name) == ["Thesis", "Paper"])
        #expect(entries[0].tags == ["uni"] && entries[0].lastOpened == 1_700_000_000_000)
        #expect(ProjectRegistry.legacyEntries(configFile: folder.url.appendingPathComponent("missing.json")).isEmpty)
    }

    @Test func readsProjectSettingsFromDotOpenleaf() throws {
        let folder = try TemporaryFolder()
        try folder.write(".openleaf/project.json", #"{"mainFile":"thesis.tex","compiler":"lualatex"}"#)
        let config = try #require(ProjectConfig.read(root: folder.url))
        #expect(config.mainFile == "thesis.tex" && config.compiler == .lualatex)
        #expect(config.migratedFromOpenLeaf)

        try folder.write(".verso/project.json", #"{"mainFile":"new.tex"}"#)
        #expect(ProjectConfig.read(root: folder.url)?.mainFile == "new.tex")
    }

    @Test func mergesOpenLeafIntoTheAutoConfigFrom110() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\documentclass{article}\n")
        try folder.write("thesis.tex", "\\documentclass{article}\n")
        try folder.write(".openleaf/project.json", #"{"mainFile":"thesis.tex","compiler":"lualatex","spellLanguage":"de"}"#)
        try folder.write(".verso/project.json", #"{"mainFile":"main.tex","compiler":"pdflatex"}"#)

        let config = try #require(ProjectConfig.read(root: folder.url))
        #expect(config.mainFile == "thesis.tex")
        #expect(config.compiler == .lualatex)
        #expect(config.spellLanguage == "de")
        #expect(config.migratedFromOpenLeaf)
    }

    @Test func invalidVersoConfigFallsBackToOpenLeaf() throws {
        let folder = try TemporaryFolder()
        try folder.write(".openleaf/project.json", #"{"mainFile":"thesis.tex","compiler":"lualatex"}"#)
        try folder.write(".verso/project.json", "not json")
        let config = try #require(ProjectConfig.read(root: folder.url))
        #expect(config.mainFile == "thesis.tex" && config.compiler == .lualatex)
    }

    @Test func migratedVersoConfigIsNotMergedAgain() throws {
        let folder = try TemporaryFolder()
        try folder.write(".openleaf/project.json", #"{"mainFile":"thesis.tex","compiler":"lualatex"}"#)
        try folder.write(".verso/project.json", #"{"mainFile":"main.tex","compiler":"pdflatex","migratedFromOpenLeaf":true}"#)
        let config = try #require(ProjectConfig.read(root: folder.url))
        #expect(config.mainFile == "main.tex" && config.compiler == .pdflatex)
    }
}
