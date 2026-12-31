/// How to undo one edit: replace [offset, offset + insertedLength) with `removed`.
/// Reverting a record yields the record that redoes it.
package struct EditRecord {
	package var offset: Int
	package var insertedLength: Int
	package var removed: [Piece]
	/// If the edit was made at several places at once: which parts of it stayed.
	package var cuts: Cuts?

	package init(offset: Int, insertedLength: Int, removed: [Piece]) {
		self.offset = offset
		self.insertedLength = insertedLength
		self.removed = removed
	}

	/// What reverting it does to the text.
	var delta: Delta<InsertedPieces> {
		guard let cuts else { return Delta(at: offset, removing: insertedLength, inserting: InsertedPieces(removed)) }
		var out = Delta<InsertedPieces>.Builder()
		var reader = PieceReader(removed)
		out.retain(offset)
		cuts.forEach { kept, put, taken in
			out.retain(kept)
			reader.skip(kept)
			out.insert(InsertedPieces(reader.take(taken)))
			out.remove(put)
		}
		return out.finish()
	}
}

/// The places that an edit of a longer stretch really changed. Replacing every match is one
/// edit from the first to the last of them; what lies between has to be known only if text
/// from outside comes in there and the edit is undone later. A few bytes for each place.
package struct Cuts {
	package private(set) var bytes: [UInt8] = []

	mutating func append(kept: Int, put: Int, taken: Int) {
		for number in [kept, put, taken] {
			var rest = UInt64(number)
			while rest >= 0x80 {
				bytes.append(UInt8(truncatingIfNeeded: rest) | 0x80)
				rest >>= 7
			}
			bytes.append(UInt8(rest))
		}
	}

	/// For each place: how much before it stayed, how much was put in, how much was taken out.
	func forEach(_ body: (_ kept: Int, _ put: Int, _ taken: Int) -> Void) {
		var i = 0
		func number() -> Int {
			var value: UInt64 = 0
			var shift: UInt64 = 0
			while true {
				let byte = bytes[i]
				i += 1
				value |= UInt64(byte & 0x7F) << shift
				if byte < 0x80 { return Int(value) }
				shift += 7
			}
		}
		while i < bytes.count {
			let kept = number()
			let put = number()
			let taken = number()
			body(kept, put, taken)
		}
	}

	/// Of the edit that reverts this one.
	package var swapped: Cuts {
		var result = Cuts()
		forEach { result.append(kept: $0, put: $2, taken: $1) }
		return result
	}

	/// Of the stretch between the first and the last place of a delta.
	init<Insert>(_ delta: Delta<Insert>) {
		var position = delta.hunks.first?.base ?? 0
		for hunk in delta.hunks {
			append(kept: hunk.base - position, put: hunk.inserted.count, taken: hunk.removed)
			position = hunk.base + hunk.removed
		}
	}

	init() {}

	/// As a journal gives them back. Nil if they are not cuts of an edit that takes out `old`
	/// bytes and puts in `new`.
	package init?(bytes: [UInt8], old: Int, new: Int) {
		guard bytes.last ?? 0x80 < 0x80, bytes.lazy.filter({ $0 < 0x80 }).count % 3 == 0 else { return nil }
		var digits = 0
		for byte in bytes {
			digits = byte < 0x80 ? 0 : digits + 1
			if digits > 7 { return nil }
		}
		self.bytes = bytes
		var before = 0, after = 0
		forEach { kept, put, taken in
			before += kept + taken
			after += kept + put
		}
		guard before <= old, after <= new, old - before == new - after else { return nil }
	}

	/// Found by which pieces are in both. Always true, but not always the least: used where
	/// nobody says better (edits read back from a journal). Nil if nothing stayed.
	init?(from old: [Piece], to new: [Piece]) {
		guard !old.isEmpty, !new.isEmpty, old.count > 1 || new.count > 1 else { return nil }
		func overlap(_ a: Piece, _ b: Piece) -> Bool {
			a.source == b.source && a.offset < b.offset + b.length && b.offset < a.offset + a.length
		}
		var i = 0, j = 0
		var a = old[0], b = new[0]
		var kept = 0, put = 0, taken = 0
		var found = false
		func close() {
			if put > 0 || taken > 0 {
				append(kept: kept, put: put, taken: taken)
				(kept, put, taken) = (0, 0, 0)
			}
		}
		func take(_ n: Int) {
			taken += n
			if n == a.length { i += 1; if i < old.count { a = old[i] } } else { a = a.suffix(from: n) }
		}
		func add(_ n: Int) {
			put += n
			if n == b.length { j += 1; if j < new.count { b = new[j] } } else { b = b.suffix(from: n) }
		}
		while i < old.count, j < new.count {
			if overlap(a, b) {
				if a.offset < b.offset {
					take(b.offset - a.offset)
				} else if b.offset < a.offset {
					add(a.offset - b.offset)
				} else {
					let n = min(a.length, b.length)
					close()
					found = true
					kept += n
					if n == a.length { i += 1; if i < old.count { a = old[i] } } else { a = a.suffix(from: n) }
					if n == b.length { j += 1; if j < new.count { b = new[j] } } else { b = b.suffix(from: n) }
				}
				continue
			}
			// One of the two is not in the other list, or only later: a look at what comes next tells which.
			if (1...4).contains(where: { j + $0 < new.count && overlap(a, new[j + $0]) }) {
				add(b.length)
			} else if (1...4).contains(where: { i + $0 < old.count && overlap(old[i + $0], b) }) {
				take(a.length)
			} else if a.source == 0, b.source == 1 {
				add(b.length)
			} else {
				take(a.length)
			}
		}
		while i < old.count { take(a.length) }
		while j < new.count { add(b.length) }
		close()
		if !found { return nil }
	}
}
