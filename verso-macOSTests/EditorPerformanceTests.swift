import Foundation
import Testing
@testable import Verso

struct LineStartsTests {
    private func fullScan(_ text: NSString) -> [Int] {
        var starts = [0]
        LineStarts.scan(text, range: NSRange(location: 0, length: text.length), into: &starts)
        return starts
    }

    @Test func incrementalUpdatesMatchAFullScan() {
        var generator = SystemRandomNumberGenerator()
        let text = NSMutableString(string: "a\nbc\n\nd\r\nä€\n")
        var starts = fullScan(text)
        let pieces = ["", "x", "\n", "\n\n", "yz\n", "ü\nö", "\r\n"]
        for _ in 0..<2000 {
            let location = Int.random(in: 0...text.length, using: &generator)
            let length = Int.random(in: 0...min(4, text.length - location), using: &generator)
            let insert = pieces.randomElement(using: &generator)! as NSString
            text.replaceCharacters(in: NSRange(location: location, length: length), with: insert as String)
            LineStarts.apply(edit: NSRange(location: location, length: insert.length),
                             delta: insert.length - length, to: &starts, in: text)
            #expect(starts == fullScan(text))
            if starts != fullScan(text) { return }
        }
    }

    @Test func fastTextComparison() {
        #expect(EditorDocument.same("abc\nä", "abc\nä"))
        #expect(!EditorDocument.same("abc", "abd"))
        #expect(!EditorDocument.same("abc", "abcd"))
    }
}

struct FileParseCacheTests {
    @Test func recomputesOnlyAfterTheFileChanged() throws {
        let folder = try TemporaryFolder()
        let url = try folder.write("main.tex", "\\section{A}\n")
        let cache = FileParseCache()
        var runs = 0
        func read() -> String? { cache.value(for: url) { runs += 1; return try? String(contentsOf: url, encoding: .utf8) } }
        #expect(read() == "\\section{A}\n")
        #expect(read() == "\\section{A}\n")
        #expect(runs == 1)
        try folder.write("main.tex", "\\section{Longer}\n")
        #expect(read() == "\\section{Longer}\n")
        #expect(runs == 2)
    }

    @Test func indexSeesChangedFilesWithASharedCache() throws {
        let folder = try TemporaryFolder()
        try folder.write("main.tex", "\\section{Old}\n")
        let cache = FileParseCache()
        #expect(ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:], cache: cache)
            .outline.map(\.title) == ["Old"])
        try folder.write("main.tex", "\\section{New one}\n")
        #expect(ProjectIndex.build(root: folder.url, mainFile: "main.tex", fallbackFile: nil, openTexts: [:], cache: cache)
            .outline.map(\.title) == ["New one"])
    }
}
