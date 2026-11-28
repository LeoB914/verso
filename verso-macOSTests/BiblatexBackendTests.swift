import Testing
@testable import Verso

struct BiblatexBackendTests {
    @Test func detectsMissingBiber() {
        #expect(BiblatexBackend.biberMissing(output: "Running 'biber  \"main.bcf\"'\nsh: biber: command not found\n", biberInstalled: true))
        #expect(BiblatexBackend.biberMissing(output: "Latexmk: Using biber to make bibliography file(s).", biberInstalled: false))
        #expect(!BiblatexBackend.biberMissing(output: "Latexmk: Using biber to make bibliography file(s).", biberInstalled: true))
        #expect(!BiblatexBackend.biberMissing(output: "Latexmk: Using bibtex to make bibliography file(s).", biberInstalled: false))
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
