import Foundation
import Testing
@testable import Verso

/// Real TeX checks. Set VERSO_TEX_INTEGRATION=1 to run them; CI does so in the
/// dedicated TeX job. They are skipped in the regular unit-test job.
@MainActor
struct TeXIntegrationTests {
    static let enabled = ProcessInfo.processInfo.environment["VERSO_TEX_INTEGRATION"] == "1"

    private func compile(_ template: TemplateInfo, engine: Compiler, in parent: URL) async throws -> (status: Int32, project: URL, log: String) {
        let project = try Templates.instantiate(template, name: template.defaultProjectName, parent: parent)
        let main = project.appendingPathComponent(template.mainFile)
        let result = await ProcessRunner.run(
            ProcessRunner.which("latexmk") ?? "/usr/bin/false",
            [engine.latexmkFlag, "-f", "-synctex=1", "-interaction=nonstopmode",
             "-file-line-error", "-outdir=.verso/build", main.path],
            cwd: main.deletingLastPathComponent(), timeout: 180)
        let logURL = project.appendingPathComponent(".verso/build/main.log")
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return (result.status, project, log)
    }

    @Test(.enabled(if: enabled)) func everyTemplateCompilesWithPdfLatex() async throws {
        let parent = try TemporaryFolder()
        for template in Templates.list() where template.builtIn && template.id != "sample-project" {
            let result = try await compile(template, engine: .pdflatex, in: parent.url)
            #expect(result.status == 0, "\(template.id) failed:\n\(result.log.suffix(2000))")
            let pdf = result.project.appendingPathComponent(".verso/build/main.pdf")
            #expect(FileManager.default.fileExists(atPath: pdf.path))
        }
    }

    @Test(.enabled(if: enabled)) func sampleCompilesWithEveryEngine() async throws {
        let parent = try TemporaryFolder()
        let sample = try #require(Templates.list().first { $0.id == "sample-project" })
        for engine in Compiler.allCases {
            let engineParent = parent.url.appendingPathComponent(engine.rawValue)
            try FileManager.default.createDirectory(at: engineParent, withIntermediateDirectories: true)
            let result = try await compile(sample, engine: engine, in: engineParent)
            #expect(result.status == 0, "\(engine.displayName) failed:\n\(result.log.suffix(2000))")
            #expect(FileManager.default.fileExists(
                atPath: result.project.appendingPathComponent(".verso/build/main.pdf").path))
        }
    }

    @Test(.enabled(if: enabled)) func sampleLogAndSyncTeXAreUsable() async throws {
        let parent = try TemporaryFolder()
        let sample = try #require(Templates.list().first { $0.id == "sample-project" })
        let result = try await compile(sample, engine: .pdflatex, in: parent.url)
        #expect(result.status == 0)
        let errors = LogParser.parse(result.log).filter { $0.level == .error }
        #expect(errors.isEmpty)

        let synctex = try #require(ProcessRunner.which("synctex"))
        let main = result.project.appendingPathComponent("main.tex")
        let pdf = result.project.appendingPathComponent(".verso/build/main.pdf")
        let view = await ProcessRunner.run(
            synctex, ["view", "-i", "28:0:\(main.path)", "-o", pdf.path],
            cwd: result.project.appendingPathComponent(".verso/build"), timeout: 20)
        #expect(view.status == 0)
        #expect(SynctexParser.parseView(view.output) != nil)
    }
}