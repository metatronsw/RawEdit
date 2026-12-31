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

@Test func boldItalicAndUnderlinedAreSentBesideTheColour() {
	func code(_ style: CellStyle) -> String { String(decoding: App.sgr[Int(style.rawValue)], as: UTF8.self) }
	#expect(code([.bold]) == "\u{1B}[0;1m")
	#expect(code([.italic, .underline]) == "\u{1B}[0;3;4m")
	#expect(code(CellStyle(token: .function).union([.bold, .italic])) == "\u{1B}[0;95;1;3m")
	#expect(code([.bold, .selected]) == "\u{1B}[0;7;1m")
	// The first style of a look is the one that stands for it.
	for (index, first) in App.look.enumerated() { #expect(first <= index && App.sgr[first] == App.sgr[index]) }
}

@Test func everyAnswerOfAQuestionIsSeen() {
	let text = "Not closed properly last time: 3 unsaved edits from 2026-12-29 11:53."
	let options: [(key: Character, title: String)] = [("r", "restore"), ("d", "discard"), ("c", "close")]
	let answers = "r = restore   d = discard   c = close"
	#expect(App.choiceLine(text, options, 200) == text + "  " + answers)
	#expect(App.choiceLine(text, options, 80) == "Not closed properly last time: 3 unsaved…  " + answers)
	#expect(App.choiceLine(text, options, 40) == answers)
	#expect(App.choiceLine(text, options, 31) == "r = rest…  d = disc…  c = close")
	for width in 5...130 {
		let line = App.choiceLine(text, options, width)
		#expect(line.unicodeScalars.count <= width, "\(width)")
		#expect(options.allSatisfy { line.contains($0.key) }, "\(width)")
	}
}
#endif
