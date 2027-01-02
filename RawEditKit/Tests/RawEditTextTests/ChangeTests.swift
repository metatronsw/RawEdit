import Foundation
import Testing

@testable import RawEditCore
@testable import RawEditText

/// Always the same numbers for the same seed.
struct Dice: RandomNumberGenerator {
	var state: UInt64
	init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 }
	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
	mutating func roll(_ n: Int) -> Int { Int.random(in: 0..<max(n, 1), using: &self) }
}

private func text(_ buffer: TextBuffer) throws -> String {
	String(decoding: try buffer.bytes(in: 0..<buffer.count), as: UTF8.self)
}
private func change(_ offset: Int, _ removed: Int, _ inserted: String) -> TextChange {
	TextChange(offset: offset, removed: removed, inserted: Array(inserted.utf8))
}

/// Replacements that fit a text of `count` bytes, one after the other.
private func randomChanges(_ count: Int, _ dice: inout Dice) -> [TextChange] {
	var count = count
	return (0..<1 + dice.roll(4)).map { _ in
		let offset = dice.roll(count + 1)
		let removed = dice.roll(3) == 0 ? 0 : dice.roll(min(count - offset, 6) + 1)
		let inserted = (0..<dice.roll(5)).map { _ in UInt8(97 + dice.roll(26)) }
		count += inserted.count - removed
		return TextChange(offset: offset, removed: removed, inserted: inserted)
	}
}

@Test func changesComeTogetherInEitherOrder() throws {
	var dice = Dice(1)
	for round in 0..<20_000 {
		let base = (0..<dice.roll(30)).map { _ in UInt8(65 + dice.roll(26)) }
		let a = randomChanges(base.count, &dice), b = randomChanges(base.count, &dice)
		// Made one by one, and all at once.
		var slowly = base
		for change in a { slowly.replaceSubrange(change.offset..<change.offset + change.removed, with: change.inserted) }
		let withA = try TextChange.apply(a, to: base)
		#expect(withA == slowly)
		// Written shortly it says the same, and is written the same again.
		let short = Delta(a).changes
		#expect(Delta(short).changes == short)
		#expect(try TextChange.apply(short, to: base) == withA)
		let withB = try TextChange.apply(b, to: base)
		let first = try TextChange.apply(TextChange.moved(b, over: a, othersFirst: true), to: withA)
		let second = try TextChange.apply(TextChange.moved(a, over: b, othersFirst: false), to: withB)
		if first != second { Issue.record("round \(round): \(base) \(a) \(b)"); return }
	}
}

@Test func takesWhatWasChanged() throws {
	let buffer = TextBuffer(bytes: Array("one two three".utf8))
	#expect(buffer.takeChanges() == nil)
	buffer.insert(Array("x".utf8), at: 0)
	#expect(buffer.takeChanges() == nil)
	buffer.collectsChanges = true
	buffer.replace(5..<8, with: Array("2".utf8))
	buffer.insert(Array("!".utf8), at: buffer.count)
	#expect(buffer.takeChanges() == ChangeBatch(number: 1, changes: [change(14, 0, "!"), change(5, 3, "2")]))
	#expect(buffer.takeChanges() == nil)
	_ = buffer.undo()
	#expect(buffer.takeChanges() == ChangeBatch(number: 2, changes: [change(12, 1, "")]))
	#expect(buffer.unacknowledged.map(\.number) == [1, 2])
	buffer.acknowledge(upTo: 1)
	#expect(buffer.unacknowledged.map(\.number) == [2])
	// Every match replaced: only the matches, not what is between them.
	let many = TextBuffer(bytes: Array("a-b-c-d".utf8))
	many.collectsChanges = true
	many.replace(ranges: [1..<2, 3..<4, 5..<6], with: Array("::".utf8))
	#expect(many.takeChanges()?.changes == [change(5, 1, "::"), change(3, 1, "::"), change(1, 1, "::")])
	_ = many.undo()
	#expect(many.takeChanges()?.changes == [change(7, 2, "-"), change(4, 2, "-"), change(1, 2, "-")])
	#expect(throws: RawEditError.self) { try many.apply([change(8, 0, "x")]) }
	#expect(throws: RawEditError.self) { try many.apply([change(6, 2, "")]) }
}

