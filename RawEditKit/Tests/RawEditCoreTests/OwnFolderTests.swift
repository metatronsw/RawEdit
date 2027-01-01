#if !os(Windows)
import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

/// A file that may be written, in a folder where nothing may be put: what a program gets on iOS
/// when the user picks one file.
private final class LoneFile {
	let dir = TempDir()
	let own = TempDir()
	let path: String

	init(_ bytes: [UInt8]) {
		let folder = dir.url.appendingPathComponent("theirs")
		try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		path = folder.appendingPathComponent("a.txt").path
		FileManager.default.createFile(atPath: path, contents: Data(bytes))
		chmod(folder.path, 0o555)
	}
	deinit { chmod((path as NSString).deletingLastPathComponent, 0o755) }

	func open(inMemory: Bool, _ fault: Fault? = nil, journal: Bool = true) throws -> Document {
		var tuning = fault.map(faultyTuning) ?? smallTuning
		tuning.journalDirectory = own.url.path
		return try Document(path: path, options: .init(memory: inMemory ? .always : .never, journal: journal), tuning: tuning)
	}
	var ownFiles: [String] { try! FileManager.default.contentsOfDirectory(atPath: own.url.path) }
	/// Root may write anywhere.
	var isLone: Bool { !FileManager.default.isWritableFile(atPath: (path as NSString).deletingLastPathComponent) }
}

@Test func aFileIsSavedWhereNothingCanBePutBesideIt() throws {
	for (inMemory, journal) in [(true, true), (false, true), (true, false), (false, false)] {
		let file = LoneFile(Array("one two three".utf8))
		guard file.isLone else { return }
		let before = inode(file.path)
		let doc = try file.open(inMemory: inMemory, journal: journal)
		doc.insert(Array("zero ".utf8), at: 0)
		#expect(file.ownFiles.count == (journal ? 1 : 0) && doc.journalProblem == nil)
		let plan = try doc.save(mode: .safeRewrite)
		#expect(plan.strategy == .rewrite && contents(file.path) == Array("zero one two three".utf8))
		#expect(inode(file.path) == before && !doc.isModified && !doc.hasChangedOnDisk())
		#expect(file.ownFiles.isEmpty, "\(file.ownFiles)")
		// And goes on from there, also with a shorter one.
		doc.delete(4..<18)
		try doc.save(mode: .safeRewrite)
		#expect(try contents(file.path) == Array("zero".utf8) && content(doc) == Array("zero".utf8))
		doc.closeJournal()
		#expect(file.ownFiles.isEmpty)
	}
}

@Test func anInterruptedSaveOverTheFileIsFinished() throws {
	let initial = Array("The quick brown fox jumps over the lazy dog.".utf8)
	for inMemory in [true, false] {
		var points = 0, finished = 0
		while true {
			let file = LoneFile(initial)
			guard file.isLone else { return }
			let fault = Fault()
			let doc = try file.open(inMemory: inMemory, fault)
			doc.insert(Array("Look! ".utf8), at: 0)
			doc.delete(20..<26)
			let expected = try content(doc)
			fault.arm(allowing: points)
			let label: Comment = "inMemory \(inMemory), after \(points) writes"
			if (try? doc.save(mode: .safeRewrite)) != nil {
				#expect(contents(file.path) == expected && file.ownFiles.isEmpty, label)
				break
			}
			if points % 2 == 0, doc.journalProblem != nil, fault.tripped, contents(file.path) != initial {
				// The same document tries again.
				fault.arm(allowing: 1 << 20)
				try doc.save(mode: .safeRewrite)
				#expect(contents(file.path) == expected && file.ownFiles.isEmpty && !doc.isModified, label)
				#expect(try content(doc) == expected, label)
				points += 1
				continue
			}
			doc.abandonJournal()
			let again = try file.open(inMemory: inMemory)
			switch again.foundJournal {
			case .interruptedSave:
				finished += 1
				try again.finishInterruptedSave()
			case .edits:
				#expect(contents(file.path) == initial, label)
				try again.restoreFoundJournal()
				#expect(try content(again) == expected, label)
				try again.save(mode: .safeRewrite)
			default: Issue.record("\(label): \(String(describing: again.foundJournal))")
			}
			#expect(try contents(file.path) == expected && content(again) == expected, label)
			#expect(file.ownFiles.isEmpty, label)
			points += 1
			#expect(points < 1000)
		}
		#expect(finished > 3)
	}
}

