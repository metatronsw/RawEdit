/// What an edit puts in: bytes, pieces of the document, or only how many bytes there are.
package protocol Insertion {
	init()
	var count: Int { get }
	func part(_ range: Range<Int>) -> Self
	mutating func append(_ other: Self)
}

package struct InsertedBytes: Insertion {
	package var bytes: [UInt8]
	package init() { bytes = [] }
	package init(_ bytes: [UInt8]) { self.bytes = bytes }
	package var count: Int { bytes.count }
	package func part(_ range: Range<Int>) -> InsertedBytes {
		range.count == bytes.count ? self : InsertedBytes(Array(bytes[range]))
	}
	package mutating func append(_ other: InsertedBytes) {
		if bytes.isEmpty { bytes = other.bytes } else { bytes.append(contentsOf: other.bytes) }
	}
}

package struct InsertedPieces: Insertion {
	package var pieces: [Piece]
	package private(set) var count: Int
	package init() { (pieces, count) = ([], 0) }
	package init(_ pieces: [Piece]) {
		self.pieces = pieces
		count = pieces.reduce(0) { $0 + $1.length }
	}
	package func part(_ range: Range<Int>) -> InsertedPieces {
		if range.count == count { return self }
		var reader = PieceReader(pieces)
		reader.skip(range.lowerBound)
		return InsertedPieces(reader.take(range.count))
	}
	package mutating func append(_ other: InsertedPieces) {
		pieces.append(contentsOf: other.pieces)
		count += other.count
	}
}

/// Enough to tell where things have moved to.
package struct InsertedLength: Insertion {
	package var count: Int
	package init() { count = 0 }
	package init(_ count: Int) { self.count = count }
	package func part(_ range: Range<Int>) -> InsertedLength { InsertedLength(range.count) }
	package mutating func append(_ other: InsertedLength) { count += other.count }
}

/// Reads a list of pieces from its start to its end, in parts of any length.
struct PieceReader {
	private let pieces: [Piece]
	private var index = 0
	private var used = 0

	init(_ pieces: [Piece]) { self.pieces = pieces }

	mutating func take(_ length: Int) -> [Piece] {
		var result: [Piece] = []
		advance(length) { result.append($0) }
		return result
	}

	mutating func skip(_ length: Int) { advance(length) { _ in } }

	private mutating func advance(_ length: Int, _ body: (Piece) -> Void) {
		var left = length
		while left > 0 {
			let piece = pieces[index]
			let n = min(piece.length - used, left)
			if n == piece.length {
				body(piece)
			} else if n > 0 {
				body(Piece(source: piece.source, offset: piece.offset + used, length: n))
			}
			left -= n
			used += n
			if used == piece.length {
				index += 1
				used = 0
			}
		}
	}
}

