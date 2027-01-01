import Foundation
import Testing
import RawEditCore
@testable import RawEditEditor
@testable import RawEditSession

@Test func textIsConvertedInPiecesOfAnySize() {
	let text = "\u{FEFF}Árvíztűrő tükörfúrógép €, 日本 🙂 end"
	let bytes = Array(text.utf8)
	for to in [TextEncoding.latin1, .latin2, .windows1250, .windows1252] {
		let wanted = to.encode(String(text.dropFirst()))
		for size in 1...9 {
			var converter = TextConverter(from: .utf8, to: to, mark: bytes.count - 3), new: [UInt8] = []
			for start in stride(from: 0, to: bytes.count, by: size) {
				let end = min(start + size, bytes.count)
				new += converter.convert(Array(bytes[start..<end]), isLast: end == bytes.count)
			}
			#expect(new == wanted && converter.hasChanged && converter.newMark == wanted.count - 3)
			#expect(converter.lost == wanted.filter { $0 == 0x3F }.count)
			// And back.
			var back = TextConverter(from: to, to: .utf8)
			#expect(back.convert(wanted, isLast: true) == Array(to.string(from: wanted).utf8) && back.lost == 0)
		}
	}
	// Bytes that are not valid are lost too, each by itself.
	var broken = TextConverter(from: .utf8, to: .latin1)
	#expect(broken.convert([0x41, 0xC3, 0x28, 0xE6, 0x97], isLast: true) == [0x41, 0x3F, 0x28, 0x3F, 0x3F] && broken.lost == 3)
}

private func files(in folder: TempDir) -> [String] { try! FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() }

@Test func savingAsConverts() throws {
	for memory in [Document.Options.Memory.automatic, .never] {
		let folder = TempDir(), text = "őű é end\n"
		var options = LaunchOptions()
		options.memory = memory
		let host = try Harness(options, path: folder.file("a.txt", text)), session = host.session
		session.perform(.move(.documentEnd))
		session.perform(.insert(text: "ő"))
		session.perform(.saveAs(path: folder.path("b.txt"), encoding: .latin2))
		host.settle { session.document.path == folder.path("b.txt") }
		let new = TextEncoding.latin2.encode(text + "ő")
		#expect(FileManager.default.contents(atPath: folder.path("b.txt")) == Data(new))
		#expect(session.editor.encoding == .latin2 && session.editor.cursor == new.count && !session.document.isModified)
		#expect(session.messageTexts.first?.code == .savedConverted && session.document.isInMemory == (memory == .automatic))
		// The file it came from is as it was, and nothing else is left.
		#expect(contents(folder.path("a.txt")) == text && files(in: folder) == ["a.txt", "b.txt"])

		// It goes on in the new encoding, also over the same file.
		session.perform(.insert(text: "ű"))
		session.perform(.save)
		#expect(FileManager.default.contents(atPath: folder.path("b.txt")) == Data(new + [0xFB]))
		session.confirmsOverwrite = false
		session.perform(.saveAs(path: folder.path("b.txt"), encoding: .utf8))
		host.settle { session.editor.encoding == .utf8 }
		#expect(contents(folder.path("b.txt")) == text + "őű" && files(in: folder) == ["a.txt", "b.txt"])
	}
}

@Test func whatAnEncodingDoesNotHaveIsAskedAbout() throws {
	let folder = TempDir()
	let host = try Harness(path: folder.file("a.txt", "日本 ő")), session = host.session
	func isAsking() -> Bool { if case .choice(let choice) = session.interaction { return choice.coded.code == .askLost } else { return false } }
	session.perform(.saveAs(path: folder.path("b.txt"), encoding: .latin1))
	host.settle(until: isAsking)
	#expect(isAsking())
	session.answer(choice: "n")
	#expect(files(in: folder) == ["a.txt"] && session.document.path == folder.path("a.txt") && session.editor.encoding == .utf8)
	session.perform(.saveAs(path: folder.path("b.txt"), encoding: .latin1))
	host.settle(until: isAsking)
	session.answer(choice: "y")
	#expect(contents(folder.path("b.txt")) == "?? ?" && session.editor.encoding == .latin1)
}

@Test func plainLettersKeepTheirUndoHistory() throws {
	let folder = TempDir()
	let host = try Harness(path: nil), session = host.session
	session.perform(.insert(text: "plain"))
	session.perform(.save)
	session.answer(savePath: folder.path("new.txt"), encoding: .windows1250)
	host.settle { session.document.path != nil }
	#expect(contents(folder.path("new.txt")) == "plain" && session.editor.encoding == .windows1250)
	session.perform(.undo)
	#expect(host.text == "")
}

@Test func aConversionCanBeCancelled() throws {
	let folder = TempDir(), path = folder.path("big.txt")
	try Data(String(repeating: "őűáé\n", count: 3_000_000).utf8).write(to: URL(fileURLWithPath: path))
	let host = try Harness(path: path), session = host.session
	session.perform(.saveAs(path: folder.path("b.txt"), encoding: .latin2))
	#expect(host.isBusy)
	session.cancelBusy()
	// The thread may not even have begun.
	let start = Date()
	while files(in: folder) != ["big.txt"] && Date().timeIntervalSince(start) < 20 || Date().timeIntervalSince(start) < 0.5 {
		Thread.sleep(forTimeInterval: 0.02)
		session.drain()
	}
	#expect(files(in: folder) == ["big.txt"] && session.document.path == path && session.editor.encoding == .utf8)
}

@Test func closingSavesWhereItIsTold() throws {
	for (name, encoding) in [("a.txt", TextEncoding.utf8), ("b.txt", .utf8), ("a.txt", .latin2)] {
		let folder = TempDir()
		let host = try Harness(path: folder.file("a.txt", "é")), session = host.session
		session.perform(.insert(text: "ő"))
		session.perform(.quit)
		session.confirmsOverwrite = false
		session.answerUnsaved(savePath: folder.path(name), encoding: encoding)
		host.settle { session.isFinished }
		#expect(session.isFinished && FileManager.default.contents(atPath: folder.path(name)) == Data(encoding.encode("őé")))
		#expect(files(in: folder) == (name == "a.txt" ? ["a.txt"] : ["a.txt", "b.txt"]))
	}
}