@Test func theJournalIsFoundAfterTheAppHasMoved() throws {
	let one = "/var/mobile/Containers/Data/Application/\(UUID().uuidString)/Documents/a.txt"
	let two = "/var/mobile/Containers/Data/Application/\(UUID().uuidString)/Documents/a.txt"
	#expect(JournalLocation.settled(one) == JournalLocation.settled(two))
	#expect(JournalLocation.settled("/Users/me/Containers/Data/a/b.txt") == "/Users/me/Containers/Data/a/b.txt")

	// The folder of an app gets another name between two runs.
	let dir = TempDir()
	func home(_ name: String) -> URL { dir.url.appendingPathComponent("Containers/Data/Application/\(name)") }
	let old = home(UUID().uuidString), new = home(UUID().uuidString)
	for beside in [true, false] {
		let from = beside ? old : new, to = beside ? new : old
		let documents = from.appendingPathComponent("Documents")
		try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
		let path = documents.appendingPathComponent("a.txt").path
		FileManager.default.createFile(atPath: path, contents: Data("text".utf8))
		var tuning = smallTuning
		tuning.journalDirectory = from.appendingPathComponent("Library/Journals").path
		if !beside { chmod(documents.path, 0o555) }
		let doc = try journaled(path, inMemory: true, tuning: tuning)
		doc.insert(Array("more ".utf8), at: 0)
		doc.abandonJournal()
		chmod(documents.path, 0o755)
		try? FileManager.default.removeItem(at: to)
		try FileManager.default.moveItem(at: from, to: to)
		tuning.journalDirectory = to.appendingPathComponent("Library/Journals").path
		let again = try journaled(to.appendingPathComponent("Documents/a.txt").path, inMemory: true, tuning: tuning)
		try again.restoreFoundJournal()
		#expect(try content(again) == Array("more text".utf8))
		again.closeJournal()
		try FileManager.default.removeItem(at: to)
	}
}

@Test func aRestingJournalIsWholeAndNotHeld() throws {
	let dir = TempDir()
	let path = dir.file("a", Array("text".utf8))
	let doc = try journaled(path, inMemory: true)
	doc.insert(Array("A".utf8), at: 0)
	doc.restJournal()
	let other = try openFile(path: journalPath(path), mode: .readWrite)
	#expect(other.tryLock())
	other.unlock()
	doc.wakeJournal()
	#expect(!other.tryLock())
	doc.insert(Array("B".utf8), at: 0)
	doc.restJournal()
	// The system ends the program here.
	doc.abandonJournal()
	let again = try journaled(path, inMemory: true)
	try again.restoreFoundJournal()
	#expect(try content(again) == Array("BAtext".utf8))
}

#if canImport(Darwin)
@Test func filesAreUsedInAgreementWithOthers() throws {
	let dir = TempDir()
	let path = dir.file("a", Array("text".utf8))
	var options = Document.Options(memory: .never, journal: true)
	options.coordinates = true
	let doc = try Document(path: path, options: options)
	doc.insert(Array("some ".utf8), at: 0)
	try doc.save()
	#expect(contents(path) == Array("some text".utf8))
	let copy = dir.url.appendingPathComponent("b").path
	try doc.save(to: copy)
	doc.insert(Array("!".utf8), at: doc.count)
	try doc.save(mode: .safeRewrite)
	#expect(contents(copy) == Array("some text!".utf8) && contents(path) == Array("some text".utf8))
	try Data("other".utf8).write(to: URL(fileURLWithPath: copy))
	try doc.reloadFromDisk()
	#expect(try content(doc) == Array("other".utf8))
	#expect(throws: RawEditError.self) { try Document(path: dir.url.appendingPathComponent("none").path, options: options) }
}
#endif
#endif
