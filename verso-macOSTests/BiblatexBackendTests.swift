import Testing
@testable import Verso

struct BiblatexBackendTests {
    @Test func detectsMissingBiber() {
        // Exact latexmk 4.87 output with biber missing from PATH.
        #expect(BiblatexBackend.biberMissing(output: "Running 'biber  \"main.bcf\"'\n------------\nsh: biber: command not found\nLatexmk: Error return from 'biber main'\n"))
        #expect(BiblatexBackend.biberMissing(output: "zsh: command not found: biber"))
        // Biber installed after app start: it runs fine, so no warning.
        #expect(!BiblatexBackend.biberMissing(output: "Latexmk: Using biber to make bibliography file(s).\nRunning 'biber  \"main.bcf\"'\nINFO - This is Biber 2.22\n"))
    }

    @Test func addsOrReplacesTheBackendOption() {
        #expect(BiblatexBackend.switchToBibtex("\\usepackage{biblatex}\n") == "\\usepackage[backend=bibtex]{biblatex}\n")
        #expect(BiblatexBackend.switchToBibtex("\\usepackage[style=authoryear]{biblatex}")
            == "\\usepackage[backend=bibtex,style=authoryear]{biblatex}")
        #expect(BiblatexBackend.switchToBibtex("\\usepackage[backend = biber, style=ieee]{biblatex}")
            == "\\usepackage[backend=bibtex, style=ieee]{biblatex}")
    }

    @Test func leavesOtherTextAlone() {
        #expect(BiblatexBackend.switchToBibtex("\\usepackage[backend=bibtex]{biblatex}") == nil)
        #expect(BiblatexBackend.switchToBibtex("% \\usepackage{biblatex}\n\\usepackage{natbib}") == nil)
        #expect(BiblatexBackend.switchToBibtex("\\usepackage{hyperref}") == nil)
        // biblatex-apa refuses BibTeX ("Biber backend is required by style").
        #expect(BiblatexBackend.switchToBibtex("\\usepackage[\n    backend=biber,\n    style=apa,\n    natbib=true\n]{biblatex}") == nil)
        let commentedFirst = "% \\usepackage{biblatex}\n\\usepackage{biblatex}"
        #expect(BiblatexBackend.switchToBibtex(commentedFirst) == "% \\usepackage{biblatex}\n\\usepackage[backend=bibtex]{biblatex}")
    }
}
