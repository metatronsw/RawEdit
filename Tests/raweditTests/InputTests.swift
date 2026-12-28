#if !os(Windows)
import Testing
@testable import rawedit

@Test func escapeSequenceSplitBetweenTwoReads() {
    var parser = InputParser()
    // ESC arrives alone (slow connection), the rest of the arrow key a moment later.
    #expect(parser.feed([0x1B]).isEmpty)
    #expect(parser.isWaiting)
    #expect(parser.feed(Array("[A".utf8)) == [.key(KeyEvent(key: .up))])
    #expect(!parser.isWaiting)
    #expect(parser.flush().isEmpty)
}

@Test func loneEscapeIsTheEscapeKeyOnceNothingFollows() {
    var parser = InputParser()
    #expect(parser.feed(Array("a".utf8) + [0x1B]) == [.key(KeyEvent(key: .text("a")))])
    #expect(parser.isWaiting)
    #expect(parser.flush() == [.key(KeyEvent(key: .escape))])
    #expect(!parser.isWaiting)
    // Half a sequence that never ends is dropped and does not swallow what is typed next.
    #expect(parser.feed([0x1B, 0x5B]).isEmpty)
    #expect(parser.flush().isEmpty)
    #expect(parser.feed(Array("A".utf8)) == [.key(KeyEvent(key: .text("A")))])
}

@Test func pasteIsNotCutShortWhileItsEndIsOnTheWay() {
    var parser = InputParser()
    #expect(parser.feed(Array("\u{1B}[200~abc\u{1B}[20".utf8)).isEmpty)
    #expect(!parser.isWaiting)
    #expect(parser.flush().isEmpty)
    #expect(parser.feed(Array("1~".utf8)) == [.paste(Array("abc".utf8))])
}

@Test func altKeysAndModifiedArrows() {
    var parser = InputParser()
    #expect(parser.feed(Array("\u{1B}[1;5A".utf8)) == [.key(KeyEvent(key: .up, control: true))])
    #expect(parser.feed([0x1B, 0x7F]) == [.key(KeyEvent(key: .backspace, alt: true))])
    #expect(parser.feed([0x1B, 0x1B]) == [.key(KeyEvent(key: .escape))])
}
#endif
