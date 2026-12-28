#if !os(Windows)
import Foundation
import RawEditCore
import RawEditEditor

/// Messages from worker threads.
enum Note: Sendable {
    case prefetched(Editor.PrefetchResult?)
    case measured(Editor.ColumnResult?)
    case found(id: Int, range: Range<Int>?, version: Int)
    case foundAll(id: Int, ranges: [Range<Int>], version: Int)
    case failed(id: Int, text: String)
    case indexProgress
}

func humanSize(_ bytes: Int) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while value >= 1024, unit < units.count - 1 {
        value /= 1024
        unit += 1
    }
    return unit == 0 ? "\(bytes) B" : String(format: "%.1f %@", value, units[unit])
}

/// The terminal front end: turns input events into editor commands and draws the editor's grid.
final class App {
    private enum State {
        case normal
        /// `fresh`: the text is a suggestion that the first typed character replaces.
        case prompt(label: String, text: String, fresh: Bool, done: (String?) -> Void)
        case confirm(text: String, keys: String, done: (Character) -> Void)
        case busy(text: String, cancel: CancelFlag)
        case help
    }

    private let terminal: Terminal
    private let document: Document
    private let editor: Editor
    private var saveMode: SaveMode
    private let mailbox = Mailbox<Note>()
    private var parser = InputParser()

    private var state: State = .normal
    private var running = true
    private var message = ""
    /// What is on the screen now, one entry per row, as the bytes that were sent for it.
    private var previousLines: [[UInt8]] = []
    private enum StatusAction { case line, column, offset, percent, help }
    /// Clickable parts of the status line: screen columns and what a click there does.
    private var statusZones: [(columns: Range<Int>, action: StatusAction)] = []
    private var markMode = false

    private var lastFindText = ""
    private var lastPattern: [UInt8]?
    /// Set while an interactive replace is going on.
    private var replacement: [UInt8]?
    private var jobID = 0
    private var prefetching = false
    private var measuring = false
    private var runningIndexer: LineIndexer?
    private var lastIndexDraw = Date.distantPast
    private var warnedAboutExternalChange = false
    private var lastTick = Date()
    /// Last bytes of the file as we know it, to tell "appended to" from "rewritten".
    private var tailSample: (range: Range<Int>, bytes: [UInt8])?

    /// The line asked for when starting (+LINE), until the line index has got there
    /// or the user does something else.
    private var pendingLine: Int?
    /// How long a lone ESC is held back to see whether it starts an escape sequence.
    private static let escapeWait: Int32 = 50

    /// Saves that move or rewrite more than this ask first.
    private static let bigSave = 256 << 20

    init(terminal: Terminal, document: Document, editor: Editor, saveMode: SaveMode, startLine: Int? = nil) {
        self.terminal = terminal
        self.document = document
        self.editor = editor
        self.saveMode = saveMode
        pendingLine = startLine
        parser.backspaceIsControlH = terminal.backspaceIsControlH
    }

    // MARK: Main loop

    func run() {
        startIndexer()
        rememberTail()
        goToPendingLine()
        var needsDraw = true
        while running {
            if needsDraw {
                draw()
                needsDraw = false
            }
            let (input, wake) = terminal.wait(timeoutMilliseconds: parser.isWaiting ? App.escapeWait : 1000)
            if wake.contains(wakeQuit) { break }
            if wake.contains(wakeResize) {
                previousLines = []
                needsDraw = true
            }
            if wake.contains(wakeMail) {
                for note in mailbox.drain() { needsDraw = handle(note) || needsDraw }
            }
            if input {
                guard let bytes = terminal.readInput() else { break }
                for event in parser.feed(bytes) { handle(event) }
                needsDraw = true
            } else if wake.isEmpty, parser.isWaiting {
                // Nothing followed a lone ESC: it was the Escape key.
                for event in parser.flush() { handle(event) }
                needsDraw = true
            }
            if Date().timeIntervalSince(lastTick) >= 1 {
                lastTick = Date()
                if tick() { needsDraw = true }
            }
            schedulePrefetch()
            scheduleMeasuring()
        }
    }

    // MARK: Background work

    private func startIndexer() {
        let indexer = document.lineIndexer
        guard indexer !== runningIndexer, !indexer.isComplete else { return }
        runningIndexer = indexer
        let mailbox = self.mailbox
        Thread.detachNewThread {
            var last = Date.distantPast
            _ = try? indexer.run { _, _ in
                // Refresh the status line a few times per second while indexing.
                if Date().timeIntervalSince(last) > 0.25 {
                    last = Date()
                    mailbox.post(.indexProgress)
                }
            }
            mailbox.post(.indexProgress)
        }
    }