/// Everything that turns one state of a text into another, as places in the first of the two:
/// at each place some bytes go away and some come in. The places are in order, and there is
/// always something between two of them that stays, so that the same change is always written
/// in the same way. That is what lets two programs that heard of the same changes in a
/// different order end up with the same text.
package struct Delta<Insert: Insertion> {
	package struct Hunk {
		/// Where in the text before the change.
		package var base: Int
		package var removed: Int
		/// Stands before what is removed.
		package var inserted: Insert

		package init(base: Int, removed: Int, inserted: Insert) {
			self.base = base
			self.removed = removed
			self.inserted = inserted
		}
	}

	package private(set) var hunks: [Hunk] = []

	package init() {}

	/// One replacement.
	package init(at base: Int, removing removed: Int, inserting inserted: Insert) {
		if removed > 0 || inserted.count > 0 { hunks = [Hunk(base: base, removed: removed, inserted: inserted)] }
	}

	package var isEmpty: Bool { hunks.isEmpty }

	/// By how much the text grows.
	package var growth: Int { hunks.reduce(0) { $0 + $1.inserted.count - $1.removed } }

	package var lengths: Delta<InsertedLength> {
		var result = Delta<InsertedLength>()
		result.hunks = hunks.map { .init(base: $0.base, removed: $0.removed, inserted: InsertedLength($0.inserted.count)) }
		return result
	}

	/// Puts a delta together from its start to its end.
	package struct Builder {
		private var hunks: [Hunk] = []
		private var position = 0
		private var isOpen = false

		package init() {}

		package mutating func retain(_ n: Int) {
			guard n > 0 else { return }
			position += n
			isOpen = false
		}

		private mutating func open() {
			guard !isOpen else { return }
			hunks.append(Hunk(base: position, removed: 0, inserted: Insert()))
			isOpen = true
		}

		package mutating func remove(_ n: Int) {
			guard n > 0 else { return }
			open()
			hunks[hunks.count - 1].removed += n
			position += n
		}

		package mutating func insert(_ inserted: Insert) {
			guard inserted.count > 0 else { return }
			open()
			hunks[hunks.count - 1].inserted.append(inserted)
		}

		package func finish() -> Delta {
			var result = Delta()
			result.hunks = hunks
			return result
		}
	}

	private enum Step {
		case retain(Int), insert(Int), remove(Int)
	}

	/// Walks through the change; past its last place everything stays.
	private struct Walker {
		let hunks: [Hunk]
		var index = 0
		var position = 0
		var inserted = 0
		var removed = 0

		init(_ delta: Delta) { hunks = delta.hunks }

		var isDone: Bool { index == hunks.count }

		var next: Step {
			guard index < hunks.count else { return .retain(.max) }
			let hunk = hunks[index]
			if position < hunk.base { return .retain(hunk.base - position) }
			if inserted < hunk.inserted.count { return .insert(hunk.inserted.count - inserted) }
			return .remove(hunk.removed - removed)
		}

		mutating func insertion(_ n: Int) -> Insert {
			let part = hunks[index].inserted.part(inserted..<inserted + n)
			inserted += n
			closeIfDone()
			return part
		}

		/// Goes on over bytes of the text before the change.
		mutating func pass(_ n: Int) {
			if index < hunks.count, position >= hunks[index].base {
				removed += n
				position += n
				closeIfDone()
			} else {
				position += n
			}
		}

		private mutating func closeIfDone() {
			guard inserted == hunks[index].inserted.count, removed == hunks[index].removed else { return }
			index += 1
			inserted = 0
			removed = 0
		}
	}

	/// This change and then `later`, which was made to the text that this one gives.
	package func then(_ later: Delta) -> Delta {
		if isEmpty { return later }
		if later.isEmpty { return self }
		var first = Walker(self)
		var second = Walker(later)
		var out = Builder()
		while !first.isDone || !second.isDone {
			if case .insert(let n) = second.next {
				out.insert(second.insertion(n))
				continue
			}
			if case .remove(let n) = first.next {
				out.remove(n)
				first.pass(n)
				continue
			}
			switch (first.next, second.next) {
			case (.insert(let a), .retain(let b)):
				let n = min(a, b)
				out.insert(first.insertion(n))
				second.pass(n)
			case (.insert(let a), .remove(let b)):
				let n = min(a, b)
				_ = first.insertion(n)
				second.pass(n)
			case (.retain(let a), .retain(let b)):
				let n = min(a, b)
				out.retain(n)
				first.pass(n)
				second.pass(n)
			case (.retain(let a), .remove(let b)):
				let n = min(a, b)
				out.remove(n)
				first.pass(n)
				second.pass(n)
			default:
				fatalError("not reached")
			}
		}
		return out.finish()
	}

	/// This change, made to the same text as `other`, as it is to be made after `other`. What
	/// `other` removed is not removed again, and nothing that `other` put in is touched. Where
	/// both put something in at the same place, `otherFirst` says whose stands first.
	package func moved<Other>(over other: Delta<Other>, otherFirst: Bool) -> Delta {
		if isEmpty || other.isEmpty { return self }
		var own = Walker(self)
		var others = Delta<Other>.Walker(other)
		var out = Builder()
		while !own.isDone {
			if case .insert(let n) = others.next {
				var comesFirst = true
				if !otherFirst, case .insert = own.next { comesFirst = false }
				if comesFirst {
					out.retain(n)
					_ = others.insertion(n)
					continue
				}
			}
			switch (own.next, others.next) {
			case (.insert(let n), _):
				out.insert(own.insertion(n))
			case (.remove(let a), .remove(let b)), (.retain(let a), .remove(let b)):
				let n = min(a, b)
				own.pass(n)
				others.pass(n)
			case (.remove(let a), .retain(let b)):
				let n = min(a, b)
				out.remove(n)
				own.pass(n)
				others.pass(n)
			case (.retain(let a), .retain(let b)):
				let n = min(a, b)
				out.retain(n)
				own.pass(n)
				others.pass(n)
			case (_, .insert):
				fatalError("not reached")
			}
		}
		return out.finish()
	}

	/// Where `offset` is after this change. Something put in exactly there goes in front of
	/// it, or behind it with `staysBefore`; if the place itself is removed, it is where the
	/// removed text was.
	package func position(of offset: Int, staysBefore: Bool = false) -> Int {
		var shift = 0
		for hunk in hunks {
			if hunk.base > offset || (hunk.base == offset && staysBefore) { break }
			if offset < hunk.base + hunk.removed {
				return hunk.base + shift + (staysBefore || offset == hunk.base ? 0 : hunk.inserted.count)
			}
			shift += hunk.inserted.count - hunk.removed
		}
		return offset + shift
	}
}
