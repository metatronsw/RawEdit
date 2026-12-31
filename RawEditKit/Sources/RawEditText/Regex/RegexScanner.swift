/// Runs a regular expression over a snapshot. For one thread; make one for each search.
///
/// Two machines share the work. A table that is filled in as it is needed (every state
/// is the set of places in the program that can be reached) goes over the text at one
/// look-up per byte, and tells that there is a match, where it ends and roughly where
/// it begins. The exact one then only looks at that piece: it follows every place
/// together with the position where its match began. Neither ever goes back in the
/// text, so there is no pattern that takes forever.
final class RegexScanner {
	private let program: RegexProgram
	private let snapshot: TextSnapshot
	private let count: Int

	// The part of the text that is held in memory.
	private let buffer: UnsafeMutableRawBufferPointer
	private var held = 0..<0

	// The table: `stride` entries for each state.
	private struct State: Hashable {
		/// Places in the program, most wanted first; see `item`.
		var items: [UInt32]
		/// A match may also begin here, less wanted than all of those.
		var canStart: Bool
		/// What the byte before was, where assertions ask for it.
		var before: Before
	}
	private enum Before: UInt8 { case other, lineFeed, carriageReturn, textStart }
	private var states: [State] = []
	private var numbers: [State: Int] = [:]
	private let table: UnsafeMutableBufferPointer<Int32>
	private let stride: Int
	private let stateLimit: Int
	private static let matched: Int32 = 1, dead: Int32 = 2, quiet: Int32 = 4

	/// Which instructions were visited in this step.
	private let visited: UnsafeMutablePointer<Int>
	private let arrived: UnsafeMutablePointer<Int>
	/// Copies of the program's lists, to be read without ceremony.
	private let instructions: UnsafeMutablePointer<RegexProgram.Instruction>
	private let byteTargets: UnsafeMutablePointer<Int32>
	private let byteClasses: UnsafeMutablePointer<UInt8>
	private let isWordByte: UnsafeMutablePointer<Bool>
	private var step = 0
	private var stack: [Int] = []

	init(_ pattern: RegexPattern, _ snapshot: TextSnapshot, blockSize: Int = 1 << 18, stateLimit: Int = 1 << 12) {
		program = pattern.program
		self.snapshot = snapshot
		count = snapshot.count
		buffer = .allocate(byteCount: min(max(blockSize, 64), max(count, 1)), alignment: 1)
		stride = program.classBytes.count + 1
		self.stateLimit = min(stateLimit, max((1 << 20) / stride, 16))
		table = .allocate(capacity: self.stateLimit * stride)
		func copy<Element>(_ list: [Element]) -> UnsafeMutablePointer<Element> {
			let copy = UnsafeMutablePointer<Element>.allocate(capacity: max(list.count, 1))
			copy.initialize(from: list, count: list.count)
			return copy
		}
		let zeros = Array(repeating: 0, count: program.instructions.count)
		visited = copy(zeros)
		arrived = copy(zeros)
		instructions = copy(program.instructions)
		byteTargets = copy(program.byteTargets)
		byteClasses = copy(program.byteClasses)
		// (Only asked for bytes that are characters in every encoding.)
		isWordByte = copy((0..<128).map { ScalarSet.word.contains($0) })
	}

	deinit {
		buffer.deallocate()
		table.deallocate()
		// (Nothing in these needs more than its memory freed.)
		visited.deallocate()
		arrived.deallocate()
		instructions.deallocate()
		byteTargets.deallocate()
		byteClasses.deallocate()
		isWordByte.deallocate()
	}

	/// Where `byteClass` leads from a node of a character's automaton.
	@inline(__always)
	private func target(_ node: Int, _ byteClass: Int) -> Int { Int(byteTargets[node * (stride - 1) + byteClass]) }

	// MARK: Reading

	/// Has the byte at `position` in memory, with a few before it and as many as fit after.
	private func hold(_ position: Int) throws {
		if held.contains(position) { return }
		let from = max(position - 8, 0)
		let range = from..<min(from + buffer.count, count)
		held = 0..<0
		try snapshot.read(range, into: buffer)
		held = range
	}

