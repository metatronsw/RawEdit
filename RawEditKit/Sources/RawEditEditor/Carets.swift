#if canImport(RawEditText)
import RawEditText
#endif

/// One of several cursors, with what it has selected.
public struct Caret: Sendable, Equatable {
	public var cursor: Int
	public var anchor: Int?
	/// The column that moving up and down goes back to.
	var column: Int?

	init(cursor: Int, anchor: Int? = nil, column: Int? = nil) {
		self.cursor = cursor
		self.anchor = anchor
		self.column = column
	}

	public var selection: Range<Int>? {
		guard let anchor, anchor != cursor else { return nil }
		return min(anchor, cursor)..<max(anchor, cursor)
	}
	/// Empty at the cursor if nothing is selected.
	var range: Range<Int> { selection ?? cursor..<cursor }
}

/// Before and after a step that several cursors made, so that undoing it brings them back.
struct CaretStep {
	struct Places {
		var carets: [Caret]
		/// Which of them is `Editor.cursor`.
		var main: Int
	}
	var before: Places
	var after: Places
}

/// Several cursors. `Editor.cursor` and `anchor` are those of the one that was put last, which the view follows; the
/// others are in `otherCarets`. What is typed, deleted or pasted, and how the cursors move, holds for all of them, as one
/// undo step. What works with one place only (finding, going somewhere, a click) goes on with that one alone.
extension Editor {
	/// More are not put.
	static let caretLimit = 10_000

	/// What one cursor has to do with the text.
	private struct Edit {
		var range: Range<Int>
		var bytes: [UInt8]
		/// Where the cursor is then, from the start of `range`.
		var after: Int

		init(_ range: Range<Int>, _ bytes: [UInt8], after: Int? = nil) {
			self.range = range
			self.bytes = bytes
			self.after = after ?? bytes.count
		}
	}

	/// The one that the view follows.
	var caret: Caret {
		get { Caret(cursor: cursor, anchor: anchor, column: preferredColumn) }
		set {
			cursor = newValue.cursor
			anchor = newValue.anchor
			preferredColumn = newValue.column
		}
	}

	public var caretCount: Int { otherCarets.count + 1 }

	/// All of them, in the order of the text.
	private func places() -> CaretStep.Places {
		let main = caret
		var all = otherCarets
		let index = all.firstIndex { $0.range.lowerBound > main.range.lowerBound } ?? all.count
		all.insert(main, at: index)
		return CaretStep.Places(carets: all, main: index)
	}

	private func put(_ places: CaretStep.Places) {
		caret = places.carets[places.main]
		otherCarets = places.carets
		otherCarets.remove(at: places.main)
		columnOrigin = nil
	}

	/// Goes on with one cursor.
	func dropCarets() {
		columnOrigin = nil
		guard !otherCarets.isEmpty else { return }
		otherCarets = []
		typingRun = nil
	}

	/// Cursors that have met become one, and so do selections that overlap.
	func mergeCarets() {
		guard !otherCarets.isEmpty else { return }
		let main = caret
		var all: [(caret: Caret, isMain: Bool)] = [(main, true)]
		for other in otherCarets { all.append((other, false)) }
		all.sort { a, b in
			let a = a.caret.range, b = b.caret.range
			return a.lowerBound != b.lowerBound ? a.lowerBound < b.lowerBound : a.upperBound < b.upperBound
		}
		var merged: [(caret: Caret, isMain: Bool)] = []
		for one in all {
			guard let last = merged.last else {
				merged.append(one)
				continue
			}
			let old = last.caret.range, new = one.caret.range
			guard new.lowerBound < old.upperBound || (new.lowerBound == old.upperBound && (old.isEmpty || new.isEmpty)) else {
				merged.append(one)
				continue
			}
			let lower = old.lowerBound, upper = max(old.upperBound, new.upperBound)
			var kept = one.isMain || (!last.isMain && old.isEmpty) ? one.caret : last.caret
			if lower < upper {
				let isBackward = kept.anchor.map { $0 > kept.cursor } ?? false
				kept = Caret(cursor: isBackward ? lower : upper, anchor: isBackward ? upper : lower)
			}
			merged[merged.count - 1] = (kept, last.isMain || one.isMain)
		}
		var others: [Caret] = []
		for one in merged { if one.isMain { caret = one.caret } else { others.append(one.caret) } }
		otherCarets = others
	}

	// MARK: Putting them

