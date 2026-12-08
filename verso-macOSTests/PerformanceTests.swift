import XCTest
@testable import Verso

final class PerformanceTests: XCTestCase {
    private func makeProject(files: Int = 200, linesPerFile: Int = 25) throws -> TemporaryFolder {
        let folder = try TemporaryFolder()
        var main = ""
        for index in 0..<files {
            let name = "chapter\(index).tex"
            main += "\\input{\(name)}\n"
            let body = String(repeating: "Text with \\cite{knuth} and \\ref{sec:intro} in line.\n",
                              count: linesPerFile)
            try folder.write(name, body)
        }
        try folder.write("main.tex", main)
        return folder
    }

    func testProjectSearchOverFiveThousandLines() throws {
        let folder = try makeProject()
        let files = ProjectFiles.collectFiles(root: folder.url) { $0.hasSuffix(".tex") }
        measure {
            _ = ProjectSearch.search(root: folder.url, files: files, openTexts: [:],
                                     pattern: "cite", options: [])
        }
    }

    func testProjectIndexOverFiveThousandLines() throws {
        let folder = try makeProject()
        measure {
            _ = ProjectIndex.build(root: folder.url, mainFile: "main.tex",
                                   fallbackFile: nil, openTexts: [:])
        }
    }

    func testLineDiffOverFiveThousandLines() {
        let old = (0..<5000).map { "Line \($0)" }.joined(separator: "\n")
        var newLines = old.components(separatedBy: "\n")
        for index in stride(from: 0, to: newLines.count, by: 500) { newLines[index] += " changed" }
        let new = newLines.joined(separator: "\n")
        measure {
            _ = LineDiff.diff(old, new)
        }
    }
}