	@inline(__always)
	private func byte(_ position: Int) throws -> UInt8? {
		guard position >= 0, position < count else { return nil }
		if !held.contains(position) { try hold(position) }
		return buffer[position - held.lowerBound]
	}

	/// The next place after `position` where a character can begin.
	func characterEnd(after position: Int) throws -> Int {
		var next = position + 1
		if program.encoding == .utf8 {
			while next < min(position + 4, count), let byte = try byte(next), byte & 0xC0 == 0x80 { next += 1 }
		}
		return next
	}

	private func isWord(before position: Int) throws -> Bool {
		guard let last = try byte(position - 1) else { return false }
		if last < 0x80 { return ScalarSet.word.contains(UInt32(last)) }
		switch program.encoding {
		case .singleByte(let table): return table[Int(last)].map { ScalarSet.word.contains($0.value) } ?? false
		case .utf8:
			var start = position - 1
			while start > max(position - 4, 0), let byte = try byte(start), byte & 0xC0 == 0x80 { start -= 1 }
			return try word(at: start, length: position - start)
		}
	}

	private func isWord(at position: Int) throws -> Bool {
		guard let first = try byte(position) else { return false }
		if first < 0x80 { return ScalarSet.word.contains(UInt32(first)) }
		switch program.encoding {
		case .singleByte(let table): return table[Int(first)].map { ScalarSet.word.contains($0.value) } ?? false
		case .utf8: return try word(at: position, length: first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : first >= 0xC2 ? 2 : 1)
		}
	}

	/// `position` is between two bytes of one character: nothing begins there.
	private func isInsideCharacter(_ position: Int) throws -> Bool {
		guard program.encoding == .utf8, let next = try byte(position), next & 0xC0 == 0x80 else { return false }
		var start = position - 1
		while start > max(position - 3, 0), let byte = try byte(start), byte & 0xC0 == 0x80 { start -= 1 }
		guard let first = try byte(start), first >= 0xC2 else { return false }
		let length = first >= 0xF0 ? 4 : first >= 0xE0 ? 3 : 2
		guard start + length > position else { return false }
		return try scalar(at: start, length: length) != nil
	}

	private func word(at start: Int, length: Int) throws -> Bool {
		try scalar(at: start, length: length).map { ScalarSet.word.contains($0.value) } ?? false
	}

	private func scalar(at start: Int, length: Int) throws -> Unicode.Scalar? {
		guard length > 1, start + length <= count else { return nil }
		var bytes: [UInt8] = []
		for i in 0..<length { bytes.append(try byte(start + i)!) }
		var decoder = UTF8()
		var iterator = bytes.makeIterator()
		guard case .scalarValue(let scalar) = decoder.decode(&iterator), UTF8.width(scalar) == length else { return nil }
		return scalar
	}

	// MARK: The table

	/// A place in the program: the instruction, and how far into a character's bytes.
	@inline(__always)
	private static func item(_ instruction: Int, _ node: Int) -> UInt32 { UInt32(instruction) << 17 | UInt32(node) }

	private func number(of state: State) -> Int {
		if let known = numbers[state] { return known }
		if states.count == stateLimit {
			// Too many: forget them all and go on.
			states.removeAll(keepingCapacity: true)
			numbers.removeAll(keepingCapacity: true)
		}
		let number = states.count
		states.append(state)
		numbers[state] = number
		table[number * stride..<(number + 1) * stride].update(repeating: -1)
		return number
	}

	private func kind(_ byte: UInt8?) -> Before {
		guard program.hasLineAssertions else { return .other }
		switch byte {
		case nil: return .textStart
		case 0x0A: return .lineFeed
		case 0x0D: return .carriageReturn
		default: return .other
		}
	}

