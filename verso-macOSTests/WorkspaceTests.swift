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

    @Test func loadingTheDiskVersionResolvesTheConflict() async throws {
        let (folder, workspace) = try makeProject()
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try folder.write("main.tex", "from disk\n")
        workspace.save(document)
        await workspace.loadDiskVersion(document)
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

    @Test func savingAfterExternalDeletionDoesNotRecreateTheFile() throws {
        let (folder, workspace) = try makeProject()
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("main.tex"))

        let outcome = workspace.save(document)
        #expect(outcome == .missing)
        #expect(document.hasConflict && document.isMissing)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("main.tex").path))

        workspace.keepMyVersion(document)
        #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("main.tex").path))
        #expect(!document.isMissing && !document.hasConflict)
    }

    @Test func reloadingFromDiskClearsUndoHistory() throws {
        let (folder, workspace) = try makeProject()
        _ = folder // keep the temporary folder alive
        let document = try #require(workspace.openFile("main.tex"))
        document.undoManager.registerUndo(withTarget: document) { _ in }
        #expect(document.undoManager.canUndo)

        document.reload(text: "externally replaced")
        #expect(!document.undoManager.canUndo)
    }

    @Test func compileStopsWhenAConflictCannotBeSaved() async throws {
        let (folder, workspace) = try makeProject()
        let oldTex = AppModel.shared.tex
        let oldDetected = AppModel.shared.texDetected
        AppModel.shared.tex = TexEnvironment()
        AppModel.shared.tex.tools["latexmk"] = TexTool(name: "latexmk", path: "/usr/bin/false")
        AppModel.shared.texDetected = true
        defer {
            AppModel.shared.tex = oldTex
            AppModel.shared.texDetected = oldDetected
        }
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try folder.write("main.tex", "changed externally\n")
        workspace.save(document)

        await workspace.compile()
        #expect(workspace.compileState == .failed("Unresolved file conflicts"))
        #expect(try folder.read("main.tex") == "changed externally\n")
    }

    @Test func biblatexSwitchDoesNotOverwriteAConflictedFile() async throws {
        let folder = try TemporaryFolder()
        try folder.write(".verso/project.json", #"{"mainFile":"main.tex"}"#)
        try folder.write("main.tex", "\\usepackage[backend=biber]{biblatex}\n")
        let workspace = try Workspace(root: folder.url)
        let document = try #require(workspace.openFile("main.tex"))
        type("% my edit\n", into: document)
        try folder.write("main.tex", "external\n")
        workspace.save(document)

        await workspace.switchBiblatexToBibtex()
        #expect(try folder.read("main.tex") == "external\n")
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

    @Test func proseAroundAFigureIsNotAFigureFile() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\input{intro}\n")
        try folder.write("intro.tex", "Some prose.\n\\begin{figure}\n\\includegraphics{plot}\n\\end{figure}\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:])
        #expect(index.figureIncludes["intro.tex"] == nil)
    }

    @Test func tikzFilesAreFigureFiles() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\input{figures/plot.tikz}\n")
        try folder.write("figures/plot.tikz", "\\begin{tikzpicture}\n\\draw (0,0) -- (1,1);\n\\end{tikzpicture}\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:])
        #expect(index.figureIncludes["figures/plot.tikz"]?.file == "main.tex")
    }

    @Test func aFigureIncludedTwiceIsNotRedirectedAmbiguously() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\input{figures/plot.tex}\n\\input{figures/plot.tex}\n")
        try folder.write("figures/plot.tex", "\\begin{tikzpicture}\n\\draw (0,0) -- (1,1);\n\\end{tikzpicture}\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:])
        #expect(index.figureIncludes["figures/plot.tex"] == nil)
    }

    @Test func inputsResolveFromTheMainFileDirectoryFirst() throws {
        let folder = try TemporaryFolder()
        try folder.write("thesis/main.tex", "\\input{figures/plot}\n")
        try folder.write("thesis/figures/plot.tex", "\\begin{tikzpicture}\n\\draw (0,0) -- (1,1);\n\\end{tikzpicture}\n")
        try folder.write("figures/plot.tex", "This is a different, root-level file.\\n")
        let index = ProjectIndex.build(root: folder.url, mainFile: "thesis/main.tex", fallbackFile: nil, openTexts: [:])
        #expect(index.figureIncludes["thesis/figures/plot.tex"]?.file == "thesis/main.tex")
        #expect(index.figureIncludes["figures/plot.tex"] == nil)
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

    @Test func movingTheMainFolderReindexesImmediately() async throws {
        let folder = try TemporaryFolder()
        try folder.write(".verso/project.json", #"{"mainFile":"src/main.tex"}"#)
        try folder.write("src/main.tex", "\\section{Intro}\n\\input{chapter}\n")
        try folder.write("src/chapter.tex", "\\section{Chapter}\n\\label{sec:chapter}\n")
        let workspace = try Workspace(root: folder.url)

        workspace.rename("src", to: "thesis")
        for _ in 0..<200 where workspace.outline.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(workspace.config.mainFile == "thesis/main.tex")
        #expect(workspace.outline.map(\.title) == ["Intro", "Chapter"])
        #expect(workspace.labels.map(\.key) == ["sec:chapter"])
    }
}
