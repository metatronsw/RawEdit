#if !os(Windows)
import Foundation
import RawEditCore
import RawEditEditor
import RawEditSession

/// The terminal front end: turns input events into commands for the session and
/// draws the editor's grid, the status line and the question line.
final class App {
    private let terminal: Terminal
    private let session: Session
    private var editor: Editor { session.editor }
    private var parser = InputParser()

    private var showingHelp = false
    /// What is on the screen now, one entry per row, as the bytes that were sent for it.
    private var previousLines: [[UInt8]] = []
    private enum StatusAction { case line, column, offset, percent, help }
    /// Clickable parts of the status line: screen columns and what a click there does.
    private var statusZones: [(columns: Range<Int>, action: StatusAction)] = []
    private var lastTick = Date()

    /// The prompt being answered: what has been typed so far. `promptFresh`: the text
    /// is a suggestion that the first typed character replaces.
    private var promptID = -1
    private var promptText = ""
    private var promptFresh = false

    /// How long a lone ESC is held back to see whether it starts an escape sequence.
    private static let escapeWait: Int32 = 50

	/// Keys from the settings that a terminal can have (⌘ it never gets). The ones below keep working beside them.
	private let ownKeys: [KeyChord: Command]

	static func commands(of shortcuts: Shortcuts) -> [KeyChord: Command] {
		shortcuts.byChord.filter { !$0.key.modifiers.contains(.command) && !$0.key.isReserved }.compactMapValues { Command(id: $0) }
	}

    init(terminal: Terminal, session: Session, shortcuts: Shortcuts = Shortcuts()) {
		ownKeys = App.commands(of: shortcuts)
        self.terminal = terminal
        self.session = session
        parser.backspaceIsControlH = terminal.backspaceIsControlH
        session.wake = { wakeMainLoop(wakeMail) }
        // OSC 52: lets the terminal put the text on the system clipboard (if it allows that).
        session.copyToSystemClipboard = { [terminal] bytes in
            guard bytes.count <= 100_000 else { return }
            terminal.write("\u{1B}]52;c;\(Data(bytes).base64EncodedString())\u{07}")
        }
        // A save runs on this thread, so its progress is painted directly.
        session.showProgress = { [unowned self] text in
            terminal.write("\u{1B}[\(terminal.size.rows);1H\u{1B}[0m\u{1B}[K\(text)")
            previousLines = []
        }
    }

    // MARK: Main loop