	private static func holds(_ assertion: RegexNode.Assertion, _ before: Before, _ next: UInt8?) -> Bool {
		switch assertion {
		case .lineStart: return before == .lineFeed || before == .textStart
		// Also in front of a CR LF, but not inside it.
		case .lineEnd: return next == nil || next == 0x0D || (next == 0x0A && before != .carriageReturn)
		case .textStart: return before == .textStart
		case .textEnd: return next == nil
		// Not known here; the exact machine finds out.
		case .wordEdge, .noWordEdge: return true
		}
	}

	/// Fills in where `number` goes with a byte of this class (the last class is the end).
	private func work(_ number: Int, _ byteClass: Int) -> Int32 {
		let state = states[number]
		let next = byteClass < program.classBytes.count ? program.classBytes[byteClass] : nil
		step += 1
		var items: [UInt32] = []
		var isMatch = false

		func enter(_ start: Int) {
			stack.append(start)
			while let place = stack.popLast() {
				guard visited[place] != step else { continue }
				visited[place] = step
				let instruction = instructions[place]
				switch instruction.operation {
				case .match:
					isMatch = true
					stack.removeAll(keepingCapacity: true)
					return
				case .save: stack.append(instruction.next)
				case .split:
					stack.append(instruction.other)
					stack.append(instruction.next)
				case .assertion:
					if RegexScanner.holds(instruction.assertion, state.before, next) { stack.append(instruction.next) }
				case .set: if next != nil { advance(place, instruction.argument) }
				}
			}
		}
		func advance(_ place: Int, _ node: Int) {
			let target = self.target(node, byteClass)
			if target == RegexProgram.nowhere { return }
			if target != RegexProgram.accept { return items.append(RegexScanner.item(place, target)) }
			let after = instructions[place].next
			if arrived[after] != step {
				arrived[after] = step
				items.append(RegexScanner.item(after, 0))
			}
		}
		for item in state.items {
			let place = Int(item >> 17), node = Int(item & 0x1FFFF)
			if node == 0 { enter(place) } else if next != nil { advance(place, node) }
			// Whatever is wanted less than this match does not count any more.
			if isMatch { break }
		}
		if state.canStart, !isMatch { enter(program.start) }

		let canStart = state.canStart && !isMatch
		let before = states.count
		let target = self.number(of: State(items: items, canStart: canStart, before: next == nil ? .other : kind(next)))
		let entry = Int32(target) << 3 | (isMatch ? RegexScanner.matched : 0)
			| (items.isEmpty ? (canStart ? RegexScanner.quiet : RegexScanner.dead) : 0)
		// (If the table was emptied just now, there is no such row any more.)
		if states.count >= before { table[number * stride + byteClass] = entry }
		return entry
	}

	/// How far the last `glance` read.
	private var glancedTo = 0

	private enum Glance {
		case none
		case cancelled
		/// There is a match (unless a word edge forbids it) that ends at `end` and
		/// begins at `low` or later.
		case match(low: Int, end: Int)
	}

	/// Looks for the first match that begins at `from` or later, but before `limit`.
	/// With `anchored` it has to begin exactly at `from`, and `limit` is where to give up.
	private func glance(from: Int, limit: Int, anchored: Bool = false, isCancelled: () -> Bool) throws -> Glance {
		guard from < limit else { return .none }
		var state = number(of: State(
			items: anchored ? [RegexScanner.item(program.start, 0)] : [], canStart: !anchored,
			before: kind(from == 0 ? nil : try byte(from - 1))))
		var position = from, low = from, end = -1
		defer { glancedTo = position }
		let classes = byteClasses
		scan: while true {
			if position == limit {
				// No match may begin any more; those that have begun go on.
				var now = states[state]
				if now.canStart {
					if now.items.isEmpty { break }
					now.canStart = false
					state = number(of: now)
				}
			}
			guard position < count else {
				if work(state, stride - 1) & RegexScanner.matched != 0 { end = position }
				break
			}
			if isCancelled() { return .cancelled }
			try hold(position)
			let stop = position < limit ? min(held.upperBound, limit) : held.upperBound
			let base = held.lowerBound
			let isDone = { () -> Bool in
				let bytes = buffer.baseAddress!.assumingMemoryBound(to: UInt8.self)
				let table = self.table.baseAddress!
				while position < stop {
					let byteClass = Int(classes[Int(bytes[position - base])])
					var entry = table[state * stride + byteClass]
					if entry < 0 { entry = work(state, byteClass) }
					if entry & 7 != 0 {
						if entry & RegexScanner.matched != 0 { end = position }
						if entry & RegexScanner.dead != 0 { return true }
						if entry & RegexScanner.quiet != 0 { low = position + 1 }
					}
					state = Int(entry >> 3)
					position += 1
				}
				return false
			}()
			if isDone { break scan }
		}
		return end < 0 ? .none : .match(low: low, end: end)
	}