	/// The mouse, with the keys for one more cursor: puts it there. Where one is already, that goes away, except for the
	/// last one. `extend`: dragging on, which selects from there.
	public func addCaret(column: Int, row: Int, extend: Bool = false) throws {
		guard allowsSeveralCarets, mode == .text else { return try click(column: column, row: row, extend: extend) }
		sync()
		let others = otherCarets, old = caret
		try click(column: column, row: row, extend: extend)
		if extend {
			otherCarets = others
			return
		}
		guard !clickWasFold else {
			caret = old
			otherCarets = others
			return
		}
		let place = cursor
		func isThere(_ caret: Caret) -> Bool { caret.range.lowerBound <= place && place <= caret.range.upperBound }
		if isThere(old) {
			caret = old
			otherCarets = others
			if !others.isEmpty { caret = otherCarets.removeLast() }
		} else if let index = others.firstIndex(where: isThere) {
			caret = old
			otherCarets = others
			otherCarets.remove(at: index)
		} else if others.count + 1 < Editor.caretLimit {
			otherCarets = others + [old]
			otherCarets.sort { $0.range.lowerBound < $1.range.lowerBound }
		}
	}

	/// The mouse, dragged over lines: a cursor in each of them that has any text, at the column of the mouse, or at the end
	/// of a line that is shorter. `selects`: each selects from the column where the button went down to that of the mouse
	/// (and a line that does not reach there has none, if others do).
	public func selectColumns(column: Int, row: Int, selects: Bool, extend: Bool = false) throws {
		guard allowsSeveralCarets, mode == .text else { return try click(column: column, row: row, extend: extend) }
		if !extend {
			columnStart = nil
			try click(column: column, row: row)
			if !clickWasFold { columnStart = (self.row(at: try rowIndex(for: cursor)).start, textColumn(column)) }
			return
		}
		sync()
		guard let start = columnStart, start.offset <= document.count else { return }
		dropCarets()
		typingRun = nil
		match = nil
		let last = min(max(row, 0), max(height, drawnRows) - 1)
		let here = self.row(at: try rowIndex(try rowIndex(for: topOffset), offsetBy: last))
		let column = textColumn(column)
		let from = min(start.offset, here.start), to = max(start.offset, here.start)
		let snapshot = document.snapshot()
		var made: [Caret] = []
		var hasSelection = false
		var index = try rowIndex(for: from)
		while true {
			let row = cache[index]
			// A line that is wrapped gets one.
			var hasText = row.isLong
			if row.startsLine || row.start == from {
				if !hasText { hasText = try snapshot.bytes(in: row.start..<row.start + Int(row.contentLength)).contains { $0 > 0x20 } }
			} else {
				hasText = false
			}
			if hasText {
				if made.count == Editor.caretLimit {
					notice = CodedText(.tooManyCarets, ["count": .number(Editor.caretLimit)])
					break
				}
				var caret = Caret(cursor: try offset(atColumn: column, in: row))
				if selects {
					caret.anchor = try offset(atColumn: start.column, in: row)
					if caret.selection != nil { hasSelection = true }
				}
				made.append(caret)
			}
			let next = try rowIndex(index, offsetBy: 1)
			guard next > index, cache[next].start <= to else { break }
			index = next
		}
		if hasSelection { made.removeAll { $0.selection == nil } }
		guard !made.isEmpty else {
			caret = Caret(cursor: try offset(atColumn: column, in: here))
			return
		}
		put(CaretStep.Places(carets: made, main: here.start >= start.offset ? made.count - 1 : 0))
	}

	private func textColumn(_ column: Int) -> Int { max(column - gutterWidth + horizontalScroll, 0) }

	/// One more cursor in the row above or below. Going back takes them away again. False if there is no such row.
	@discardableResult
	public func addCaret(above: Bool) throws -> Bool {
		guard allowsSeveralCarets, mode == .text else { return false }
		sync()
		typingRun = nil
		mergeCarets()
		var origin = columnOrigin
		if origin == nil || otherCarets.isEmpty {
			var all = places()
			all.main = above ? 0 : all.carets.count - 1
			put(all)
			origin = cursor
		}
		columnOrigin = origin
		if let origin, !otherCarets.isEmpty, above ? cursor > origin : cursor < origin {
			// The nearest one in that direction goes on.
			let place = cursor
			let next = above ? otherCarets.lastIndex { $0.cursor < place } : otherCarets.firstIndex { $0.cursor > place }
			if let next {
				caret = otherCarets.remove(at: next)
				try reveal()
				return true
			}
		}
		guard caretCount < Editor.caretLimit else { return false }
		let old = caret
		_ = try moveCaret(above ? .up : .down, extend: false)
		let isSame = try rowIndex(for: cursor) == rowIndex(for: old.cursor)
		if isSame {
			caret = old
			return false
		}
		var kept = old
		kept.column = preferredColumn
		otherCarets.append(kept)
		otherCarets.sort { $0.range.lowerBound < $1.range.lowerBound }
		try reveal()
		return true
	}