    func run() {
        session.start()
        var needsDraw = true
        while !session.isFinished {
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
            if wake.contains(wakeMail), session.drain() { needsDraw = true }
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
                if session.tick() { needsDraw = true }
            }
            session.scheduleBackgroundWork()
        }
    }

    // MARK: Input

    /// Takes up a prompt that has just been asked.
    private func adopt(_ prompt: Session.Prompt) {
        guard prompt.id != promptID else { return }
        promptID = prompt.id
        promptText = prompt.suggestion
        promptFresh = !prompt.suggestion.isEmpty
    }

    private func handle(_ event: InputEvent) {
        if showingHelp {
            // The release of the click that opened the help must not close it again.
            if case .mouse(let mouse) = event, mouse.kind != .press { return }
            showingHelp = false
            previousLines = []
            return
        }
        switch session.interaction {
        case .busy:
            if case .key(let key) = event, key.key == .escape { session.cancelBusy() }
        case .choice:
            guard case .key(let key) = event else { return }
            if case .text(let text) = key.key, let first = text.lowercased().first {
                session.answer(choice: first)
            } else if key.key == .escape {
                session.answer(choice: nil)
            }
        case .prompt(let prompt):
            adopt(prompt)
            switch event {
            case .paste(let bytes):
                if promptFresh { promptText = "" }
                promptText += String(decoding: bytes, as: UTF8.self).filter { $0 != "\n" && $0 != "\r" }
                promptFresh = false
            case .key(let key):
                switch key.key {
				case .text("r") where key.alt:
					// (Only in the question for what to find.)
					if session.togglePromptSyntax(typed: promptText), case .prompt(let again) = session.interaction {
						adopt(again)
						promptFresh = false
					}
                case .text(let typed):
                    if promptFresh { promptText = "" }
                    promptText += typed
                    promptFresh = false
                case .backspace, .control("h"):
                    if promptFresh { promptText = "" } else if !promptText.isEmpty { promptText.removeLast() }
                    promptFresh = false
                case .left, .right, .end:
                    // Keep the suggestion and continue editing it.
                    promptFresh = false
                case .enter:
                    session.answer(prompt: promptText)
                case .escape:
                    session.answer(prompt: nil)
                default: break
                }
            case .mouse: break
            }
        case .none:
            handleNormal(event)
        }
    }

    private func handleNormal(_ event: InputEvent) {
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
            session.perform(.paste(bytes: cleaned))
        case .mouse(let mouse):
            let rows = editor.height
            switch mouse.kind {
            case .wheelUp: session.perform(.scrollRows(-3))
            case .wheelDown: session.perform(.scrollRows(3))
            case .press where mouse.row < rows:
                session.perform(.click(column: mouse.column, row: mouse.row, extend: mouse.shift))
            case .press where mouse.row == rows:
                if let zone = statusZones.first(where: { $0.columns.contains(mouse.column) }) {
                    statusClick(zone.action)
                }
            case .drag where mouse.row < rows:
                session.perform(.click(column: mouse.column, row: mouse.row, extend: true))
            default: break
            }
        case .key(let key):
            if let command = command(for: key) { session.perform(command) }
        }
    }

    /// The command a key stands for; nil for keys that do nothing or act on the terminal itself.
    private func command(for key: KeyEvent) -> Command? {
		if !ownKeys.isEmpty, let chord = key.chord, let own = ownKeys[chord] { return own }
        let extend = key.shift
        switch key.key {
        case .up:
            if key.control { return .jump(byFraction: -0.01, extend: extend) }
            return key.alt ? .scrollRows(-1) : .move(.up, extend: extend)
        case .down:
            if key.control { return .jump(byFraction: 0.01, extend: extend) }
            return key.alt ? .scrollRows(1) : .move(.down, extend: extend)
        case .left: return .move(key.control || key.alt ? .wordLeft : .left, extend: extend)
        case .right: return .move(key.control || key.alt ? .wordRight : .right, extend: extend)
        case .home: return .move(key.control ? .documentStart : .lineStart, extend: extend)
        case .end: return .move(key.control ? .documentEnd : .lineEnd, extend: extend)
        // Ctrl (or Alt, for terminals that keep Ctrl-PageUp/Down for themselves) jumps 10%;
        // Alt-Shift pages with selection where the terminal keeps Shift-PageUp/Down.
        case .pageUp:
            if key.control || (key.alt && !key.shift) { return .jump(byFraction: -0.10, extend: extend) }
            return .move(.pageUp, extend: extend)
        case .pageDown:
            if key.control || (key.alt && !key.shift) { return .jump(byFraction: 0.10, extend: extend) }
            return .move(.pageDown, extend: extend)
		case .text("r") where key.alt: return .toggleRegex
        case .text(let text): return key.alt ? nil : .insert(text: text)
        case .enter: return .newline
        case .tab: return key.shift ? .backTab : .tab
        case .backspace: return .deleteBackward
        case .delete: return .deleteForward
        case .insert: return .toggleOverwrite
        case .escape: return .escape
        case .function(1):
            showingHelp = true
            return nil
        case .function(3): return key.shift ? .findPrevious : .findNext
        case .function(4): return .toggleHex
        case .function: return nil
        case .control(let letter):
            switch letter {
            case "q": return .quit
            case "s": return .save
            case "z": return .undo
            case "y": return .redo
            case "f": return .find
            case "r": return .replace
            case "n": return .findNext
            case "p": return .findPrevious
            case "g": return .goTo
            case "b": return .goToByte
            case "h": return .toggleHex
            case "k": return .toggleInvisibles
            case "t": return .toggleLineNumbers
            case "w": return .nextWrap
            case "e": return .nextEncoding
            case "o": return .toggleOverwrite
            case "a": return .selectAll
            case "c": return .copy
            case "x": return .cut
            case "v": return .pasteClipboard
            case "l":
                previousLines = []
                return nil
            case " ": return .toggleSelecting
            default: return nil
            }
        }
    }

    /// A click on a part of the status line: type a new value for what it shows.
    private func statusClick(_ action: StatusAction) {
        switch action {
        case .help: showingHelp = true
        case .offset: session.perform(.goToByte)
        case .percent: session.perform(.goToPercent)
        case .line: session.perform(.goToLine)
        case .column: session.perform(.goToColumn)
        }
    }

    // MARK: Drawing

    /// Colours of the syntax classes, from the 16 colours every terminal has (the
    /// terminal's own palette decides the shades); punctuation keeps the text colour.
    private static func colour(of token: TokenClass) -> String {
        switch token {
        case .none, .punctuation: return ""
        case .comment: return ";90"
        case .string: return ";32"
        case .number: return ";33"
        case .keyword: return ";35"
        case .name: return ";36"
        case .type: return ";34"
        case .function: return ";95"
        }
    }

    private static let styleBits = (1 << CellStyle.usedBits) - 1

    /// Escape sequence that selects each cell style, indexed by the style's bits.
    /// A syntax colour only shows where nothing else marks the cell.
    static let sgr: [[UInt8]] = (0...styleBits).map { bits -> [UInt8] in
        let style = CellStyle(rawValue: UInt16(bits))
        var code = "\u{1B}[0"
        if style.contains(.gutter) || style.contains(.dim) {
            code += ";90"
        } else if !style.contains(.control), !style.contains(.match), !style.contains(.selected) {
            code += colour(of: style.token)
        }
        if style.contains(.control) { code += ";31" }
        if style.contains(.match) { code += ";30;43" }
        if style.contains(.selected) { code += ";7" }
		if style.contains(.bold) { code += ";1" }
		if style.contains(.italic) { code += ";3" }
        if style.contains(.underline) { code += ";4" }
        return Array((code + "m").utf8)
    }
    /// For each style, the first one that looks the same in the terminal: the
    /// sequence is only sent when the look changes, not when the bits do.
	static let look: [Int] = {
		var first: [[UInt8]: Int] = [:]
		return sgr.enumerated().map { index, code in
			if let known = first[code] { return known }
			first[code] = index
			return index
		}
	}()
    /// Styles that only set the colour of the character: a blank looks the same in all of them.
    private static let onlyColours: [Bool] = sgr.indices.map { bits in
        CellStyle(rawValue: UInt16(bits)).isDisjoint(with: [.selected, .match, .underline])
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
                let style = App.look[Int(cell.style.rawValue) & App.styleBits]
                if style != current, !(value == 0x20 && current >= 0 && App.onlyColours[style] && App.onlyColours[current]) {
                    out.append(contentsOf: App.sgr[style])
                    current = style
                }
				let isEmoji = column + 1 < frame.columns && cell.isEmojiForm(before: cells[base + column + 1])
				if isEmoji {
					// Not every terminal makes it two columns wide: both are cleared first, and what
					// comes after it is put where it belongs.
					out.append(contentsOf: Array("  \u{1B}[\(column + 1)G".utf8))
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
				if isEmoji { out.append(contentsOf: Array("\u{FE0F}\u{1B}[\(column + 3)G".utf8)) }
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

	/// `text` in at most `width` characters, with … where something was left out.
	private static func shortened(_ text: String, _ width: Int) -> String {
		let scalars = text.unicodeScalars
		if scalars.count <= width { return text }
		guard width > 0 else { return "" }
		return String(String.UnicodeScalarView(scalars.prefix(width - 1))) + "…"
	}

	/// A question and its answers in one row. Where they do not fit, the question is cut
	/// first, as every answer has to be seen; then the longest answers.
	static func choiceLine(_ text: String, _ options: [(key: Character, title: String)], _ width: Int) -> String {
		func answers(_ titleWidth: Int, _ gap: String) -> String {
			options.map { "\($0.key) = " + shortened($0.title, titleWidth) }.joined(separator: gap)
		}
		let longest = options.map { $0.title.unicodeScalars.count }.max() ?? 0
		let whole = answers(longest, "   ")
		let room = width - whole.unicodeScalars.count - 2
		// (A few letters of the question say nothing.)
		if room >= min(text.unicodeScalars.count, 12) { return shortened(text, room) + "  " + whole }
		if room >= -2 { return whole }
		for titleWidth in stride(from: longest, to: 0, by: -1) {
			let line = answers(titleWidth, "  ")
			if line.unicodeScalars.count <= width { return line }
		}
		return options.map { String($0.key) }.joined(separator: " ")
	}

    private func statusLine(_ width: Int) -> String {
        let info = session.statusInfo()
		// At the very edge: changes that are not saved.
		var left = (info.isModified ? "*" : " ") + (info.fileName ?? "[new file]")
        left += " | " + humanSize(info.size)
        left += "  " + (info.mode == .hex ? "HEX" : "TEXT") + " " + (info.overwrite ? "OVR" : "INS")
        left += " " + info.encoding.displayName
        if info.mode == .text { left += " wrap:" + info.wrap.rawValue }
        if info.isInMemory { left += " MEM" }
        if info.isLocked { left += " LOCKED" }
        if info.journalProblem != nil { left += " NO-JOURNAL" }
        if info.isSelecting { left += " SELECT" }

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
        if let status = info.position {
            if info.mode == .text {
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
        "  Ctrl-B  go to byte (decimal or hex)         Start with --ignore-case to find a in A too",
		"  Alt-R  find by regular expressions / as typed (also while typing what to find; when replacing,",
		"         $1 is what the first group matched). Start with --regex to have it on",
		"  Start with --no-tildes to leave out the ~ past the end of the file",
        "  Ctrl-H / F4  text <-> hex view    Tab (hex view)  switch between hex and text column",
        "  Ctrl-K  hex view: line feed, carriage return, tab and other control characters as signs / dots",
        "  Insert / Ctrl-O  insert <-> overwrite       Ctrl-T  line numbers on / off",
        "  Ctrl-W  wrap: word / character / off        Ctrl-E  next encoding",
        "  Shift-arrows or Ctrl-Space  select          Ctrl-A  select all",
        "  Ctrl-C  copy    Ctrl-X  cut    Ctrl-V  paste              Shift-Tab  outdent lines",
        "  Ctrl-Left/Right  by word    Ctrl-Home/End  start / end of file",
        "  Ctrl-Up/Down  jump 1%       Ctrl-PageUp/Down (or Alt-PageUp/Down)  jump 10%",
        "  Alt-Up/Down  scroll without moving the cursor",
        "  Shift with any movement selects (Alt-Shift-PageUp/Down if the terminal keeps Shift-PageUp/Down)",
        "  Mouse: click, drag, wheel; click Ln, Col, the offset, % or F1 help in the status line",
        "  Col 23/50: the cursor's character in its line and the line's length in characters",
        "             (~ estimated, ? not counted yet: very long lines are counted in the background)",
        "  Syntax colours by extension, file name or #! line: JSON, XML, HTML, CSS, Markdown, shell,",
        "             configuration files; JavaScript, Swift up to 256 KB. Start with --no-color to turn them off.",
        "",
        "  Overwriting bytes saves only those bytes. Inserting or deleting moves the",
        "  rest of the file when saving; the save message tells how much was written.",
        "",
        "  MEM in the status line: the file was read into memory; undo survives every save.",
        "  Files up to 10 MB are; --memory-limit SIZE (64M) sets another limit, --memory",
        "  reads a file of any size, --no-memory none.",
        "",
        "  Edit journal: every edit is written at once to NAME.rawedit-journal beside the file.",
        "  After a crash the unsaved edits can be brought back when the file is opened again,",
        "  and a save that was interrupted is finished. Saving and closing remove the journal.",
        "  NO-JOURNAL in the status line: it cannot be written, edits are not protected.",
        "  Start with --no-journal to work without one.",
        "",
		"  Settings (tab width, memory, saving by itself, more keys, …) are read from",
		"  ~/.config/rawedit/config.json, if there is one; the README tells what can be in it.",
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
        if showingHelp {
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
                session.message = "Error: \(error)"
            }
        }
        lines.append(Array(status.utf8))

        var bottom = session.message
        switch session.interaction {
        case .prompt(let prompt):
            adopt(prompt)
            bottom = prompt.label + promptText
            cursor = (min(bottom.unicodeScalars.count, size.columns - 1), lines.count)
        case .choice(let choice):
			bottom = App.choiceLine(choice.text, choice.options.map { ($0.key, $0.title) }, size.columns)
            cursor = nil
        case .busy(_, let text):
            bottom = text
            cursor = nil
        case .none:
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
