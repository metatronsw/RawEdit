#if !os(Windows)
import Testing
import RawEditEditor
@testable import rawedit

@Test func syntaxColoursGiveWayToOtherMarkings() {
    func code(_ style: CellStyle) -> String { String(decoding: App.sgr[Int(style.rawValue)], as: UTF8.self) }
    let plain = code([])
    var seen = Set([plain])
    for token in TokenClass.allCases where token != .none && token != .punctuation {
        let own = code(CellStyle(token: token))
        // Every class has a colour of its own, from the basic sixteen.
        #expect(seen.insert(own).inserted, "\(token)")
        #expect(own.hasPrefix("\u{1B}[0;3") || own.hasPrefix("\u{1B}[0;9"))
        // Selection, search hit, control sign and gutter look as they do without colouring.
        for other in [CellStyle.selected, .match, .control, .gutter, .dim, [.selected, .underline]] {
            #expect(code(CellStyle(token: token).union(other)) == code(other), "\(token) with \(other)")
        }
        #expect(code(CellStyle(token: token).union(.underline)) == own.dropLast() + ";4m")
    }
    #expect(code(CellStyle(token: .punctuation)) == plain)
    #expect(App.sgr.count == 1 << CellStyle.usedBits)
}
#endif