	/// What is selected, as a selection in each of its lines that has any text. False if nothing is.
	@discardableResult
	public func splitSelection() throws -> Bool {
		guard allowsSeveralCarets, mode == .text else { return false }
		sync()
		mergeCarets()
		let snapshot = document.snapshot()
		var made: [Caret] = []
		var hasSelection = false
		for caret in places().carets {
			guard let selection = caret.selection else {
				made.append(caret)
				continue
			}
			hasSelection = true
			guard selection.count <= indentLimit else {
				notice = CodedText(.editTooLargeToChange, ["bytes": .number(selection.count)])
				return false
			}
			let bytes = try snapshot.bytes(in: selection)
			var start = 0
			while start < bytes.count {
				let feed = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
				let end = feed < bytes.count && feed > start && bytes[feed - 1] == 0x0D ? feed - 1 : feed
				if bytes[start..<end].contains(where: { $0 > 0x20 }) {
					made.append(Caret(cursor: selection.lowerBound + end, anchor: selection.lowerBound + start))
				}
				start = feed + 1
			}
		}
		guard hasSelection, !made.isEmpty else { return false }
		if made.count > Editor.caretLimit {
			notice = CodedText(.tooManyCarets, ["count": .number(Editor.caretLimit)])
			made.removeLast(made.count - Editor.caretLimit)
		}
		typingRun = nil
		match = nil
		put(CaretStep.Places(carets: made, main: made.count - 1))
		return true
	}

	// MARK: Typing and deleting

	/// Each cursor does what `make` says for it (it gets the cursor's number, in the order of the text): one change of the
	/// document. `kind`: a run of typing, which goes on with the last undo step if that was the same.
	/// Returns where they are then, before those that have met become one.
	@discardableResult
	private func editCarets(kind: TypingKind?, _ make: (Int, Caret) throws -> Edit) throws -> [Caret] {
		mergeCarets()
		let before = places()
		var edits: [Edit] = []
		edits.reserveCapacity(before.carets.count)
		var end = 0
		var isSame = true
		for (index, caret) in before.carets.enumerated() {
			var edit = try make(index, caret)
			if edit.range.lowerBound < end { edit.range = end..<max(edit.range.upperBound, end) }
			end = edit.range.upperBound
			if let first = edits.first, first.bytes != edit.bytes { isSame = false }
			edits.append(edit)
		}

		// Where everything is afterwards.
		var after = before
		var growth = 0
		var view = topOffset
		var ranges: [Range<Int>] = [], bytes: [UInt8] = [], ends: [Int] = []
		for (index, edit) in edits.enumerated() {
			after.carets[index] = Caret(cursor: edit.range.lowerBound + growth + edit.after)
			let change = edit.bytes.count - edit.range.count
			if edit.range.upperBound <= topOffset, edit.range.lowerBound < topOffset { view += change }
			growth += change
			if !isSame || !edit.range.isEmpty || !edit.bytes.isEmpty {
				ranges.append(edit.range)
				if !isSame {
					bytes += edit.bytes
					ends.append(bytes.count)
				}
			}
		}
		guard let first = ranges.first, let last = ranges.last, edits.contains(where: { !$0.range.isEmpty || !$0.bytes.isEmpty }) else {
			put(after)
			mergeCarets()
			try reveal()
			return after.carets
		}

		var joins = false
		if let kind, let run = typingRun, run.kind == kind, run.at == cursor, run.version == document.version { joins = true }
		if isSame {
			document.replace(ranges: ranges, withEach: edits[0].bytes, coalesce: joins)
		} else {
			document.replace(ranges: ranges, with: bytes, ends: ends, coalesce: joins)
		}
		let old = caretSteps[document.undoDepth]
		// (As one change, in which they would be lost.)
		let brackets = moved(broughtBrackets, over: edits)
		didEdit(at: first.lowerBound, removed: last.upperBound - first.lowerBound, inserted: last.upperBound - first.lowerBound + growth)
		broughtBrackets = brackets
		put(after)
		note(CaretStep(before: joins ? old?.before ?? before : before, after: after))
		mergeCarets()
		typingRun = kind.map { ($0, cursor, document.version) }
		try keepView(at: view)
		try reveal()
		return after.carets
	}

