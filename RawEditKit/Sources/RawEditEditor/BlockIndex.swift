#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

/// What is open (a fence, a list, a quote) at places all over a Markdown document, about every 64 KB, so that a
/// scan can begin near any part of it and still be right. Filled in the background, like the line index.
///
/// The places are in two parts, with the last edit between them: those before it (`known`) hold, those after it
/// (`later`) only move with the text, all of them by the same `shift`. A job goes on from the last one that
/// holds until it comes to a later one with the state that it had before: from there on nothing has changed.
/// So an edit costs the same in a file of any size, unless it does change everything after it (a new fence).
struct BlockIndex {
	/// A place with the headings and addresses from there to the next one, whose offsets are counted from it.
	struct Entry: Sendable {
		var place: MarkdownPlace
		var marks: [MarkdownMark] = []
	}

	/// How far the index has got, and what is open there.
	struct Tip: Sendable {
		var place: MarkdownPlace
		/// In the rest of a line of which nothing more matters than where it ends.
		var isInLine = false
	}

	/// How far apart the places are at least.
	var spacing = 64 << 10
	/// How much is read at a time, and by one job.
	var window = 1 << 20
	var slice = 16 << 20
	/// So many headings and addresses are kept.
	var markLimit = 100_000

	private var known = [Entry(place: MarkdownPlace(offset: 0, state: MarkdownState()))]
	private var tip = Tip(place: MarkdownPlace(offset: 0, state: MarkdownState()))
	/// The last one first. Their offsets are too small by `shift`.
	private var later: [Entry] = []
	private var shift = 0
	/// The later ones go on to the end of the document, or did when they held.
	private var laterReachEnd = false
	/// All of it holds.
	private(set) var isWhole = false
	/// Later places before this may not follow from each other: something was changed between them.
	private var changedEnd = 0
	private var markCount = 0
	/// Some headings or addresses were left out because of the limit.
	private(set) var hasLeftOutMarks = false
	/// The first edit since the running job began; -1 if its result is of no use.
	private var cut = -1

	mutating func removeAll() {
		var new = BlockIndex()
		(new.spacing, new.window, new.slice, new.markLimit) = (spacing, window, slice, markLimit)
		self = new
	}

	/// What the running job reads may have been changed under it.
	mutating func dropJob() { cut = -1 }

	/// Number of places (diagnostics).
	var count: Int { known.count + later.count }

	// MARK: Lookup

	/// The places from `reach` bytes before `offset` up to it, in order, that hold.
	func places(before offset: Int, reach: Int) -> [MarkdownPlace] {
		var found: [MarkdownPlace] = []
		if isWhole {
			var index = firstLater(notAfter: offset)
			while index < later.count, later[index].place.offset + shift >= offset - reach {
				found.append(moved(later[index]))
				index += 1
			}
		}
		var low = 0, high = known.count
		while low < high {
			let mid = (low + high) >> 1
			if known[mid].place.offset <= offset { low = mid + 1 } else { high = mid }
		}
		while low > 0, known[low - 1].place.offset >= offset - reach {
			found.append(known[low - 1].place)
			low -= 1
		}
		found.reverse()
		return found
	}

	/// The nearest place not after `offset` that held before an edit: likely, but not certain.
	func guess(before offset: Int) -> MarkdownPlace? {
		let index = firstLater(notAfter: offset)
		return index < later.count ? moved(later[index]) : nil
	}

	private func moved(_ entry: Entry) -> MarkdownPlace {
		MarkdownPlace(offset: entry.place.offset + shift, state: entry.place.state)
	}

	/// Index in `later` of the last place that is not after `offset`.
	private func firstLater(notAfter offset: Int) -> Int {
		var low = 0, high = later.count
		while low < high {
			let mid = (low + high) >> 1
			if later[mid].place.offset + shift > offset { low = mid + 1 } else { high = mid }
		}
		return low
	}

	/// Headings and addresses, in order, as far as the index holds.
	var marks: [MarkdownMark] {
		var all: [MarkdownMark] = []
		all.reserveCapacity(markCount)
		func add(_ entry: Entry, _ start: Int) {
			for mark in entry.marks { all.append(MarkdownMark(offset: mark.offset + start, level: mark.level)) }
		}
		for entry in known { add(entry, entry.place.offset) }
		if isWhole { for entry in later.reversed() { add(entry, entry.place.offset + shift) } }
		return all
	}

	// MARK: Edits