    /// Goes to the line given on the command line as soon as the line index knows
    /// where it is, without holding up the start for a file of any size.
    private func goToPendingLine() {
        guard let line = pendingLine else { return }
        do {
            if try editor.goTo(line: line) {
                pendingLine = nil
                message = ""
            } else if document.lineIndexer.isComplete {
                pendingLine = nil
                try goTo(line: line)  // says that there is no such line
            } else {
                let indexer = document.lineIndexer
                let percent = indexer.totalBytes > 0 ? indexer.indexedBytes * 100 / indexer.totalBytes : 0
                message = "Line \(line): waiting for the line index (\(percent)%); any key cancels"
            }
        } catch {
            pendingLine = nil
            message = "Error: \(error)"
        }
    }

    /// Keeps rows around the visible part laid out in the background.
    private func schedulePrefetch() {
        guard !prefetching, case .normal = state, let job = editor.prefetchJob() else { return }
        prefetching = true
        let mailbox = self.mailbox
        Thread.detachNewThread {
            mailbox.post(.prefetched(try? job.run()))
        }
    }

    /// Measures the columns of a very long unwrapped line in the background, where
    /// the editor is working from an estimate for now.
    private func scheduleMeasuring() {
        guard !measuring, case .normal = state, let job = editor.columnJob() else { return }
        measuring = true
        let mailbox = self.mailbox
        Thread.detachNewThread {
            mailbox.post(.measured(try? job.run()))
        }
    }

    private func startSearch(backward: Bool, wraps: Bool = true) {
        guard let pattern = lastPattern else {
            message = "Nothing to search for yet (Ctrl-F)"
            return
        }
        let job = editor.searchJob(pattern: pattern, backward: backward, wraps: wraps)
        jobID += 1
        let id = jobID
        let cancel = CancelFlag()
        state = .busy(text: "Searching… (Esc cancels)", cancel: cancel)
        let mailbox = self.mailbox
        Thread.detachNewThread {
            do {
                let found = try job.run(isCancelled: { cancel.isSet })
                mailbox.post(.found(id: id, range: found, version: job.version))
            } catch {
                mailbox.post(.failed(id: id, text: "\(error)"))
            }
        }
    }

    private func startReplaceAll() {
        guard let pattern = lastPattern else { return }
        let job = editor.findAllJob(pattern: pattern)
        jobID += 1
        let id = jobID
        let cancel = CancelFlag()
        state = .busy(text: "Finding all occurrences… (Esc cancels)", cancel: cancel)
        let mailbox = self.mailbox
        Thread.detachNewThread {
            do {
                let ranges = try job.run(isCancelled: { cancel.isSet })
                mailbox.post(.foundAll(id: id, ranges: ranges, version: job.version))
            } catch {
                mailbox.post(.failed(id: id, text: "\(error)"))
            }
        }
    }

    /// Returns true if the screen needs redrawing.
    private func handle(_ note: Note) -> Bool {
        switch note {
        case .prefetched(let result):
            prefetching = false
            if let result { editor.apply(result) }
            return false
        case .measured(let result):
            measuring = false
            return result.map { editor.apply($0) } ?? false
        case .indexProgress:
            goToPendingLine()
            return true
        case .failed(let id, let text):
            guard id == jobID else { return false }
            state = .normal
            replacement = nil
            message = "Error: \(text)"
            return true
        case .found(let id, let range, let version):
            guard id == jobID, case .busy = state else { return false }
            state = .normal
            do {
                if let range, try editor.show(match: range, version: version) {
                    if replacement != nil {
                        askReplace()
                    } else {
                        message = ""
                    }
                } else {
                    message = replacement != nil ? "No more occurrences" : "Not found"
                    replacement = nil
                }
            } catch {
                message = "Error: \(error)"
            }
            return true
        case .foundAll(let id, let ranges, let version):
            guard id == jobID, case .busy = state else { return false }
            state = .normal
            let bytes = replacement ?? []
            replacement = nil
            do {
                if ranges.isEmpty {
                    message = "Not found"
                } else if try editor.replaceAll(ranges, with: bytes, version: version) {
                    message = "Replaced \(ranges.count) occurrences (Ctrl-Z undoes all)"
                } else {
                    message = "The document changed meanwhile; nothing replaced"
                }
            } catch {
                message = "Error: \(error)"
            }
            return true
        }
    }

    // MARK: Changes made by other programs

    private func rememberTail() {
        let count = document.count
        let range = max(0, count - 64)..<count
        tailSample = (try? document.bytes(in: range)).map { (range, $0) }
    }