	/// The view stays with its text when that moves.
	private func keepView(at offset: Int) throws {
		guard offset != topOffset else { return }
		let shift = topShift
		topOffset = self.row(at: try rowIndex(for: min(max(offset, 0), document.count))).start
		topShift = shift
	}

	private func moved(_ brackets: [BroughtBracket], over edits: [Edit]) -> [BroughtBracket] {
		guard !brackets.isEmpty else { return [] }
		/// Nil for one that an edit took away.
		func moved(_ offset: Int) -> Int? {
			var growth = 0
			for edit in edits {
				if edit.range.lowerBound > offset { break }
				if edit.range.contains(offset) { return nil }
				growth += edit.bytes.count - edit.range.count
			}
			return offset + growth
		}
		var kept: [BroughtBracket] = []
		for bracket in brackets {
			if let open = moved(bracket.open), let close = moved(bracket.close) { kept.append(BroughtBracket(open: open, close: close)) }
		}
		return kept
	}

	/// A step that several cursors made has just been finished.
	private func note(_ step: CaretStep) {
		let depth = document.undoDepth
		forgetSteps(from: depth)
		caretSteps[depth] = step
		if caretSteps.count > 200, let first = caretSteps.keys.min() { caretSteps[first] = nil }
	}

	/// From there on the steps are others now.
	func forgetSteps(from depth: Int) {
		guard !caretSteps.isEmpty else { return }
		for key in Array(caretSteps.keys) where key >= depth { caretSteps[key] = nil }
	}

	/// After undoing or doing again what several cursors did.
	func putBack(_ places: CaretStep.Places?) {
		guard allowsSeveralCarets, mode == .text, let places else { return }
		for caret in places.carets where max(caret.cursor, caret.anchor ?? 0) > document.count { return }
		put(places)
	}

	/// For text that is typed.
	func insertAtCarets(text: String) throws {
		let new = encoding.encode(text), characters = text.unicodeScalars.count
		guard !new.isEmpty else { return }
		let typed = text.utf8.count == 1 ? text.utf8.first : nil
		let hadSelection = selection != nil || otherCarets.contains { $0.selection != nil }
		var brought: [Int] = []
		let carets = try editCarets(kind: hadSelection || new == [0x0A] ? nil : .insert) { (index: Int, caret: Caret) throws -> Edit in
			if caret.selection == nil, let typed {
				switch try bracket(typed, at: caret.cursor) {
				case .passes: return Edit(caret.range, [], after: 1)
				case .brings(let close):
					brought.append(index)
					return Edit(caret.range, [typed, close], after: 1)
				case .isPlain: break
				}
			}
			return Edit(try replaced(by: new, characters: characters, at: caret), new)
		}
		for index in brought {
			broughtBrackets.append(BroughtBracket(open: carets[index].cursor - 1, close: carets[index].cursor))
		}
	}

	/// What goes away for what comes in.
	private func replaced(by new: [UInt8], characters: Int, at caret: Caret) throws -> Range<Int> {
		if let selection = caret.selection { return selection }
		return overwrite && new != [0x0A] ? try overwritten(from: caret.cursor, characters: characters) : caret.range
	}

	/// For text from the clipboard: if it has as many lines as there are cursors, each gets one of them, otherwise all of it.
	func pasteAtCarets(_ bytes: [UInt8]) throws {
		guard !bytes.isEmpty else { return }
		mergeCarets()
		var lines: [ArraySlice<UInt8>] = []
		var start = 0
		while start < bytes.count, lines.count <= caretCount {
			let feed = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
			lines.append(bytes[start..<(feed < bytes.count && feed > start && bytes[feed - 1] == 0x0D ? feed - 1 : feed)])
			start = feed + 1
		}
		let isSpread = lines.count == caretCount
		try editCarets(kind: nil) { (index: Int, caret: Caret) throws -> Edit in
			let new = isSpread ? Array(lines[index]) : bytes
			return Edit(try replaced(by: new, characters: new.count, at: caret), new)
		}
	}

	func breakLineAtCarets(_ kind: LineBreak) throws {
		try editCarets(kind: nil) { (_: Int, caret: Caret) throws -> Edit in
			if kind != .plain, caret.selection == nil, let (bytes, back) = try lineBreak(between: caret.cursor) {
				return Edit(caret.range, bytes, after: bytes.count - back)
			}
			return Edit(caret.range, try lineBreak(at: caret.range.lowerBound, kind))
		}
	}

