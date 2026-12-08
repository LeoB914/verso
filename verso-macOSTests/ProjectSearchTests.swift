import Foundation
import Testing
@testable import Verso

struct ProjectSearchTests {
    @Test func searchUsesOpenBuffersAndReportsTruncation() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "old text\n")
        let outcome = ProjectSearch.search(
            root: folder.url,
            files: ["main.tex"],
            openTexts: ["main.tex": "new text\nnew text\n"],
            pattern: "new",
            options: [],
            limit: 1)
        #expect(outcome.results.count == 1)
        #expect(outcome.results.first?.line == 1)
        #expect(outcome.truncated)
    }

    @Test func replaceWritesMatchesAndReportsChangedFiles() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "one two\ntwo\n")
        let outcome = ProjectSearch.replace(
            root: folder.url,
            files: ["main.tex"],
            pattern: "two",
            options: [],
            replacement: "three",
            useRegex: false)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.changed == ["main.tex"])
        #expect(outcome.replacements == 2)
        #expect(try folder.read("main.tex") == "one three\nthree\n")
    }

    @Test func replaceTreatsReplacementLiterallyUnlessRegexIsEnabled() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "a.b\n")
        let outcome = ProjectSearch.replace(
            root: folder.url,
            files: ["main.tex"],
            pattern: "a.b",
            options: [],
            replacement: "$0",
            useRegex: false)
        #expect(outcome.failures.isEmpty)
        #expect(try folder.read("main.tex") == "$0\n")
    }
}