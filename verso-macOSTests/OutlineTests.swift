import Testing
@testable import Verso

struct OutlineFoldingTests {
    private let outline = [
        SectionNode(command: "chapter", level: 1, title: "A", position: 0, line: 1),
        SectionNode(command: "section", level: 2, title: "A.1", position: 10, line: 2),
        SectionNode(command: "subsection", level: 3, title: "A.1.1", position: 20, line: 3),
        SectionNode(command: "section", level: 2, title: "A.2", position: 30, line: 4),
        SectionNode(command: "chapter", level: 1, title: "B", position: 40, line: 5),
    ]

    @Test func foldingHidesOnlyTheSubsections() {
        let all = SectionNode.visible(outline, folded: [])
        #expect(all.map(\.node.title) == ["A", "A.1", "A.1.1", "A.2", "B"])
        #expect(all.map(\.hasChildren) == [true, true, false, false, false])

        #expect(SectionNode.visible(outline, folded: [outline[1].foldKey]).map(\.node.title) == ["A", "A.1", "A.2", "B"])
        #expect(SectionNode.visible(outline, folded: [outline[0].foldKey]).map(\.node.title) == ["A", "B"])
    }
}
