/// One replacement in a text: `removed` bytes at `offset` go away, and `inserted` comes in
/// their place. Counted in bytes (UTF-8), always at whole characters.
public struct TextChange: Sendable, Equatable {
	public var offset: Int
	public var removed: Int
	public var inserted: [UInt8]

	public init(offset: Int, removed: Int, inserted: [UInt8]) {
		self.offset = offset
		self.removed = removed
		self.inserted = inserted
	}
}

/// What was changed here between two calls of `TextBuffer.takeChanges`, as few replacements.
public struct ChangeBatch: Sendable, Equatable {
	/// Batches are numbered from 1, without gaps.
	public var number: Int
	/// To be made one after the other. They go from the end of the text to its start, so each
	/// offset is right both for the text before the batch and at its turn.
	public var changes: [TextChange]

	public init(number: Int, changes: [TextChange]) {
		self.number = number
		self.changes = changes
	}
}

extension TextChange {
	/// Two changes that were made to the same text without knowing of each other: gives
	/// `changes` as they are to be made after `others`. With `othersFirst`, what `others` put
	/// in at the same place stands before what `changes` put in there.
	///
	/// Whoever decides on the order (a server) does this with a batch that was made before it
	/// heard of `others`: `TextChange.moved(batch.changes, over: accepted, othersFirst: true)`.
	/// The buffers do the same in `TextBuffer.apply`, so all of them come to the same text, as
	/// long as each accepted batch is handled as one.
	public static func moved(_ changes: [TextChange], over others: [TextChange], othersFirst: Bool) -> [TextChange] {
		Delta(changes).moved(over: Delta(others), otherFirst: othersFirst).changes
	}

	/// The text after `changes`. Throws if they do not fit it.
	public static func apply(_ changes: [TextChange], to bytes: [UInt8]) throws -> [UInt8] {
		try check(changes, count: bytes.count)
		var result: [UInt8] = []
		var position = 0
		for hunk in Delta(changes).hunks {
			result.append(contentsOf: bytes[position..<hunk.base])
			result.append(contentsOf: hunk.inserted.bytes)
			position = hunk.base + hunk.removed
		}
		result.append(contentsOf: bytes[position...])
		return result
	}

	static func check(_ changes: [TextChange], count: Int) throws {
		var count = count
		for change in changes {
			guard change.offset >= 0, change.removed >= 0, change.offset <= count, change.removed <= count - change.offset
			else { throw RawEditError.changeDoesNotFit }
			count += change.inserted.count - change.removed
		}
	}
}

extension Delta where Insert == InsertedBytes {
	/// Several replacements, made one after the other.
	package init(_ changes: [TextChange]) {
		var isBackwards = true
		for i in changes.indices.dropFirst() where changes[i].offset + changes[i].removed >= changes[i - 1].offset {
			isBackwards = false
			break
		}
		guard isBackwards else {
			self = changes.reduce(Delta()) {
				$0.then(Delta(at: $1.offset, removing: $1.removed, inserting: InsertedBytes($1.inserted)))
			}
			return
		}
		var out = Builder()
		var position = 0
		for change in changes.reversed() where change.removed > 0 || !change.inserted.isEmpty {
			out.retain(change.offset - position)
			out.insert(InsertedBytes(change.inserted))
			out.remove(change.removed)
			position = change.offset + change.removed
		}
		self = out.finish()
	}

	var changes: [TextChange] {
		hunks.reversed().map { TextChange(offset: $0.base, removed: $0.removed, inserted: $0.inserted.bytes) }
	}
}

/// What has not reached the others yet.
package struct Outgoing {
	/// Given out by `takeChanges`, not acknowledged so far; each made after the one before it.
	package var sent: [(number: Int, delta: Delta<InsertedBytes>)] = []
	/// Made since the last `takeChanges`.
	package var pending = Delta<InsertedBytes>()
	package var lastNumber = 0

	package init() {}

	/// By how much all of it has made the text longer than the one that the others have.
	package var growth: Int { sent.reduce(pending.growth) { $0 + $1.delta.growth } }

	/// A change from outside was made to the text that the others have: carries it over what is
	/// on its way, and that over the change. Returns it as it is to be made here.
	mutating func meet(_ outside: Delta<InsertedBytes>) -> Delta<InsertedBytes> {
		var outside = outside
		// What was accepted first stands first.
		func cross(_ own: inout Delta<InsertedBytes>) {
			let before = own
			own = before.moved(over: outside, otherFirst: true)
			outside = outside.moved(over: before, otherFirst: false)
		}
		for i in sent.indices { cross(&sent[i].delta) }
		cross(&pending)
		return outside
	}
}
