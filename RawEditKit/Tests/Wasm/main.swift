import Foundation

// FILE NAME WRAPS SEED STEPS EVERY: prints a mark of all there is after each EVERY steps.
let words = CommandLine.arguments
let numbers = words[3...].map { Int($0)! }
let trial = try Trial(
	[UInt8](Data(contentsOf: URL(fileURLWithPath: words[1]))), path: words[2], wraps: numbers[0], columns: 100, rows: 40,
	seed: numbers[1])
let start = Date()
for step in stride(from: numbers[3], through: numbers[2], by: numbers[3]) {
	for _ in 0..<numbers[3] { try trial.step() }
	print(step, String(try trial.all(), radix: 16))
}
if words[2].hasSuffix(".md") {
	print("page", String(pageMark([UInt8](try Data(contentsOf: URL(fileURLWithPath: words[1])))), radix: 16))
}
let time = Int(Date().timeIntervalSince(start) * 1000)
FileHandle.standardError.write(Data(
	"native \(words[2]) \(numbers[0]): \(trial.pieces) pieces, \(trial.size) bytes, counts \(trial.counts), \(time) ms\n".utf8))