	// MARK: The exact machine

	private enum Exact {
		case match(Range<Int>, slots: [Int])
		/// None up to here, and none that is still going on.
		case none(resume: Int)
		case cancelled
	}

	/// The first match that begins at `low` or later but before `limit`. Gives up
	/// where nothing is going on any more after `end`.
	private func exact(
		from low: Int, atLeastTo end: Int, limit: Int, withGroups: Bool = false, isCancelled: () -> Bool
	) throws -> Exact {
		// One is kept for the many short pieces it is needed for.
		let machine: Machine
		if withGroups {
			machine = groupMachine ?? Machine(program, width: (program.groups + 1) * 2)
			groupMachine = machine
		} else {
			machine = plainMachine ?? Machine(program, width: 1)
			plainMachine = machine
		}
		var run = Run(machine, instructions, byteTargets, program.classBytes.count)
		let assertsLines = program.hasLineAssertions, assertsWords = program.hasWordEdges
		let isUTF8 = program.encoding == .utf8
		let isWordByte = self.isWordByte, byteClasses = self.byteClasses
		var position = low
		var last = position == 0 ? nil : try byte(position - 1)
		var wasWord = assertsWords ? try isWord(before: position) : false
		while true {
			if position & 0xFFFF == 0, isCancelled() { return .cancelled }
			let mayStart = run.end < 0 && position < limit
			if run.count == 0 {
				if run.end >= 0 { break }
				if !mayStart || position > end { return .none(resume: position) }
			}
			let next = try byte(position)
			if assertsLines { run.before = position == 0 ? .textStart : kind(last) }
			if assertsWords {
				var isWord = false
				run.isInside = false
				if let next {
					if next < 0x80 {
						isWord = isWordByte[Int(next)]
					} else {
						isWord = try self.isWord(at: position)
						run.isInside = isUTF8 && next & 0xC0 == 0x80 ? try isInsideCharacter(position) : false
					}
				}
				run.isEdge = wasWord != isWord
				// After a character of several bytes it takes a look at all of them.
				wasWord = next.map { $0 < 0x80 } ?? true ? isWord : try self.isWord(before: position + 1)
			}
			run.step(at: position, next, next.map { Int(byteClasses[Int($0)]) } ?? -1, start: mayStart ? program.start : nil)
			if position >= count {
				if run.end >= 0 { break }
				return .none(resume: count + 1)
			}
			last = next
			position += 1
		}
		let best = machine.best
		return .match(best[0]..<run.end, slots: withGroups ? Array(UnsafeBufferPointer(start: best, count: machine.width)) : [])
	}

	/// The memory of the exact machine. A thread is a place in the program together
	/// with its slots: where its match began, and with groups where these are.
	private final class Machine {
		let width: Int
		let items: (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>)
		let threadSlots: (UnsafeMutablePointer<Int>, UnsafeMutablePointer<Int>)
		let slots: UnsafeMutablePointer<Int>
		let best: UnsafeMutablePointer<Int>
		let visited: UnsafeMutablePointer<Int>
		let arrived: UnsafeMutablePointer<Int>
		let work: UnsafeMutablePointer<(place: Int, slot: Int, old: Int)>
		/// Steps made so far: what `visited` and `arrived` are compared with.
		var steps = 0