    /// Once a second: notice when another program changed the file.
    private func tick() -> Bool {
        guard document.path != nil, document.hasChangedOnDisk() else { return false }
        if document.isModified {
            guard !warnedAboutExternalChange else { return false }
            warnedAboutExternalChange = true
            message = "Warning: another program changed this file on disk"
            return true
        }
        guard case .normal = state else { return false }
        do {
            let wasAtEnd = editor.cursor == document.count
            // Only growth with an unchanged old tail is treated as "appended" (keeps the line index).
            var appended = false
            if let sample = tailSample, let size = document.sizeOnDisk(), size >= document.count,
                let path = document.path, let fresh = try? FileSource(path: path),
                sample.range.upperBound <= fresh.count, (try? fresh.bytes(in: sample.range)) == sample.bytes
            {
                appended = true
            }
            try document.reloadFromDisk(assumeAppendOnly: appended)
            if wasAtEnd { try editor.goTo(offset: document.count) } else { try editor.reveal() }
            message = appended ? "File grew on disk: reloaded" : "File changed on disk: reloaded"
            rememberTail()
            startIndexer()
        } catch {
            message = "Reload failed: \(error)"
        }
        return true
    }

    // MARK: Input

    private func handle(_ event: InputEvent) {
        if pendingLine != nil {
            pendingLine = nil
            message = ""
        }
        switch state {
        case .help:
            // The release of the click that opened the help must not close it again.
            if case .mouse(let mouse) = event, mouse.kind != .press { return }
            state = .normal
            previousLines = []
        case .busy(_, let cancel):
            if case .key(let key) = event, key.key == .escape {
                cancel.set()
                jobID += 1
                replacement = nil
                state = .normal
                message = "Cancelled"
            }
        case .confirm(_, let keys, let done):
            guard case .key(let key) = event else { return }
            var answer: Character?
            if case .text(let text) = key.key, let first = text.lowercased().first, keys.contains(first) {
                answer = first
            } else if key.key == .escape {
                answer = "\u{1B}"
            }
            if let answer {
                state = .normal
                done(answer)
            }
        case .prompt(let label, var text, let fresh, let done):
            switch event {
            case .paste(let bytes):
                if fresh { text = "" }
                text += String(decoding: bytes, as: UTF8.self).filter { $0 != "\n" && $0 != "\r" }
                state = .prompt(label: label, text: text, fresh: false, done: done)
            case .key(let key):
                switch key.key {
                case .text(let typed):
                    if fresh { text = "" }
                    text += typed
                    state = .prompt(label: label, text: text, fresh: false, done: done)
                case .backspace, .control("h"):
                    if fresh { text = "" } else if !text.isEmpty { text.removeLast() }
                    state = .prompt(label: label, text: text, fresh: false, done: done)
                case .left, .right, .end:
                    // Keep the suggestion and continue editing it.
                    state = .prompt(label: label, text: text, fresh: false, done: done)
                case .enter:
                    state = .normal
                    done(text)
                case .escape:
                    state = .normal
                    done(nil)
                default: break
                }
            case .mouse: break
            }
        case .normal:
            message = ""
            do {
                try handleNormal(event)
            } catch {
                message = "Error: \(error)"
            }
            if let notice = editor.notice {
                message = notice
                editor.notice = nil
            }
        }
    }

    private func handleNormal(_ event: InputEvent) throws {
        switch event {
        case .paste(let bytes):
            // Terminals send CR for line breaks in pasted text.
            var cleaned: [UInt8] = []
            cleaned.reserveCapacity(bytes.count)
            var i = 0
            while i < bytes.count {
                if bytes[i] == 0x0D {
                    cleaned.append(0x0A)
                    if i + 1 < bytes.count, bytes[i + 1] == 0x0A { i += 1 }
                } else {
                    cleaned.append(bytes[i])
                }
                i += 1
            }
            if editor.mode == .hex, editor.hexPane == .hex {
                try editor.insert(text: String(decoding: cleaned, as: UTF8.self).filter { !$0.isWhitespace })
            } else {
                try editor.insert(bytes: cleaned)
            }
        case .mouse(let mouse):
            let rows = editor.height
            switch mouse.kind {
            case .wheelUp: try editor.scroll(rows: -3)
            case .wheelDown: try editor.scroll(rows: 3)
            case .press where mouse.row < rows:
                try editor.click(column: mouse.column, row: mouse.row, extend: mouse.shift)
            case .press where mouse.row == rows:
                if let zone = statusZones.first(where: { $0.columns.contains(mouse.column) }) {
                    statusClick(zone.action)
                }
            case .drag where mouse.row < rows:
                try editor.click(column: mouse.column, row: mouse.row, extend: true)
            default: break
            }
        case .key(let key):
            try handleKey(key)
        }
    }