@Test func undoLeavesWhatOthersWrote() throws {
	let buffer = TextBuffer(bytes: Array("0123456789".utf8))
	buffer.replace(3..<6, with: Array("abc".utf8))
	#expect(try text(buffer) == "012abc6789")
	// Into the middle of what was put in here, before it, and over its end.
	try buffer.apply([change(4, 0, "XY")])
	try buffer.apply([change(0, 1, "Z")])
	try buffer.apply([change(7, 2, "")])
	#expect(try text(buffer) == "Z12aXYb789")
	#expect(buffer.isModified)
	_ = buffer.undo()
	#expect(try text(buffer) == "Z12345XY789")
	_ = buffer.redo()
	#expect(try text(buffer) == "Z12aXYb789")
	_ = buffer.undo()
	#expect(!buffer.canUndo)
	// Between two places of one step.
	let many = TextBuffer(bytes: Array("a-b-c".utf8))
	many.replace(ranges: [1..<2, 3..<4], with: Array("+".utf8))
	try many.apply([change(2, 1, "B")])
	_ = many.undo()
	#expect(try text(many) == "a-B-c")
	_ = many.redo()
	#expect(try text(many) == "a+B+c")
	// A step of which nothing is left is passed over.
	let gone = TextBuffer(bytes: Array("abc".utf8))
	gone.insert(Array("1".utf8), at: 0)
	gone.insert(Array("2".utf8), at: 4)
	try gone.apply([change(4, 1, "")])
	#expect(gone.undo() != nil)
	#expect(try text(gone) == "abc")
}

/// Every character is another one, so that it can be told what became of each.
@Test func undoAgainstOthersIsRightCharacterByCharacter() throws {
	struct Step { var put: Set<UInt32>, taken: Set<UInt32> }
	for seed in 0..<400 {
		var dice = Dice(seed + 100)
		var nextCharacter: UInt32 = 0x4E00
		func fresh(_ n: Int) -> [UInt32] { defer { nextCharacter += UInt32(n) }; return (0..<n).map { nextCharacter + UInt32($0) } }
		func utf8(_ values: [UInt32]) -> [UInt8] { Array(String(String.UnicodeScalarView(values.map { Unicode.Scalar($0)! })).utf8) }
		let buffer = TextBuffer(bytes: utf8(fresh(20)))
		func now() throws -> [UInt32] { try text(buffer).unicodeScalars.map(\.value) }
		var undone: [Step] = [], done: [Step] = []
		var goneForGood: Set<UInt32> = []
		for _ in 0..<60 {
			let before = try now()
			let from = dice.roll(before.count + 1), length = dice.roll(min(before.count - from, 5) + 1), new = fresh(dice.roll(4))
			switch dice.roll(6) {
			case 0, 1:
				if length == 0, new.isEmpty { continue }
				let joins = dice.roll(3) == 0
				let count = buffer.undoStack.count
				buffer.replace(from * 3..<(from + length) * 3, with: utf8(new), coalesce: joins)
				let step = Step(put: Set(new), taken: Set(before[from..<from + length]))
				undone = []
				if buffer.undoStack.count == count, var last = done.popLast() {
					last.taken.formUnion(step.taken.subtracting(last.put))
					last.put = last.put.subtracting(step.taken).union(step.put)
					done.append(last)
				} else { done.append(step) }
			case 2:
				guard before.count > 6 else { continue }
				let ranges = [0..<1, 2..<4, 5..<6]
				buffer.replace(ranges: ranges.map { $0.lowerBound * 3..<$0.upperBound * 3 }, with: utf8(new + fresh(3)), ends: [3, 6, new.count * 3 + 9])
				let after = try now()
				done.append(Step(put: Set(after).subtracting(before), taken: Set(before).subtracting(after)))
				undone = []
			case 3:
				try buffer.apply([TextChange(offset: from * 3, removed: length * 3, inserted: utf8(new))])
				let lost = Set(before[from..<from + length])
				goneForGood.formUnion(lost)
				for i in done.indices { done[i].put.subtract(lost) }
				for i in undone.indices { undone[i].put.subtract(lost) }
			case 4:
				var step: Step?
				while let last = done.popLast() { if !last.put.isEmpty || !last.taken.isEmpty { step = last; break } }
				#expect((buffer.undo() != nil) == (step != nil))
				guard let step else { continue }
				let wanted = Set(before).subtracting(step.put).union(step.taken)
				if Set(try now()) != wanted { Issue.record("seed \(seed): undo"); return }
				undone.append(Step(put: step.taken, taken: step.put))
			default:
				var step: Step?
				while let last = undone.popLast() { if !last.put.isEmpty || !last.taken.isEmpty { step = last; break } }
				#expect((buffer.redo() != nil) == (step != nil))
				guard let step else { continue }
				let wanted = Set(before).subtracting(step.put).union(step.taken)
				if Set(try now()) != wanted { Issue.record("seed \(seed): redo"); return }
				done.append(Step(put: step.taken, taken: step.put))
			}
			let after = try now()
			#expect(Set(after).count == after.count)
			#expect(goneForGood.isDisjoint(with: after))
			// What was there from the beginning never changes its order.
			let old = after.filter { $0 < 0x4E00 + 20 }
			#expect(old == old.sorted())
		}
	}
}

