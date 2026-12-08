import Foundation
import Testing
@testable import Verso

struct TemplateTests {
    @Test func builtInTemplatesHaveValidDefaultProjectNames() {
        let templates = Templates.list().filter(\.builtIn)
        #expect(!templates.isEmpty)
        for template in templates {
            let name = template.defaultProjectName
            #expect(!name.isEmpty)
            #expect(!name.contains("/"))
            #expect(!name.contains("\\"))
        }
    }

    @Test func everyBuiltInTemplateInstantiatesWithItsDefaultName() throws {
        let parent = try TemporaryFolder()
        for template in Templates.list() where template.builtIn {
            let url = try Templates.instantiate(template, name: template.defaultProjectName, parent: parent.url)
            #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent(template.mainFile).path))
        }
    }

    @Test func sampleInstructionsOnlyMentionNativeFeatures() throws {
        let sample = try #require(Templates.list().first { $0.id == "sample-project" })
        let directory = try #require(sample.directory)
        let text = try String(contentsOf: directory.appendingPathComponent("main.tex"), encoding: .utf8)
        #expect(!text.contains("Mod+"))
        #expect(!text.contains("Hover over the equation"))
        #expect(text.contains("Cmd+Return"))
        #expect(text.contains("Shift+Cmd+H"))
    }

    @MainActor
    @Test func diagnosticsContainVersionAndSystemInfo() {
        let report = Diagnostics.report()
        #expect(report.contains("Verso:"))
        #expect(report.contains("macOS:"))
        #expect(report.contains("Architecture:"))
    }

    @Test func appDeclaresLatexAndBibtexDocumentTypes() {
        let info = Bundle.main.infoDictionary
        let documentTypes = info?["CFBundleDocumentTypes"] as? [[String: Any]]
        let contentTypes = documentTypes?.compactMap { $0["LSItemContentTypes"] as? [String] }.flatMap { $0 } ?? []
        #expect(contentTypes.contains("org.tug.tex"))
        #expect(contentTypes.contains("org.tug.bib"))
    }

    @Test func customLatexmkPathOverridesDetection() async {
        let env = await TexEnvironment.detect(customLatexmkPath: "/bin/echo")
        #expect(env.tools["latexmk"]?.path == "/bin/echo")
        // The version line is optional for custom wrappers; the path is the override.
    }

    @Test func compilerDetectionUsesTexProgramAndPackages() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "% !TEX program = lualatex\n\\documentclass{article}\n")
        #expect(ProjectConfig.detectCompiler(root: folder.url, mainFile: "main.tex") == .lualatex)
        try folder.write("main.tex", "\\documentclass{article}\n\\usepackage{fontspec}\n")
        #expect(ProjectConfig.detectCompiler(root: folder.url, mainFile: "main.tex") == .xelatex)
        try folder.write("main.tex", "\\documentclass{article}\n")
        #expect(ProjectConfig.detectCompiler(root: folder.url, mainFile: "main.tex") == nil)
    }
}