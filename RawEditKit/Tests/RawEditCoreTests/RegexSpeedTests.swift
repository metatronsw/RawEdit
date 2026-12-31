import Foundation
import Testing
@testable import RawEditCore
@testable import RawEditText

/// Prints how fast searches go over a file: RAWEDIT_REGEX_BENCH=file swift test -c release …
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_REGEX_BENCH"] != nil))
func measureRegularExpressions() throws {
	let path = ProcessInfo.processInfo.environment["RAWEDIT_REGEX_BENCH"]!
	let snapshot = try Document(path: path, options: .init(memory: .always)).snapshot()
	let megabytes = Double(snapshot.count) / 1e6
	func measure(_ name: String, _ work: () throws -> Int) rethrows {
		let start = DispatchTime.now().uptimeNanoseconds
		let n = try work()
		let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
		print("SPEED \(name): \(n) in \(String(format: "%.2f s, %.0f MB/s", seconds, megabytes / seconds))")
	}
	try measure("exact Tolsztoj, count") { try snapshot.matchCount(of: .exact(Array("Tolsztoj".utf8)))! }
	for text in ["Tolsztoj", "nincsilyen\\d", "\\w+ \\w+", "^.*herceg.*$", "[A-Z][a-z]+ herceg", "\\bherceg\\b", "\\b\\w+\\b", "(a|e|i)+[^ ]*x", "\\d{4}"] {
		let pattern = SearchPattern.regex(try RegexPattern(text))
		try measure("\(text), count") { try snapshot.matchCount(of: pattern)! }
		try measure("\(text), all ranges") { try snapshot.ranges(of: pattern, limit: 5_000_000).count }
	}
	try measure("compiling \\w+, both cases") {
		for _ in 0..<100 { _ = try RegexPattern("\\w+", ignoresCase: true) }
		return 100
	}
}