	/// `removed` bytes at `offset` were replaced by `inserted` others (nil: anything from `offset` on).
	mutating func edited(at offset: Int, removed: Int?, inserted: Int?) {
		cut = min(cut, offset)
		if isWhole {
			// What is before the edit still holds.
			while let last = later.last, last.place.offset + shift <= offset {
				known.append(Entry(place: moved(last), marks: last.marks))
				later.removeLast()
			}
		}
		let hadChanges = !isWhole
		guard let removed, let inserted else {
			var keep = later.count
			while keep > 0, later[later.count - keep].place.offset + shift > offset { keep -= 1 }
			for entry in later[..<(later.count - keep)] { markCount -= entry.marks.count }
			later.removeFirst(later.count - keep)
			while let last = known.last, last.place.offset > offset { drop(known.removeLast()) }
			laterReachEnd = false
			stepBack(to: offset, always: !hadChanges)
			isWhole = false
			return
		}
		let end = offset + removed, delta = inserted - removed
		// Places that the index had not come to again: those before the edit stay where they are.
		var before = 0
		while before < later.count, later[later.count - 1 - before].place.offset + shift <= offset {
			later[later.count - 1 - before].place.offset -= delta
			before += 1
		}
		var gone = 0
		while before + gone < later.count, later[later.count - 1 - before - gone].place.offset + shift <= end { gone += 1 }
		if gone > 0 {
			let range = later.count - before - gone..<later.count - before
			for entry in later[range] { markCount -= entry.marks.count }
			later.removeSubrange(range)
		}
		// Where the ones that were found anew meet the older ones, these do not follow from those.
		var seam = hadChanges ? changedEnd : 0
		// (The tip is one of the new ones.)
		if hadChanges, !later.isEmpty { seam = max(seam, tip.place.offset + 1) }
		while let last = known.last, last.place.offset > offset {
			known.removeLast()
			if last.place.offset > end {
				if later.isEmpty { laterReachEnd = isWhole }
				later.append(Entry(
					place: MarkdownPlace(offset: last.place.offset - shift, state: last.place.state), marks: last.marks))
			} else {
				drop(last)
			}
		}
		if isWhole { laterReachEnd = true }
		shift += delta
		changedEnd = max(seam > end ? seam + delta : 0, offset + inserted)
		stepBack(to: offset, always: !hadChanges)
		isWhole = false
	}

	private mutating func drop(_ entry: Entry) { markCount -= entry.marks.count }

	/// The next job begins at the last place that holds.
	private mutating func stepBack(to offset: Int, always: Bool) {
		guard always || offset < tip.place.offset else { return }
		beginAtLast()
	}

	private mutating func beginAtLast() {
		markCount -= known[known.count - 1].marks.count
		known[known.count - 1].marks = []
		tip = Tip(place: known[known.count - 1].place)
	}

	// MARK: Background work

	struct Job: Sendable {
		let snapshot: TextSnapshot
		let tip: Tip
		/// The later places in the part that is read.
		let expected: [MarkdownPlace]
		let changedEnd: Int
		let spacing: Int, window: Int, slice: Int

		func run() throws -> Result {
			let count = snapshot.count, goal = tip.place.offset + slice
			var result = Result(from: tip.place.offset, tip: tip)
			var at = tip.place.offset, state = tip.place.state, isInLine = tip.isInLine
			var next = 0, size = window
			func isMet(_ place: MarkdownPlace) -> Bool {
				while next < expected.count, expected[next].offset < place.offset { next += 1 }
				return next < expected.count && expected[next] == place
			}
			while at < goal {
				if isInLine {
					switch try snapshot.lineFeed(atOrAfter: at, directScan: window) {
					case .none:
						result.isAtEnd = true
						return result
					case .unknown:
						at = min(at + window, count)
						result.tip.place.offset = at
						continue
					case .found(let end):
						at = end + 1
						isInLine = false
						let place = MarkdownPlace(offset: at, state: state)
						if isMet(place) {
							result.met = at
							return result
						}
						result.entries.append(Entry(place: place))
						result.tip = Tip(place: place)
					}
				}
				let to = min(at + size, count)
				_ = isMet(MarkdownPlace(offset: at, state: state))
				var ahead: [MarkdownPlace] = []
				var index = next
				while index < expected.count, expected[index].offset < to {
					if expected[index].offset > at {
						ahead.append(MarkdownPlace(offset: expected[index].offset - at, state: expected[index].state))
					}
					index += 1
				}
				let blocks = MarkdownBlocks(try snapshot.bytes(in: at..<to), from: state, spacing: spacing, expected: ahead)
				let isAtEnd = to == count && blocks.met == nil
				// Not the end of anything: read again with more after it.
				if !isAtEnd, blocks.met == nil, blocks.places.isEmpty,
					blocks.openLine.map({ to - at - $0 < MarkdownBlocks.longestLine }) ?? true
				{
					size *= 2
					continue
				}
				size = window
				// (What comes after the last place is read again, with what follows.)
				let kept = isAtEnd || blocks.met != nil ? Int.max : blocks.places.last?.offset ?? .max
				var place = 0
				for mark in blocks.marks where mark.offset < kept {
					while place < blocks.places.count, blocks.places[place].offset <= mark.offset {
						result.entries.append(Entry(place: MarkdownPlace(offset: at + blocks.places[place].offset, state: blocks.places[place].state)))
						place += 1
					}
					result.add(MarkdownMark(offset: at + mark.offset, level: mark.level))
				}
				for one in blocks.places[place...] {
					result.entries.append(Entry(place: MarkdownPlace(offset: at + one.offset, state: one.state)))
				}
				if let met = blocks.met {
					result.met = at + met
					return result
				}
				if isAtEnd {
					result.isAtEnd = true
					return result
				}
				if let last = blocks.places.last {
					at += last.offset
					state = last.state
				} else {
					at = to
					state = blocks.end
					isInLine = true
				}
				result.tip = Tip(place: MarkdownPlace(offset: at, state: state), isInLine: isInLine)
			}
			return result
		}
	}

