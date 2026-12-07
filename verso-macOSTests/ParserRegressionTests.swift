import Foundation
import Testing
@testable import Verso

struct ParserRegressionTests {
    @Test func logParserReturnsToTheParentFileAfterAnInputCloses() {
        let log = """
        (./main.tex
        (./chapter.tex
        LaTeX Warning: Reference `child' on page 1 undefined on input line 3.
        )
        LaTeX Warning: Reference `parent' on page 1 undefined on input line 5.
        """
        let entries = LogParser.parse(log)
        #expect(entries.first { $0.message.contains("child") }?.file == "chapter.tex")
        #expect(entries.first { $0.message.contains("parent") }?.file == "main.tex")
    }

    @Test func logParserAttributesErrorsToStyleFiles() {
        let log = """
        (./main.tex (/usr/local/texlive/texmf-dist/tex/latex/foo/foo.sty
        ! Undefined control sequence.
        l.12 \\badcommand
        )
        """
        let entry = LogParser.parse(log).first { $0.level == .error }
        #expect(entry?.file == "/usr/local/texlive/texmf-dist/tex/latex/foo/foo.sty")
        #expect(entry?.line == 12)
    }

    @Test func bibParserSkipsParenthesizedStringsWithoutEatingTheNextEntry() {
        let text = """
        @string(foo = "bar")
        @article{key, title={T}}
        """
        let entries = BibParser.parse(text)
        #expect(entries.map(\.key) == ["key"])
        #expect(entries.first?.title == "T")
    }
}