		init(_ program: RegexProgram, width: Int) {
			self.width = width
			let n = program.instructions.count
			func zeros(_ count: Int) -> UnsafeMutablePointer<Int> {
				let memory = UnsafeMutablePointer<Int>.allocate(capacity: count)
				memory.initialize(repeating: 0, count: count)
				return memory
			}
			// At most one thread before each instruction, and one after each of the
			// first three bytes of its character.
			let threads = n * 4 + 4
			items = (.allocate(capacity: threads), .allocate(capacity: threads))
			threadSlots = (zeros(threads * width), zeros(threads * width))
			slots = zeros(width)
			best = zeros(width)
			visited = zeros(n)
			arrived = zeros(n)
			work = .allocate(capacity: n * 3 + 4)
		}

		deinit {
			items.0.deallocate()
			items.1.deallocate()
			for memory in [threadSlots.0, threadSlots.1, slots, best, visited, arrived] { memory.deallocate() }
			work.deallocate()
		}
	}
	private var plainMachine: Machine?
	private var groupMachine: Machine?

	/// One use of the exact machine. (A value with bare pointers: this is the innermost
	/// loop, where every check of an access counts.)
	private struct Run {
		private let machine: Machine
		private let instructions: UnsafeMutablePointer<RegexProgram.Instruction>
		private let byteTargets: UnsafeMutablePointer<Int32>
		private let classes: Int
		private let width: Int
		private var items: UnsafeMutablePointer<UInt32>, laterItems: UnsafeMutablePointer<UInt32>
		private var threadSlots: UnsafeMutablePointer<Int>, laterSlots: UnsafeMutablePointer<Int>
		private let slots: UnsafeMutablePointer<Int>
		private let visited: UnsafeMutablePointer<Int>
		private let arrived: UnsafeMutablePointer<Int>
		/// How many threads there are.
		private(set) var count = 0
		private var later = 0
		private var now = 0
		/// Where the best match so far ends; its slots are in the machine.
		private(set) var end = -1

		// What assertions ask for at this position.
		var before = Before.other
		var isEdge = false
		var isInside = false

		init(
			_ machine: Machine, _ instructions: UnsafeMutablePointer<RegexProgram.Instruction>,
			_ byteTargets: UnsafeMutablePointer<Int32>, _ classes: Int
		) {
			self.machine = machine
			self.instructions = instructions
			self.byteTargets = byteTargets
			self.classes = classes
			width = machine.width
			(items, laterItems) = machine.items
			(threadSlots, laterSlots) = machine.threadSlots
			slots = machine.slots
			visited = machine.visited
			arrived = machine.arrived
		}

		/// Moves every thread over the byte at `position`, and begins one at `start`.
		mutating func step(at position: Int, _ next: UInt8?, _ byteClass: Int, start: Int?) {
			machine.steps += 1
			now = machine.steps
			later = 0
			var isMatch = false
			var thread = 0
			while thread < count {
				let item = items[thread]
				slots.update(from: threadSlots + thread * width, count: width)
				let place = Int(item >> 17), node = Int(item & 0x1FFFF)
				if node == 0 { isMatch = enter(place, position, next, byteClass) } else { advance(place, node, byteClass) }
				// Whatever is wanted less than this match does not count any more.
				if isMatch { break }
				thread += 1
			}
			if let start, !isMatch {
				slots.update(repeating: -1, count: width)
				slots[0] = position
				_ = enter(start, position, next, byteClass)
			}
			swap(&items, &laterItems)
			swap(&threadSlots, &laterSlots)
			count = later
		}

		private mutating func advance(_ place: Int, _ node: Int, _ byteClass: Int) {
			guard byteClass >= 0 else { return }
			let target = Int(byteTargets[node * classes + byteClass])
			if target == RegexProgram.nowhere { return }
			if target != RegexProgram.accept {
				laterItems[later] = RegexScanner.item(place, target)
			} else {
				let after = instructions[place].next
				guard arrived[after] != now else { return }
				arrived[after] = now
				laterItems[later] = RegexScanner.item(after, 0)
			}
			(laterSlots + later * width).update(from: slots, count: width)
			later += 1
		}