	struct Result: Sendable {
		let from: Int
		/// In the part that belongs to the place before the first new one; counted from the start of the document.
		var marks: [MarkdownMark] = []
		var entries: [Entry] = []
		var tip: Tip
		/// The later place from which on nothing has changed.
		var met: Int?
		var isAtEnd = false

		mutating func add(_ mark: MarkdownMark) {
			if entries.isEmpty {
				marks.append(mark)
			} else {
				let last = entries.count - 1
				entries[last].marks.append(MarkdownMark(offset: mark.offset - entries[last].place.offset, level: mark.level))
			}
		}
	}

	/// The next piece of work; nil if the index is whole. Only one at a time.
	mutating func job(_ snapshot: TextSnapshot) -> Job? {
		guard !isWhole else { return nil }
		cut = .max
		var expected: [MarkdownPlace] = []
		var index = later.count - 1
		while index >= 0, later[index].place.offset + shift < tip.place.offset + slice + window {
			let place = moved(later[index])
			if place.offset >= changedEnd, place.offset > tip.place.offset { expected.append(place) }
			index -= 1
		}
		return Job(
			snapshot: snapshot, tip: tip, expected: expected, changedEnd: changedEnd, spacing: spacing, window: window, slice: slice)
	}

	/// Takes over what a job has found, as far as nothing was edited since.
	mutating func adopt(_ result: Result) {
		defer { cut = -1 }
		guard !isWhole, cut >= result.from, result.from == tip.place.offset else { return }
		var result = result
		if cut < .max {
			while let last = result.entries.last, last.place.offset > cut { result.entries.removeLast() }
			guard let last = result.entries.last else { return }
			result.entries[result.entries.count - 1].marks = []
			result.tip = Tip(place: last.place)
			result.met = nil
			result.isAtEnd = false
		}
		let start = known[known.count - 1].place.offset
		for mark in result.marks where hasRoom() {
			known[known.count - 1].marks.append(MarkdownMark(offset: mark.offset - start, level: mark.level))
		}
		for entry in result.entries {
			known.append(Entry(place: entry.place))
			for mark in entry.marks where hasRoom() { known[known.count - 1].marks.append(mark) }
		}
		tip = result.tip
		// The later places that were passed.
		let reached = result.isAtEnd ? Int.max : result.met.map { $0 - 1 } ?? tip.place.offset
		while let last = later.last, last.place.offset + shift <= reached { drop(later.removeLast()) }
		if later.isEmpty { laterReachEnd = false }
		if result.isAtEnd || (result.met != nil && laterReachEnd) {
			isWhole = true
		} else if result.met != nil {
			for entry in later.reversed() { known.append(Entry(place: moved(entry), marks: entry.marks)) }
			later.removeAll()
			beginAtLast()
		}
		if later.isEmpty { shift = 0 }
	}

	/// Counts one mark more, if it may be kept.
	private mutating func hasRoom() -> Bool {
		guard markCount < markLimit else {
			hasLeftOutMarks = true
			return false
		}
		markCount += 1
		return true
	}
}