    private func handleKey(_ key: KeyEvent) throws {
        let extend = key.shift || markMode
        switch key.key {
        case .up:
            if key.control {
                try editor.jump(byFraction: -0.01, extend: extend)
            } else if key.alt {
                try editor.scroll(rows: -1)
            } else {
                try editor.move(.up, extend: extend)
            }
        case .down:
            if key.control {
                try editor.jump(byFraction: 0.01, extend: extend)
            } else if key.alt {
                try editor.scroll(rows: 1)
            } else {
                try editor.move(.down, extend: extend)
            }
        case .left: try editor.move(key.control || key.alt ? .wordLeft : .left, extend: extend)
        case .right: try editor.move(key.control || key.alt ? .wordRight : .right, extend: extend)
        case .home: try editor.move(key.control ? .documentStart : .lineStart, extend: extend)
        case .end: try editor.move(key.control ? .documentEnd : .lineEnd, extend: extend)
        // Ctrl (or Alt, for terminals that keep Ctrl-PageUp/Down for themselves) jumps 10%;
        // Alt-Shift pages with selection where the terminal keeps Shift-PageUp/Down.
        case .pageUp:
            if key.control || (key.alt && !key.shift) {
                try editor.jump(byFraction: -0.10, extend: extend)
            } else {
                try editor.move(.pageUp, extend: extend)
            }
        case .pageDown:
            if key.control || (key.alt && !key.shift) {
                try editor.jump(byFraction: 0.10, extend: extend)
            } else {
                try editor.move(.pageDown, extend: extend)
            }
        case .text(let text):
            guard !key.alt else { return }
            markMode = false
            try editor.insert(text: text)
        case .enter:
            markMode = false
            if editor.mode == .text { try editor.insert(text: "\n") } else { try editor.move(.down) }
        case .tab:
            if editor.mode == .hex {
                editor.hexPane = editor.hexPane == .hex ? .ascii : .hex
            } else {
                try editor.insert(text: "\t")
            }
        case .backspace:
            markMode = false
            try editor.deleteBackward()
        case .delete:
            markMode = false
            try editor.deleteForward()
        case .insert: editor.overwrite.toggle()
        case .escape:
            markMode = false
            editor.clearSelection()
        case .function(1): state = .help
        case .function(3): startSearch(backward: key.shift)
        case .function(4): try toggleHex()
        case .function: break
        case .control(let letter):
            switch letter {
            case "q": quit()
            case "s": save()
            case "z":
                if try !editor.undo() { message = "Nothing to undo" }
            case "y":
                if try !editor.redo() { message = "Nothing to redo" }
            case "f": promptFind(thenReplace: false)
            case "r": promptFind(thenReplace: true)
            case "n": startSearch(backward: false)
            case "p": startSearch(backward: true)
            case "g": promptGoTo()
            case "b": promptGoToByte()
            case "h": try toggleHex()
            case "k":
                editor.showInvisibles.toggle()
                message = "Hex view: control characters shown as " + (editor.showInvisibles ? "signs" : "dots")
            case "w":
                let modes = WrapMode.allCases
                editor.wrap = modes[(modes.firstIndex(of: editor.wrap)! + 1) % modes.count]
                try editor.reveal()
                message = "Wrap: \(editor.wrap.rawValue)"
            case "e":
                let all = TextEncoding.allCases
                editor.encoding = all[(all.firstIndex(of: editor.encoding)! + 1) % all.count]
                try editor.reveal()
                message = "Encoding: \(editor.encoding.displayName)"
            case "o": editor.overwrite.toggle()
            case "a": editor.selectAll()
            case "c":
                if let bytes = try editor.copy() {
                    copyToSystemClipboard(bytes)
                    message = "Copied \(bytes.count) bytes"
                }
            case "x":
                if let bytes = try editor.copy() { copyToSystemClipboard(bytes) }
                try editor.cut()
            case "v": try editor.paste()
            case "l": previousLines = []
            case " ":
                markMode.toggle()
                message = markMode ? "Selecting: move the cursor, Esc ends" : ""
                if !markMode { editor.clearSelection() }
            default: break
            }
        }
    }

    private func toggleHex() throws {
        try editor.setMode(editor.mode == .text ? .hex : .text)
        // Hex editing starts in overwrite mode so the file length is not changed by accident.
        editor.overwrite = editor.mode == .hex
    }

    /// OSC 52: lets the terminal put the text on the system clipboard (if it allows that).
    private func copyToSystemClipboard(_ bytes: [UInt8]) {
        guard bytes.count <= 100_000 else { return }
        terminal.write("\u{1B}]52;c;\(Data(bytes).base64EncodedString())\u{07}")
    }

    // MARK: Prompts

    private func promptFind(thenReplace: Bool) {
        let hex = editor.mode == .hex && editor.hexPane == .hex
        state = .prompt(label: hex ? "Find (hex bytes): " : "Find: ", text: lastFindText, fresh: true) { [self] answer in
            guard let answer, !answer.isEmpty, let pattern = editor.pattern(from: answer) else { return }
            lastFindText = answer
            lastPattern = pattern
            guard thenReplace else {
                startSearch(backward: false)
                return
            }
            state = .prompt(label: hex ? "Replace with (hex bytes): " : "Replace with: ", text: "", fresh: false) { [self] answer in
                guard let answer else { return }
                replacement = editor.pattern(from: answer) ?? []
                startSearch(backward: false, wraps: false)
            }
        }
    }

