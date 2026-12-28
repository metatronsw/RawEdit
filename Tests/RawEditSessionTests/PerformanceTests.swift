import Foundation
import Testing
import RawEditCore
import RawEditEditor
import RawEditSession

/// Times what a user does, on files of several sizes, with and without the edit
/// journal. Not a pass/fail test: it prints a table. Other programs running on
/// the machine make single numbers unreliable, so every operation is repeated
/// and reported as median and worst.
///
///     RAWEDIT_BENCH=/folder/on/a/real/disk  (not a RAM disk: fsync must cost)
///     RAWEDIT_BENCH_SOURCE=/some/big/text/file  (its start is copied)
///     RAWEDIT_BENCH_SIZES=1M,100M,10G
///     RAWEDIT_BENCH_SUFFIX=conf  (the file's extension, which chooses the syntax colours; default txt)
///     swift test -c release -Xswiftc -enable-testing --filter measureEverydayWork
@Test(.enabled(if: ProcessInfo.processInfo.environment["RAWEDIT_BENCH"] != nil))
func measureEverydayWork() throws {
    let environment = ProcessInfo.processInfo.environment
    let folder = environment["RAWEDIT_BENCH"]!
    let source = environment["RAWEDIT_BENCH_SOURCE"]!
    let sizes = (environment["RAWEDIT_BENCH_SIZES"] ?? "1M,100M").split(separator: ",").compactMap {
        LaunchOptions.byteSize(String($0))
    }
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    var report = ""
    func say(_ line: String) {
        print(line)
        report += line + "\n"
        try? report.write(toFile: folder + "/results.txt", atomically: true, encoding: .utf8)
    }

    func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
    /// Milliseconds of each run of `body`.
    func times(_ count: Int, _ body: (Int) throws -> Void) rethrows -> [Double] {
        var all: [Double] = []
        for index in 0..<count {
            let start = now()
            try body(index)
            all.append(now() - start)
        }
        return all
    }
    func text(_ all: [Double]) -> String {
        let sorted = all.sorted()
        guard sorted.count > 1 else { return String(format: "%10.2f ms", sorted.first ?? 0) }
        return String(format: "median %8.3f ms   worst %8.3f ms", sorted[sorted.count / 2], sorted.last!)
    }

    for size in sizes {
        let path = folder + "/bench-\(LaunchOptions.sizeText(size))." + (environment["RAWEDIT_BENCH_SUFFIX"] ?? "txt")
        // A fresh copy of the start of the source.
        do {
            let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: source))
            _ = FileManager.default.createFile(atPath: path, contents: nil)
            let output = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            var left = size
            while left > 0, let chunk = try input.read(upToCount: min(left, 8 << 20)), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
                left -= chunk.count
            }
            try output.synchronize()
            try output.close()
            try input.close()
        }
        say("")
        say("=== \(humanSize(size)) file ===")

        // Twice each way, alternating, so that a busy moment does not land on one side only.
        for round in 0..<4 {
            let journal = round % 2 == 0
            var options = LaunchOptions()
            options.journal = journal
            say("--- journal \(journal ? "on" : "off"), run \(round / 2 + 1)")

            var session: Session!
            let open = try times(1) { _ in
                session = try options.makeSession(path: path)
                session.editor.resize(columns: 160, rows: 50)
                session.start()
                _ = try session.editor.render()
            }
            let editor = session.editor
            /// What a front end does after every event.
            func frame() throws {
                session.drain()
                _ = session.statusInfo()
                _ = try editor.render()
                session.scheduleBackgroundWork()
            }
            say("  open and first frame        \(text(open))   \(session.statusInfo().isInMemory ? "(in memory)" : "(from the file)")")

            try editor.goTo(fraction: 0.5)
            try frame()
            say("  cursor down, 300 times      " + text(try times(300) { _ in session.perform(.move(.down)); try frame() }))
            say("  page down, 100 times        " + text(try times(100) { _ in session.perform(.move(.pageDown)); try frame() }))
            say("  jump to a percent, 40 times " + text(try times(40) { index in
                try editor.goTo(fraction: Double((index * 37) % 100) / 100)
                try frame()
            }))

            try editor.goTo(fraction: 0.5)
            try frame()
            var typed = 0
            let typing = try times(400) { index in
                session.perform(.insert(text: index % 60 == 59 ? "\n" : "x"))
                typed += 1
                if index % 100 == 99 { _ = session.tick() }  // the journal is synced about once a second
                try frame()
            }
            say("  typing, 400 characters      " + text(typing))
            say("  paste 1 MB                  " + text(try times(3) { _ in
                session.perform(.pasteRaw(bytes: [UInt8](repeating: 0x61, count: 1 << 20)))
                try frame()
            }))
            say("  undo, until nothing is left " + text(try times(1) { _ in
                while session.document.canUndo { session.perform(.undo) }
                try frame()
            }))

            // Saves. Each is one run: they are long, and the second way follows on the same file.
            session.perform(.toggleOverwrite)
            session.perform(.insert(text: "OVERWRITTEN BYTES"))
            let patch = times(1) { _ in session.perform(.save) }
            say("  save after overwriting      \(text(patch))   \(session.message)")
            if case .choice = session.interaction { session.answer(choice: "y") }

            session.perform(.toggleOverwrite)
            try editor.goTo(offset: 0)
            session.perform(.insert(text: "#"))
            let shift = times(1) { _ in
                session.perform(.save)
                // A big move asks first.
                if case .choice = session.interaction { session.answer(choice: "y") }
            }
            say("  save after inserting at the start (moves the whole file)")
            say("                              \(text(shift))   \(session.message)")
            #expect(!session.document.isModified, "\(session.message)")
            session.perform(.quit)
            #expect(session.isFinished)
        }
        try? FileManager.default.removeItem(atPath: path)
    }
}
