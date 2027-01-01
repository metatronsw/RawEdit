/// Text that an input method is still working on (the accent of a dead key, a syllable that
/// may yet become another one). It is shown, underlined, but not in the document.
public struct ComposedText: Equatable, Sendable {
	public var scalars: [Unicode.Scalar]
	/// What the input method has selected of it, by scalars; the cursor stands at its end if it
	/// is empty, and at its start otherwise.
	public var selection: Range<Int>

	public init(_ text: String, selection: Range<Int>? = nil) {
		scalars = Array(text.unicodeScalars)
		let end = scalars.count
		self.selection = selection.map { min($0.lowerBound, end)..<min($0.upperBound, end) } ?? end..<end
	}
}

extension Frame {
	/// Puts the text at the cursor. `shifts`: what is there moves to the right, as far as there
	/// is room for it; otherwise it is covered. Near the right edge the text begins further to
	/// the left, but not before column `first`; of a text longer than that the part around its
	/// own cursor shows.
	mutating func show(_ text: ComposedText, from first: Int, shifts: Bool) {
		guard let cursor, first < columns else { return }
		var new: [Cell] = []
		var caret = 0
		for (index, scalar) in text.scalars.enumerated() {
			if index == text.selection.lowerBound { caret = new.count }
			var width = scalar.value < 0x20 || scalar.value == 0x7F ? 1 : columnWidth(scalar)
			if width == 0 {
				// A mark goes with its letter, which the grid shows without it. Alone it is all there is.
				if new.isEmpty { width = 1 } else { continue }
			}
			let next = index + 1 < text.scalars.count ? text.scalars[index + 1].value : 0
			if width == 1, next == 0xFE0F, CharacterWidths.code(scalar.value) == 3 { width = 2 }
			var style: CellStyle = .underline
			if text.selection.contains(index) { style.insert(.selected) }
			new.append(Cell(scalar.value < 0x20 || scalar.value == 0x7F ? " " : scalar, style))
			if width == 2 { new.append(Cell(Unicode.Scalar(0), style)) }
		}
		if text.selection.lowerBound >= text.scalars.count { caret = new.count }

		let room = columns - first
		if new.count > room {
			let from = min(max(caret - room / 2, 0), new.count - room)
			new = Array(new[from..<from + room])
			caret -= from
			if new[0].isContinuation { new[0] = Cell(" ", .underline) }
			if let last = new.last, !last.isContinuation, columnWidth(last.scalar) == 2 {
				new[room - 1] = Cell(" ", .underline)
			}
		}
		let row = cursor.row
		let start = max(min(cursor.column, columns - new.count), first)
		let end = start + new.count
		if shifts, start == cursor.column {
			for column in stride(from: columns - 1, through: end, by: -1) {
				self[column, row] = self[column - new.count, row]
			}
			// A double-width character that the edge cuts in half.
			if end < columns, columnWidth(self[columns - 1, row].scalar) == 2, !self[columns - 1, row].isContinuation {
				self[columns - 1, row] = .blank
			}
		} else {
			if start > 0, end > start, self[start, row].isContinuation { self[start - 1, row] = .blank }
			if end < columns, self[end, row].isContinuation { self[end, row] = .blank }
		}
		for (index, cell) in new.enumerated() { self[start + index, row] = cell }
		self.cursor = (min(start + caret, columns - 1), row)
		composed = (start..<end, row)
	}
}