    private func askReplace() {
        state = .confirm(text: "Replace this one?  y = yes   n = skip   a = all in file   q = stop", keys: "ynaq") { [self] answer in
            do {
                switch answer {
                case "y":
                    try editor.replaceSelection(with: replacement ?? [])
                    startSearch(backward: false, wraps: false)
                case "n":
                    startSearch(backward: false, wraps: false)
                case "a":
                    startReplaceAll()
                default:
                    replacement = nil
                }
            } catch {
                replacement = nil
                message = "Error: \(error)"
            }
        }
    }

    private func promptGoTo() {
        state = .prompt(label: "Go to (line, 0xOFFSET, @offset, 50%, $ = end): ", text: "", fresh: false) { [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            do {
                if text == "$" {
                    try editor.goTo(offset: document.count)
                } else if text.hasSuffix("%"), let percent = App.number(String(text.dropLast())) {
                    try editor.goTo(fraction: percent / 100)
                } else if text.lowercased().hasPrefix("0x"), let offset = Int(text.dropFirst(2), radix: 16) {
                    try editor.goTo(offset: offset)
                } else if text.hasPrefix("@"), let offset = Int(text.dropFirst()) {
                    try editor.goTo(offset: offset)
                } else if let number = Int(text), number > 0 {
                    if editor.mode == .hex {
                        try editor.goTo(offset: number)
                    } else {
                        try goTo(line: number)
                    }
                } else {
                    message = "Did not understand \"\(text)\""
                }
            } catch {
                message = "Error: \(error)"
            }
        }
    }

    /// Go to an exact byte offset, typed as a plain number or in hex.
    private func promptGoToByte() {
        state = .prompt(label: "Go to byte (123 = decimal; 0x7B, 7Bh or any A-F digit = hex): ", text: "", fresh: false) {
            [self] answer in
            guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
            guard let offset = App.byteOffset(text) else {
                message = "Did not understand \"\(text)\""
                return
            }
            do {
                try editor.goTo(offset: offset)
                if offset > document.count { message = "The file ends at byte \(document.count)" }
            } catch {
                message = "Error: \(error)"
            }
        }
    }

    /// A byte offset as typed: decimal, or hex when marked with 0x, a trailing h, or by its digits.
    static func byteOffset(_ text: String) -> Int? {
        var digits = text.lowercased().filter { !" _'.,".contains($0) }
        var hex = false
        if digits.hasPrefix("0x") {
            digits.removeFirst(2)
            hex = true
        } else if digits.hasSuffix("h") {
            digits.removeLast()
            hex = true
        } else if digits.contains(where: { "abcdef".contains($0) }) {
            hex = true
        }
        guard !digits.isEmpty else { return nil }
        return Int(digits, radix: hex ? 16 : 10)
    }

    /// A number as people type it: decimal comma or point.
    private static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private func goTo(line number: Int) throws {
        if try !editor.goTo(line: number) {
            let status = try editor.status()
            message = status.lineCount == nil
                ? "Line \(number) is not indexed yet (\(Int(status.indexedFraction * 100))% done)"
                : "There is no line \(number) (the file has \(status.lineCount!) lines)"
        }
    }

    /// A click on a part of the status line: type a new value for what it shows.
    private func statusClick(_ action: StatusAction) {
        switch action {
        case .help:
            state = .help
        case .offset:
            promptGoToByte()
        case .percent:
            state = .prompt(label: "Go to percent (0-100): ", text: "", fresh: false) { [self] answer in
                guard var text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
                if text.hasSuffix("%") { text.removeLast() }
                guard let percent = App.number(text) else {
                    message = "Did not understand \"\(text)\""
                    return
                }
                do { try editor.goTo(fraction: percent / 100) } catch { message = "Error: \(error)" }
            }
        case .line:
            state = .prompt(label: "Go to line: ", text: "", fresh: false) { [self] answer in
                guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
                guard let number = Int(text), number > 0 else {
                    message = "Did not understand \"\(text)\""
                    return
                }
                do { try goTo(line: number) } catch { message = "Error: \(error)" }
            }
        case .column:
            state = .prompt(label: "Go to column (character in this line): ", text: "", fresh: false) { [self] answer in
                guard let text = answer?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
                guard let number = Int(text), number > 0 else {
                    message = "Did not understand \"\(text)\""
                    return
                }
                do { try goTo(column: number) } catch { message = "Error: \(error)" }
            }
        }
    }

    /// Moves within the cursor's line to a 1-based column, counted in characters.
    private func goTo(column: Int) throws {
        if try !editor.goTo(column: column) { message = "This line is not indexed yet" }
    }

    // MARK: Saving and quitting

    private func save(then: (() -> Void)? = nil) {
        guard document.path != nil else {
            state = .prompt(label: "Save as: ", text: "", fresh: false) { [self] answer in
                guard let path = answer, !path.isEmpty else { return }
                let target = (path as NSString).expandingTildeInPath
                let write = { [self] in
                    do {
                        try document.save(to: target)
                        message = "Saved \(humanSize(document.count)) to \(path)"
                        rememberTail()
                        startIndexer()
                        then?()
                    } catch {
                        message = "Save failed: \(error)"
                    }
                }
                guard FileManager.default.fileExists(atPath: target) else {
                    write()
                    return
                }
                state = .confirm(text: "\(path) already exists.  o = overwrite it   n = cancel", keys: "on") { answer in
                    if answer == "o" { write() }
                }
            }
            return
        }
        let plan = document.savePlan(mode: saveMode)
        switch plan.strategy {
        case .shiftInPlace where plan.bytesToWrite >= App.bigSave:
            state = .confirm(
                text: "Saving moves \(humanSize(plan.bytesToWrite)) inside the file; interrupting it damages the file. "
                    + "y = go   s = safe copy (needs \(humanSize(document.count)) free)   n = cancel",
                keys: "ysn"
            ) { [self] answer in
                if answer == "y" { performSave(mode: .inPlace, then: then) }
                if answer == "s" { performSave(mode: .safeRewrite, then: then) }
            }
        case .rewrite where plan.bytesToWrite >= App.bigSave:
            state = .confirm(text: "Saving writes a new \(humanSize(plan.bytesToWrite)) copy of the file.  y = go   n = cancel", keys: "yn") {
                [self] answer in
                if answer == "y" { performSave(mode: saveMode, then: then) }
            }
        default:
            performSave(mode: saveMode, then: then)
        }
    }

    private func performSave(mode: SaveMode, force: Bool = false, then: (() -> Void)? = nil) {
        do {
            var last = Date()
            let size = terminal.size
            let plan = try document.save(mode: mode, ignoringExternalChanges: force) { [terminal] done, total in
                // The save runs on this thread, so paint progress directly.
                guard Date().timeIntervalSince(last) > 0.1, total > 0 else { return }
                last = Date()
                terminal.write("\u{1B}[\(size.rows);1H\u{1B}[0m\u{1B}[KSaving… \(done * 100 / total)% of \(humanSize(total))")
            }
            previousLines = []
            switch plan.strategy {
            case .nothing: message = "No changes to save"
            case .patchInPlace: message = "Saved: wrote \(humanSize(plan.bytesToWrite)) in place, the rest of the file was not touched"
            case .shiftInPlace: message = "Saved: moved and wrote \(humanSize(plan.bytesToWrite)) in place"
            case .rewrite: message = "Saved: wrote a new copy (\(humanSize(plan.bytesToWrite)))"
            }
            if !plan.keepsUndo { message += " (undo history cleared)" }
            warnedAboutExternalChange = false
            rememberTail()
            startIndexer()
            then?()
        } catch RawEditError.fileChangedOnDisk {
            state = .confirm(
                text: "Another program changed the file.  o = overwrite it   r = reload from disk (lose my edits)   n = cancel",
                keys: "orn"
            ) { [self] answer in
                if answer == "o" { performSave(mode: mode, force: true, then: then) }
                if answer == "r" {
                    do {
                        try document.reloadFromDisk()
                        try editor.reveal()
                        rememberTail()
                        startIndexer()
                        message = "Reloaded from disk"
                    } catch {
                        message = "Reload failed: \(error)"
                    }
                }
            }
        } catch {
            previousLines = []
            message = "Save failed: \(error)"
        }
    }

    private func quit() {
        guard document.isModified else {
            running = false
            return
        }
        state = .confirm(text: "There are unsaved changes.  s = save and quit   d = discard   c = cancel", keys: "sdc") { [self] answer in
            if answer == "d" { running = false }
            if answer == "s" { save { [self] in running = false } }
        }
    }

    // MARK: Drawing

    /// Escape sequence that selects each cell style, indexed by the style's bits.
    private static let sgr: [[UInt8]] = (0..<64).map { bits -> [UInt8] in
        let style = CellStyle(rawValue: UInt16(bits))
        var code = "\u{1B}[0"
        if style.contains(.gutter) || style.contains(.dim) { code += ";90" }
        if style.contains(.control) { code += ";31" }
        if style.contains(.match) { code += ";30;43" }
        if style.contains(.selected) { code += ";7" }
        if style.contains(.underline) { code += ";4" }
        return Array((code + "m").utf8)
    }
    private static let reset = Array("\u{1B}[0m".utf8)

    /// One grid row as the bytes to send to the terminal.
    private func line(_ frame: Frame, _ row: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(frame.columns + 48)
        var current = -1
        frame.cells.withUnsafeBufferPointer { cells in
            let base = row * frame.columns
            for column in 0..<frame.columns {
                let cell = cells[base + column]
                let value = cell.scalar.value
                if value == 0 { continue }  // right half of a double-width character
                let style = Int(cell.style.rawValue) & 63
                if style != current {
                    out.append(contentsOf: App.sgr[style])
                    current = style
                }
                if value < 0x80 {
                    out.append(UInt8(value))
                } else if value < 0x800 {
                    out.append(0xC0 | UInt8(value >> 6))
                    out.append(0x80 | UInt8(value & 0x3F))
                } else if value < 0x1_0000 {
                    out.append(0xE0 | UInt8(value >> 12))
                    out.append(0x80 | UInt8((value >> 6) & 0x3F))
                    out.append(0x80 | UInt8(value & 0x3F))
                } else {
                    out.append(0xF0 | UInt8(value >> 18))
                    out.append(0x80 | UInt8((value >> 12) & 0x3F))
                    out.append(0x80 | UInt8((value >> 6) & 0x3F))
                    out.append(0x80 | UInt8(value & 0x3F))
                }
            }
        }
        out.append(contentsOf: App.reset)
        return out
    }

    /// If the text area moved as a block, how far: rows up (positive) or down (negative).
    /// Then the terminal can scroll what it already shows and only the new rows are sent.
    /// A couple of rows may differ besides (where a marking moved within the text, as
    /// the underline of the hex view does): those are sent again after the scroll.
    private static func scrollShift(from old: [[UInt8]], to new: [[UInt8]], rows: Int) -> Int? {
        guard rows >= 4, old.count >= rows, new.count >= rows else { return nil }
        var changed = 0
        for i in 0..<rows where old[i] != new[i] { changed += 1 }
        guard changed > rows / 2 else { return nil }
        let allowed = min(2, rows / 4)
        for k in 1..<rows - 1 where rows - k > allowed * 2 {
            var up = 0
            var down = 0
            for i in 0..<rows - k {
                if up <= allowed, new[i] != old[i + k] { up += 1 }
                if down <= allowed, new[i + k] != old[i] { down += 1 }
                if up > allowed, down > allowed { break }
            }
            if up <= allowed { return k }
            if down <= allowed { return -k }
        }
        return nil
    }

    private static func fit(_ text: String, _ width: Int) -> String {
        let scalars = Array(text.unicodeScalars)
        if scalars.count >= width { return String(String.UnicodeScalarView(scalars[0..<max(width, 0)])) }
        return text + String(repeating: " ", count: width - scalars.count)
    }

    private func statusLine(_ width: Int) -> String {
        var left = " " + (document.path.map { ($0 as NSString).lastPathComponent } ?? "[new file]")
        if document.isModified { left += " *" }
        left += " | " + humanSize(document.count)
        left += "  " + (editor.mode == .hex ? "HEX" : "TEXT") + " " + (editor.overwrite ? "OVR" : "INS")
        left += " " + editor.encoding.displayName
        if editor.mode == .text { left += " wrap:" + editor.wrap.rawValue }
        if document.isLocked { left += " LOCKED" }
        if markMode { left += " SELECT" }

        // The right side is built from parts so that the clickable ones know their columns.
        var right = ""
        var length = 0
        var zones: [(columns: Range<Int>, action: StatusAction)] = []
        func add(_ text: String, _ action: StatusAction? = nil) {
            let count = text.unicodeScalars.count
            if let action { zones.append((length..<length + count, action)) }
            right += text
            length += count
        }
        if let status = try? editor.status() {
            if editor.mode == .text {
                if let line = status.line {
                    add("Ln \(line)/" + (status.lineCount.map { "\($0)" } ?? "?"), .line)
                    if let column = status.column {
                        add(" ")
                        add(
                            "Col " + (status.columnIsEstimate ? "~" : "") + "\(column)/"
                                + (status.columnCount.map { "\($0)" } ?? "?"), .column)
                    }
                } else {
                    add("Ln ?", .line)
                }
                add("  ")
            }
            if status.selectionLength > 0 { add("sel \(status.selectionLength)  ") }
            add("0x" + String(status.offset, radix: 16, uppercase: true), .offset)
            if status.count > 0 {
                add("  ")
                add("\(status.offset * 100 / status.count)%", .percent)
            }
            if status.indexedFraction < 1 { add("  indexing \(Int(status.indexedFraction * 100))%") }
        }
        add("  ")
        add("F1 help", .help)
        add(" ")
        let room = max(width - length, 0)
        statusZones = zones.map { ($0.columns.lowerBound + room..<$0.columns.upperBound + room, $0.action) }
        return "\u{1B}[0;7m" + App.fit(left, room) + App.fit(right, width - room) + "\u{1B}[0m"
    }

    private static let help = [
        "RawEdit: keys",
        "",
        "  Ctrl-S  save                      Ctrl-Q  quit",
        "  Ctrl-Z  undo                      Ctrl-Y  redo",
        "  Ctrl-F  find                      Ctrl-N / F3  next     Ctrl-P / Shift-F3  previous",
        "  Ctrl-R  find and replace          Ctrl-G  go to line / offset / percent",
        "  Ctrl-B  go to byte (decimal or hex)",
        "  Ctrl-H / F4  text <-> hex view    Tab (hex view)  switch between hex and text column",
        "  Ctrl-K  hex view: line feed, carriage return, tab and other control characters as signs / dots",
        "  Insert / Ctrl-O  insert <-> overwrite",
        "  Ctrl-W  wrap: word / character / off        Ctrl-E  next encoding",
        "  Shift-arrows or Ctrl-Space  select          Ctrl-A  select all",
        "  Ctrl-C  copy    Ctrl-X  cut    Ctrl-V  paste",
        "  Ctrl-Left/Right  by word    Ctrl-Home/End  start / end of file",
        "  Ctrl-Up/Down  jump 1%       Ctrl-PageUp/Down (or Alt-PageUp/Down)  jump 10%",
        "  Alt-Up/Down  scroll without moving the cursor",
        "  Shift with any movement selects (Alt-Shift-PageUp/Down if the terminal keeps Shift-PageUp/Down)",
        "  Mouse: click, drag, wheel; click Ln, Col, the offset, % or F1 help in the status line",
        "  Col 23/50: the cursor's character in its line and the line's length in characters",
        "             (~ estimated, ? not counted yet: very long lines are counted in the background)",
        "",
        "  Overwriting bytes saves only those bytes. Inserting or deleting moves the",
        "  rest of the file when saving; the save message tells how much was written.",
        "",
        "  Press any key to return.",
    ]

    private func draw() {
        let size = terminal.size
        let textRows = max(size.rows - 2, 1)
        editor.resize(columns: size.columns, rows: textRows)
        var lines: [[UInt8]] = []
        lines.reserveCapacity(textRows + 2)
        var cursor: (column: Int, row: Int)?
        var showsDocument = false

        // The status first: counting the line's characters can settle an estimate that
        // the view is positioned by.
        let status = statusLine(size.columns)
        if case .help = state {
            for row in 0..<textRows {
                lines.append(Array(App.fit(row < App.help.count ? "  " + App.help[row] : "", size.columns).utf8))
            }
        } else {
            do {
                let frame = try editor.render()
                for row in 0..<frame.rows { lines.append(line(frame, row)) }
                cursor = frame.cursor
                showsDocument = true
            } catch {
                lines = Array(repeating: Array(App.fit("", size.columns).utf8), count: textRows)
                message = "Error: \(error)"
            }
        }
        lines.append(Array(status.utf8))

        var bottom = message
        switch state {
        case .prompt(let label, let text, _, _):
            bottom = label + text
            cursor = (min(bottom.unicodeScalars.count, size.columns - 1), lines.count)
        case .confirm(let text, _, _):
            bottom = text
            cursor = nil
        case .busy(let text, _):
            bottom = text
            cursor = nil
        case .normal, .help:
            break
        }
        lines.append(Array(App.fit(bottom, size.columns).utf8))

        var out = Array("\u{1B}[?25l".utf8)
        // Scrolling: let the terminal move the rows it already shows (delete or insert
        // lines inside a scroll region covering the text area) instead of resending them.
        if showsDocument, previousLines.count == lines.count,
            let shift = App.scrollShift(from: previousLines, to: lines, rows: textRows)
        {
            let k = abs(shift)
            out += Array("\u{1B}[0m\u{1B}[1;\(textRows)r\u{1B}[1;1H\u{1B}[\(k)\(shift > 0 ? "M" : "L")\u{1B}[r".utf8)
            let blank = Array(repeating: [UInt8](), count: k)
            if shift > 0 {
                previousLines.replaceSubrange(0..<textRows, with: previousLines[k..<textRows] + blank)
            } else {
                previousLines.replaceSubrange(0..<textRows, with: blank + previousLines[0..<textRows - k])
            }
        }
        // Only rows that changed are sent to the terminal.
        for row in lines.indices where row >= previousLines.count || previousLines[row] != lines[row] {
            out += Array("\u{1B}[\(row + 1);1H\u{1B}[0m".utf8)
            out += lines[row]
            out += [0x1B, 0x5B, 0x4B]  // erase to end of line
        }
        previousLines = lines
        if let cursor {
            out += Array("\u{1B}[\(cursor.row + 1);\(cursor.column + 1)H".utf8)
            out += Array((editor.overwrite ? "\u{1B}[2 q" : "\u{1B}[6 q").utf8)
            out += Array("\u{1B}[?25h".utf8)
        }
        terminal.write(out)
    }
}
#endif
