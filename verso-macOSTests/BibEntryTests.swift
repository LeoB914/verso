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
        #expect(summary(["author": "{World Health Organization}", "year": "2022"]) == "World Health Organization (2022)")
    }

    @Test func fallsBackToTitleThenKey() {
        #expect(summary(["title": "Untitled Report"]) == "Untitled Report")
        #expect(summary([:]) == "k")
    }
}
