import AppKit
import Foundation
import Testing
@testable import Verso

@MainActor
struct WorkspaceTests {
    private func makeProject() throws -> (TemporaryFolder, Workspace) {
        let folder = try TemporaryFolder()
        try folder.write(".verso/project.json", #"{"mainFile":"main.tex","compiler":"pdflatex"}"#)
        try folder.write("main.tex", "\\documentclass{article}\n\\begin{document}\nHallo\n\\end{document}\n")
        return (folder, try Workspace(root: folder.url))
    }

    private func type(_ text: String, into document: EditorDocument) {
        document.storage.replaceCharacters(in: NSRange(location: document.storage.length, length: 0), with: text)
        document.isDirty = true
    }

    @Test func savingNeverOverwritesAnExternalChange() throws {
        let (folder, workspace) = try makeProject()
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try folder.write("main.tex", "changed by another program\n")

        workspace.save(document)
        #expect(document.hasConflict)
        #expect(document.isDirty)
        #expect(try folder.read("main.tex") == "changed by another program\n")

        workspace.keepMyVersion(document)
        #expect(!document.hasConflict && !document.isDirty)
        #expect(try folder.read("main.tex").hasSuffix("% my edit\n"))
    }

    @Test func loadingTheDiskVersionResolvesTheConflict() throws {
        let (folder, workspace) = try makeProject()
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try folder.write("main.tex", "from disk\n")
        workspace.save(document)
        workspace.loadDiskVersion(document)
        #expect(document.text == "from disk\n")
        #expect(!document.hasConflict && !document.isDirty)
    }

    @Test func normalSavesStillWork() throws {
        let (folder, workspace) = try makeProject()
        let document = try #require(workspace.openFile("main.tex"))
        type("% one\n", into: document)
        workspace.save(document)
        type("% two\n", into: document)
        workspace.save(document)
        #expect(!document.hasConflict)
        #expect(try folder.read("main.tex").hasSuffix("% one\n% two\n"))
    }

    @Test func tabsCanBeReordered() throws {
        let (folder, workspace) = try makeProject()
        for name in ["a.tex", "b.tex"] { try folder.write(name, "") }
        for name in ["main.tex", "a.tex", "b.tex"] { workspace.openFile(name) }
        workspace.moveTab("main.tex", to: 2)
        #expect(workspace.documents.map(\.relPath) == ["a.tex", "b.tex", "main.tex"])
        workspace.moveTab("main.tex", to: 0)
        #expect(workspace.documents.map(\.relPath) == ["main.tex", "a.tex", "b.tex"])
        workspace.moveTab("a.tex", to: 99)
        #expect(workspace.documents.map(\.relPath) == ["main.tex", "b.tex", "a.tex"])
    }

    @Test func projectSettingsLiveInDotVerso() throws {
        let (folder, workspace) = try makeProject()
        #expect(ProjectConfig.directoryName == ".verso")
        #expect(workspace.buildDirectory.path.hasPrefix(folder.url.path + "/.verso/"))
    }
}

struct AppPathsTests {
    @Test func testsNeverWriteToTheRealAppData() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #expect(!AppPaths.historyDirectory.path.hasPrefix(real.path))
    }
}

struct ProjectIndexTests {
    @Test func openBuffersWinOverDiskAndInputsAreFollowed() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\section{Intro}\n\\input{chapters/one}\n\\section{End}\n")
        try folder.write("chapters/one.tex", "\\section{On disk}\n\\label{sec:disk}\n")
        try folder.write("refs.bib", "@book{knuth, title={TeX}}\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil,
                                       openTexts: ["chapters/one.tex": "\\section{Unsaved}\n\\label{sec:open}\n"])
        #expect(index.outline.map(\.title) == ["Intro", "Unsaved", "End"])
        #expect(index.labels.map(\.key) == ["sec:open"])
        #expect(index.bibEntries.map(\.key) == ["knuth"])
    }
}

struct FigureIncludeTests {
    @Test func figureFilesPointToTheirInputLine() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\documentclass{article}\n\\begin{document}\n\\input{chapters/one}\n\\end{document}\n")
        try folder.write("chapters/one.tex", "\\section{One}\n\\begin{figure}\n  \\input{figures/plot}\n\\end{figure}\n")
        try folder.write("figures/plot.tex", "\\begin{tikzpicture}\n\\draw (0,0) -- (1,1);\n\\end{tikzpicture}\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:])
        let include = try #require(index.figureIncludes["figures/plot.tex"])
        #expect(include.file == "chapters/one.tex" && include.line == 3)
        // A chapter with its own sections and figures is not a figure file.
        #expect(index.figureIncludes["chapters/one.tex"] == nil)
    }
}

struct ProcessIdentityTests {
    @Test func identifiesTheSameProcessOnly() {
        let me = ProcessIdentity.startTime(of: getpid())
        #expect(me != nil)
        #expect(ProcessIdentity.startTime(of: getpid()) == me)
        #expect(ProcessIdentity.startTime(of: 999_999) == nil)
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

        try folder.write(".verso/project.json", #"{"mainFile":"new.tex"}"#)
        #expect(ProjectConfig.read(root: folder.url)?.mainFile == "new.tex")
    }
}

@MainActor
struct MoveFileTests {
    @Test func movingCarriesTabsAndTheMainFileAlong() throws {
        let folder = try TemporaryFolder()
        try folder.write(".verso/project.json", #"{"mainFile":"src/main.tex"}"#)
        try folder.write("src/main.tex", "\\documentclass{article}\n")
        try folder.write("src/chapter.tex", "x\n")
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("thesis"), withIntermediateDirectories: true)
        let workspace = try Workspace(root: folder.url)
        workspace.openFile("src/chapter.tex")

        workspace.move("src", into: "thesis")
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("thesis/src/chapter.tex").path))
        #expect(workspace.config.mainFile == "thesis/src/main.tex")
        #expect(workspace.activePath == "thesis/src/chapter.tex")

        workspace.move("thesis/src/chapter.tex", into: "")
        #expect(workspace.documents.map(\.relPath) == ["chapter.tex"])
        // A folder never moves into itself.
        workspace.move("thesis", into: "thesis/src")
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("thesis/src/main.tex").path))
    }
}