		/// Follows everything that takes no byte. True if that leads to a match.
		private mutating func enter(_ start: Int, _ position: Int, _ next: UInt8?, _ byteClass: Int) -> Bool {
			let work = machine.work
			work[0] = (start, -1, 0)
			var waiting = 1
			while waiting > 0 {
				waiting -= 1
				let one = work[waiting]
				if one.slot >= 0 {
					slots[one.slot] = one.old
					continue
				}
				let place = one.place
				guard visited[place] != now else { continue }
				visited[place] = now
				let instruction = instructions[place]
				switch instruction.operation {
				case .match:
					machine.best.update(from: slots, count: width)
					end = position
					return true
				case .save:
					if width > 1 {
						work[waiting] = (0, instruction.argument, slots[instruction.argument])
						waiting += 1
						slots[instruction.argument] = position
					}
					work[waiting] = (instruction.next, -1, 0)
					waiting += 1
				case .split:
					work[waiting] = (instruction.other, -1, 0)
					work[waiting + 1] = (instruction.next, -1, 0)
					waiting += 2
				case .assertion:
					let holds: Bool
					switch instruction.assertion {
					case .wordEdge: holds = isEdge
					case .noWordEdge: holds = !isEdge && !isInside
					default: holds = RegexScanner.holds(instruction.assertion, before, next)
					}
					if holds {
						work[waiting] = (instruction.next, -1, 0)
						waiting += 1
					}
				case .set: advance(place, instruction.argument, byteClass)
				}
			}
			return false
		}
	}

	// MARK: Matches

	private(set) var wasCancelled = false

	/// The match that `glance` found, by trying the places where it can begin with the
	/// table alone; most often it is the first of them. Nil if that takes too many
	/// steps, or if the table cannot tell (word edges).
	private func placed(low: Int, end: Int, limit: Int, isCancelled: () -> Bool) throws -> Range<Int>? {
		guard !program.hasWordEdges else { return nil }
		var allowed = 3 * (end - low) + 64
		var start = low
		while start <= end, start < limit, allowed > 0 {
			if case .match(_, let found) = try glance(from: start, limit: count + 1, anchored: true, isCancelled: isCancelled) {
				return start..<found
			}
			allowed -= glancedTo - start + 8
			start += 1
		}
		return nil
	}

	/// The first match that begins at `from` or later, but before `limit` (up to
	/// `count + 1`: an empty match may be at the very end).
	func match(from: Int, limit: Int, isCancelled: () -> Bool) throws -> Range<Int>? {
		var from = from
		while true {
			switch try glance(from: from, limit: limit, isCancelled: isCancelled) {
			case .none: return nil
			case .cancelled:
				wasCancelled = true
				return nil
			case .match(let low, let end):
				if let range = try placed(low: low, end: end, limit: limit, isCancelled: isCancelled) { return range }
				switch try exact(from: low, atLeastTo: end, limit: limit, isCancelled: isCancelled) {
				case .match(let range, _): return range
				case .cancelled:
					wasCancelled = true
					return nil
				case .none(let resume): from = max(resume, from + 1)
				}
			}
			if from >= limit { return nil }
		}
	}

	/// Where the groups of a match that was found are; nil for one without a part in
	/// it, and nil altogether if there is no such match (any more).
	func groups(of match: Range<Int>) throws -> [Range<Int>?]? {
		guard case .match(let found, let slots) = try exact(
			from: match.lowerBound, atLeastTo: match.upperBound, limit: match.lowerBound + 1, withGroups: true,
			isCancelled: { false }), found == match
		else { return nil }
		return [match] + (0..<program.groups).map { i in
			let low = slots[(i + 1) * 2], high = slots[(i + 1) * 2 + 1]
			return low >= 0 && high >= low ? low..<high : nil
		}
	}

