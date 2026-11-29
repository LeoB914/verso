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

    @Test func decodesLatexAccents() {
        let entry = BibParser.parse(#"@book{m, author = {M{\"u}ller, Hans}, title = {\'{E}t\'e in Stra\ss e {\o}st, \c{C}a\u{g}lar, \'{\i}, \cite{x}}, year = 2020}"#)[0]
        #expect(entry.summary == "Müller (2020)")
        #expect(entry.title == #"Été in Straße øst, Çağlar, í, \citex"#)
    }

    @Test func fallsBackToTitleThenKey() {
        #expect(summary(["title": "Untitled Report"]) == "Untitled Report")
        #expect(summary([:]) == "k")
    }
}