/// Some programs with the same text, and the one that decides on the order. Everything that is
/// sent arrives late.
private final class Exchange {
	final class Client {
		var document: Document
		/// From the server: changes of others, or how many of its own batches were accepted.
		var incoming: [(changes: [TextChange]?, accepted: Int)] = []
		/// To the server, with how many changes of others had come in by then.
		var outgoing: [(batch: ChangeBatch, known: Int)] = []
		var known = 0
		/// At the server: changes of others that the client had not heard of, carried over its batches.
		var unheard: [[TextChange]] = []
		var dropped = 0
		let path: String
		/// What the program around it stored last.
		var stored: [UInt8]
		init(_ bytes: [UInt8], path: String) {
			(document, self.path, stored) = (Document(bytes: bytes, journalPath: path, name: "text"), path, bytes)
			document.collectsChanges = true
		}
	}
	var server: [UInt8]
	var clients: [Client]
	var dice: Dice
	var restored = 0

	init(seed: Int, folder: String) {
		dice = Dice(seed)
		server = Array("The quick brown fox jumps over the lazy dog.\nAnd again.\n".utf8)
		let start = server
		clients = (0..<3).map { Client(start, path: "\(folder)/\(seed)-\($0)") }
	}

	func edit(_ document: Document) {
		let count = document.count
		let from = dice.roll(count + 1), to = min(from + dice.roll(6), count)
		let letters = (0..<dice.roll(4)).map { _ in UInt8(97 + dice.roll(26)) }
		switch dice.roll(9) {
		case 0, 1, 2: document.replace(from..<to, with: letters, coalesce: dice.roll(2) == 0)
		case 3: document.insert(letters, at: from)
		case 4:
			guard count > 9 else { break }
			if dice.roll(2) == 0 { document.replace(ranges: [1..<2, 4..<4, 5..<8], with: letters) } else {
				document.replace(ranges: [1..<2, 4..<4, 5..<8], withEach: letters, coalesce: dice.roll(2) == 0)
			}
		case 5: document.groupingUndo { document.replace(from..<to, with: letters); document.insert([65], at: 0) }
		case 6, 7: _ = document.undo()
		default: _ = document.redo()
		}
	}

	func toServer(_ client: Client) throws {
		guard !client.outgoing.isEmpty else { return }
		let (batch, known) = client.outgoing.removeFirst()
		client.unheard.removeFirst(known - client.dropped)
		client.dropped = known
		var changes = batch.changes
		for i in client.unheard.indices {
			let before = changes
			changes = TextChange.moved(before, over: client.unheard[i], othersFirst: true)
			client.unheard[i] = TextChange.moved(client.unheard[i], over: before, othersFirst: false)
		}
		server = try TextChange.apply(changes, to: server)
		for other in clients {
			if other === client {
				other.incoming.append((nil, batch.number))
			} else {
				other.incoming.append((changes, 0))
				other.unheard.append(changes)
			}
		}
	}

	func toClient(_ client: Client) throws {
		guard !client.incoming.isEmpty else { return }
		let (changes, accepted) = client.incoming.removeFirst()
		if let changes {
			let before = try client.document.bytes(in: 0..<client.document.count)
			let here = try client.document.apply(changes)
			#expect(try TextChange.apply(here, to: before) == client.document.bytes(in: 0..<client.document.count))
			client.known += 1
		} else {
			client.document.acknowledge(upTo: accepted)
		}
	}