	/// Every match, one after the other, that begins in `starts`. An empty one right
	/// behind the one before does not count.
	func forEach(in starts: Range<Int>, isCancelled: () -> Bool, _ body: (Range<Int>) throws -> Bool) throws {
		var position = starts.lowerBound
		var end = -1
		while position < starts.upperBound, let found = try match(from: position, limit: starts.upperBound, isCancelled: isCancelled) {
			if !found.isEmpty || found.lowerBound != end {
				end = found.upperBound
				if try !body(found) { return }
			}
			position = found.isEmpty ? try characterEnd(after: found.upperBound) : found.upperBound
		}
	}

	/// How many there are. Where they begin does not matter, which saves half of the work.
	func matchCount(isCancelled: () -> Bool) throws -> Int {
		var n = 0
		guard !program.canBeEmpty, !program.hasWordEdges else {
			try forEach(in: 0..<count + 1, isCancelled: isCancelled) { _ in
				n += 1
				return true
			}
			return n
		}
		var position = 0
		while true {
			switch try glance(from: position, limit: count + 1, isCancelled: isCancelled) {
			case .none: return n
			case .cancelled:
				wasCancelled = true
				return n
			case .match(_, let end):
				n += 1
				position = end
			}
		}
	}
}

extension TextSnapshot {
	/// The first match that begins in `starts`; an empty one at `skipped` does not count.
	func firstMatch(
		of pattern: RegexPattern, startingIn starts: Range<Int>, skippingEmptyAt skipped: Int? = nil,
		isCancelled: () -> Bool
	) throws -> Range<Int>? {
		var result: Range<Int>?
		try RegexScanner(pattern, self).forEach(in: starts, isCancelled: isCancelled) {
			if $0.isEmpty, $0.lowerBound == skipped { return true }
			result = $0
			return false
		}
		return result
	}

	/// The last match that begins in `starts`. Goes back piece by piece, each from the
	/// start of a line: what a match is can depend on where the search for it began.
	func lastMatch(of pattern: RegexPattern, startingIn starts: Range<Int>, isCancelled: () -> Bool) throws -> Range<Int>? {
		let scanner = RegexScanner(pattern, self)
		var high = starts.upperBound
		var size = 1 << 16
		while high > starts.lowerBound {
			var low = max(high - size, starts.lowerBound)
			if low > starts.lowerBound {
				let near = max(low - (1 << 20), starts.lowerBound)
				if let line = try lastRange(of: [0x0A], in: near..<min(low, count)) { low = line.upperBound }
			}
			var result: Range<Int>?
			try scanner.forEach(in: low..<high, isCancelled: isCancelled) {
				result = $0
				return true
			}
			if scanner.wasCancelled { return nil }
			if let result { return result }
			high = low
			size = min(size * 2, 1 << 23)
		}
		return nil
	}

	/// What takes the places of `matches`, one after the other, and where each ends.
	/// Nil if cancelled.
	public func replacements(
		for matches: [Range<Int>], with template: RegexTemplate, of pattern: RegexPattern,
		limit: Int = 1 << 30, isCancelled: () -> Bool = { false }
	) throws -> (bytes: [UInt8], ends: [Int])? {
		let scanner = RegexScanner(pattern, self)
		var bytes: [UInt8] = [], ends: [Int] = []
		ends.reserveCapacity(matches.count)
		for (index, match) in matches.enumerated() {
			if index & 0xFF == 0, isCancelled() { return nil }
			let groups = try scanner.groups(of: match)
			for part in template.parts {
				switch part {
				case .bytes(let literal): bytes += literal
				case .group(let number):
					guard let range = groups?[number] else { continue }
					guard bytes.count + range.count <= limit else {
						throw RawEditError.regex(CodedText(.regexReplacementTooLong))
					}
					bytes += try self.bytes(in: range)
				}
			}
			ends.append(bytes.count)
		}
		return (bytes, ends)
	}
}