	func insertTabAtCarets() throws {
		try editCarets(kind: nil) { (_: Int, caret: Caret) throws -> Edit in
			let new = encoding.encode(try tab(at: caret.range.lowerBound))
			return Edit(try replaced(by: new, characters: new.count, at: caret), new)
		}
	}

	/// What is selected; where nothing is, the character before or after the cursor.
	func deleteAtCarets(forward: Bool) throws {
		let hadSelection = selection != nil || otherCarets.contains { $0.selection != nil }
		try editCarets(kind: hadSelection ? nil : forward ? .delete : .backspace) { (_: Int, caret: Caret) throws -> Edit in
			if let selection = caret.selection { return Edit(selection, []) }
			let place = caret.cursor
			if forward { return Edit(place..<(place < document.count ? try nextBoundary(place) : place), []) }
			guard place > 0 else { return Edit(place..<place, []) }
			if broughtBrackets.contains(where: { $0.close == place && $0.open == place - 1 }) { return Edit(place - 1..<place + 1, []) }
			return Edit(try previousBoundary(place)..<place, [])
		}
	}

	func deleteSelectionsOfCarets() throws -> Bool {
		guard selection != nil || otherCarets.contains(where: { $0.selection != nil }) else { return false }
		try editCarets(kind: nil) { (_: Int, caret: Caret) throws -> Edit in Edit(caret.range, []) }
		return true
	}

	/// From each cursor that has nothing selected to where the movement leads.
	func selectFromCarets(to movement: Movement) throws {
		let main = caret
		for index in otherCarets.indices where otherCarets[index].selection == nil {
			caret = otherCarets[index]
			_ = try moveCaret(movement, extend: true)
			otherCarets[index] = caret
		}
		caret = main
		if selection == nil { _ = try moveCaret(movement, extend: true) }
		mergeCarets()
	}

	// MARK: One after the other

	/// Does the same at every cursor, from the last one to the first, as one undo step. `byLines`: it is for whole lines,
	/// so cursors in the same one become one.
	func atEachCaret(byLines: Bool, _ body: () throws -> Void) throws {
		guard !otherCarets.isEmpty else { return try body() }
		if let step = try stepAtEachCaret(byLines: byLines, body) { note(step) }
	}

	/// Nil if the text is the same as before.
	private func stepAtEachCaret(byLines: Bool, _ body: () throws -> Void) throws -> CaretStep? {
		sync()
		mergeCarets()
		typingRun = nil
		let before = places()
		let version = document.contentVersion
		var done: [Caret] = []
		var main = 0
		var view = topOffset
		var lineStart = Int.max
		otherCarets = []
		holdsView = true
		document.beginGroup()
		defer {
			document.endGroup()
			holdsView = false
		}
		for index in before.carets.indices.reversed() {
			let place = before.carets[index]
			if byLines, let lines = try lineBounds(place.range, snapshot: document.snapshot()) {
				if lines.upperBound > lineStart, !done.isEmpty {
					if index == before.main { main = done.count - 1 }
					continue
				}
				lineStart = lines.lowerBound
			}
			let count = document.count
			caret = place
			try body()
			let change = document.count - count
			if change != 0 {
				for other in done.indices {
					done[other].cursor += change
					if let anchor = done[other].anchor { done[other].anchor = anchor + change }
				}
				if place.range.lowerBound < view { view += change }
			}
			if index == before.main { main = done.count }
			done.append(caret)
		}
		done.reverse()
		let after = CaretStep.Places(carets: done, main: done.count - 1 - main)
		put(after)
		mergeCarets()
		holdsView = false
		try keepView(at: view)
		try reveal()
		return document.contentVersion == version ? nil : CaretStep(before: before, after: after)
	}

	// MARK: Clipboard

	/// What is selected, a line for each.
	func bytesOfCarets() throws -> [UInt8]? {
		mergeCarets()
		var selections: [Range<Int>] = []
		var count = 0
		for caret in places().carets {
			if let selection = caret.selection {
				selections.append(selection)
				count += selection.count + 1
			}
		}
		guard !selections.isEmpty else { return nil }
		guard count <= Editor.clipboardLimit else {
			notice = CodedText(.editTooLargeToCopy, ["bytes": .number(count)])
			return nil
		}
		var bytes: [UInt8] = []
		bytes.reserveCapacity(count)
		for (index, selection) in selections.enumerated() {
			if index > 0 { bytes.append(0x0A) }
			bytes += try document.bytes(in: selection)
		}
		return bytes
	}
}
