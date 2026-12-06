import Testing
@testable import Verso

struct BibEntryTests {
    private func summary(_ fields: [String: String]) -> String {
        BibEntry(type: "article", key: "k", fields: fields, line: 1).summary
    }

    @Test func showsFamilyNamesAndYearInsteadOfTitle() {
        #expect(summary(["author": "Donald E. Knuth", "year": "1984", "title": "The TeXbook"]) == "Knuth (1984)")
        #expect(summary(["author": "Knuth, Donald and Lamport, Leslie", "year": "1986"]) == "Knuth & Lamport (1986)")
        #expect(summary(["author": "A, X and B, Y and C, Z", "date": "2020-05-01"]) == "A et al. (2020)")
        #expect(summary(["author": "Doe, Jane and others", "year": "2021"]) == "Doe et al. (2021)")
    }

    @Test func keepsCorporateAuthorsWhole() {
        let entry = BibParser.parse("@report{who, author = {{World Health Organization} and Doe, J{\\'a}ne}, year = 2022}")[0]
        #expect(entry.summary == "World Health Organization & Doe (2022)")
        #expect(entry.author == "World Health Organization and Doe, Jáne")
    }

    @Test func keepsCorporateAuthorsWithAndWhole() {
        let entry = BibParser.parse("@report{r, author = {{Research and Development} and Doe, Jane}, year = 2020}")[0]
        #expect(entry.summary == "Research and Development & Doe (2020)")
    }

    @Test func decodesLatexAccents() {
        let entry = BibParser.parse(#"@book{m, author = {M{\"u}ller, Hans}, title = {\'{E}t\'e in Stra\ss e {\o}st, \c{C}a\u{g}lar, \'{\i}, \cite{x}}, year = 2020}"#)[0]
        #expect(entry.summary == "Müller (2020)")
        #expect(entry.title == #"Été in Straße øst, Çağlar, í, \citex"#)
    }

    @Test func leavesEscapesInURLsAndPathsAlone() {
        let entry = BibParser.parse(#"@online{x, title={A \~{n} title}, url={https://example.com/\~smith}, doi={10.1/\~x}, file={/tmp/\~smith}}"#)[0]
        #expect(entry.title == "A ñ title")
        #expect(entry.fields["url"] == #"https://example.com/\~smith"#)
        #expect(entry.fields["doi"] == #"10.1/\~x"#)
        #expect(entry.fields["file"] == #"/tmp/\~smith"#)
    }

    @Test func leavesURLCommandsInsideTextAlone() {
        let entry = BibParser.parse(#"@misc{x, title={See \url{https://example.com/\~smith}}, note={\href{https://example.com/\~smith}{H\~{o}me}}}"#)[0]
        #expect(entry.title.contains(#"\~smith"#))
        #expect(!entry.title.contains("ũ"))
        #expect(entry.fields["note"]?.contains("Hõme") == true)
        #expect(entry.fields["note"]?.contains(#"\~smith"#) == true)
    }

    @Test func generatedKeysKeepTransliteratedLetters() {
        let entry = BibParser.parse(#"@book{x, author={M{\"u}ller, Hans}, title={{\'E}tude}, year={2020}}"#)[0]
        let key = BibParser.generateKey(author: entry.fields["author"] ?? "", year: entry.year, title: entry.title)
        #expect(key == "muller2020etude")
        #expect(BibParser.generateKey(author: "Müller", year: "2020", title: "Test")
                != BibParser.generateKey(author: "Möller", year: "2020", title: "Test"))
        #expect(BibParser.generateKey(author: "{\\AA}ngstr{\\o}m", year: "2020", title: "Test") == "angstrom2020test")
    }

    @Test func fallsBackToTitleThenKey() {
        #expect(summary(["title": "Untitled Report"]) == "Untitled Report")
        #expect(summary([:]) == "k")
    }
}