	func send(_ client: Client) {
		if let batch = client.document.takeChanges() { client.outgoing.append((batch, client.known)) }
	}

	/// The program goes down and gets its text back from what it stored and the journal.
	func crash(_ client: Client) throws {
		let old = client.document
		guard old.journal.writer != nil else { return }
		let before = try old.bytes(in: 0..<old.count)
		let sent = old.unacknowledged
		old.abandonJournal()
		let new = Document(bytes: client.stored, journalPath: client.path, name: "text")
		guard new.foundJournal != nil else {
			// Nothing but what is on its way was in it.
			#expect(before == client.stored)
			new.outgoing = old.outgoing
			client.document = new
			return
		}
		let result = try new.restoreFoundJournal()
		#expect(result.complete)
		#expect(try new.bytes(in: 0..<new.count) == before)
		#expect(new.unacknowledged == sent)
		#expect(new.outgoing?.pending.changes == old.outgoing?.pending.changes)
		#expect(new.outgoing?.lastNumber == old.outgoing?.lastNumber)
		client.document = new
		restored += 1
	}

	func run(steps: Int, crashes: Bool) throws {
		for _ in 0..<steps {
			let client = clients[dice.roll(clients.count)]
			switch dice.roll(12) {
			case 0...4: edit(client.document)
			case 5, 6: send(client)
			case 7, 8: try toServer(client)
			case 9, 10: try toClient(client)
			default:
				if dice.roll(3) == 0 {
					let document = client.document
					client.stored = try document.bytes(in: 0..<document.count)
					_ = try document.markSaved(contentVersion: document.contentVersion)
				} else if crashes { try crash(client) }
			}
		}
		// Everything arrives.
		while clients.contains(where: { !$0.outgoing.isEmpty || !$0.incoming.isEmpty || $0.document.outgoing?.pending.isEmpty == false }) {
			for client in clients { send(client); try toServer(client); try toClient(client) }
		}
		for client in clients {
			#expect(try client.document.bytes(in: 0..<client.document.count) == server)
			#expect(client.document.unacknowledged.isEmpty)
			client.document.closeJournal()
		}
	}
}

@Test func everybodyEndsUpWithTheSameText() throws {
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString)")
	try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	defer { try? FileManager.default.removeItem(at: folder) }
	var restored = 0
	for seed in 0..<150 {
		let exchange = Exchange(seed: seed, folder: folder.path)
		try exchange.run(steps: 300, crashes: seed % 2 == 0)
		restored += exchange.restored
	}
	#expect(restored > 100)
}

/// After a crash the history is the same too, step by step.
@Test func journalBringsBackTheHistoryWithOutsideChanges() throws {
	let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawedit-\(UUID().uuidString)")
	try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
	defer { try? FileManager.default.removeItem(at: folder) }
	for seed in 0..<150 {
		var dice = Dice(seed + 5000)
		let bytes = Array("0123456789 abcdefghijklmnopqrstuvwxyz".utf8), path = folder.path + "/\(seed)"
		let exchange = Exchange(seed: seed, folder: folder.path)
		let document = Document(bytes: bytes, journalPath: path, name: "a")
		// Half of them never collect: the journal has to change its kind on the way, and history starts there.
		document.collectsChanges = seed % 2 == 0
		if seed % 2 == 1 { try document.apply([change(0, 0, "+")]) }
		for _ in 0..<60 {
			if dice.roll(3) == 0 {
				let size = document.count - (document.outgoing?.growth ?? 0)
				try document.apply(randomChanges(size, &dice))
			} else { exchange.edit(document) }
		}
		let content = try text(document)
		document.abandonJournal()
		let again = Document(bytes: bytes, journalPath: path, name: "a")
		#expect(again.foundJournal != nil)
		guard again.foundJournal != nil else { continue }
		#expect(try again.restoreFoundJournal().complete)
		#expect(try text(again) == content)
		#expect(again.undoStack.count == document.undoStack.count && again.redoStack.count == document.redoStack.count)
		while document.undo() != nil {
			#expect(again.undo() != nil)
			#expect(try text(again) == text(document))
		}
		#expect(again.undo() == nil)
		while document.redo() != nil {
			#expect(again.redo() != nil)
			#expect(try text(again) == text(document))
		}
		again.closeJournal()
	}
}
