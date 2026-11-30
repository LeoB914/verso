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
