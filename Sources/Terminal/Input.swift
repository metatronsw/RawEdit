import RawEditSession

enum Key: Equatable {
    case text(String)
    case enter, tab, backspace, delete, insert, escape
    case up, down, left, right, home, end, pageUp, pageDown
    case function(Int)
    /// Ctrl + letter (lowercase), or " " for Ctrl-Space.
    case control(Character)
}

struct KeyEvent: Equatable {
    var key: Key
    var shift = false
    var alt = false
    var control = false
}

extension KeyEvent {
	/// As it is written in the settings.
	var chord: KeyChord? {
		var modifiers: KeyChord.Modifiers = []
		if shift { modifiers.insert(.shift) }
		if alt { modifiers.insert(.option) }
		if control { modifiers.insert(.control) }
		switch key {
		case .text(let text): return KeyChord(key: text, modifiers)
		case .control(let letter): return KeyChord(key: String(letter), modifiers.union(.control))
		case .function(let number): return KeyChord(key: "f\(number)", modifiers)
		case .enter: return KeyChord(key: "return", modifiers)
		case .tab: return KeyChord(key: "tab", modifiers)
		case .backspace: return KeyChord(key: "backspace", modifiers)
		case .delete: return KeyChord(key: "delete", modifiers)
		case .insert: return KeyChord(key: "insert", modifiers)
		case .escape: return KeyChord(key: "escape", modifiers)
		case .up: return KeyChord(key: "up", modifiers)
		case .down: return KeyChord(key: "down", modifiers)
		case .left: return KeyChord(key: "left", modifiers)
		case .right: return KeyChord(key: "right", modifiers)
		case .home: return KeyChord(key: "home", modifiers)
		case .end: return KeyChord(key: "end", modifiers)
		case .pageUp: return KeyChord(key: "pageup", modifiers)
		case .pageDown: return KeyChord(key: "pagedown", modifiers)
		}
	}
}

struct MouseEvent: Equatable {
    enum Kind { case press, drag, release, wheelUp, wheelDown }
    var kind: Kind
    /// 0-based screen position.
    var column: Int
    var row: Int
    var shift = false
}

enum InputEvent: Equatable {
    case key(KeyEvent)
    case mouse(MouseEvent)
    case paste([UInt8])
}

/// Turns the raw byte stream of a terminal into key, mouse and paste events.
struct InputParser {
    /// The terminal's Backspace key sends Ctrl-H (0x08) rather than DEL (0x7F).
    var backspaceIsControlH = false
    private var pending: [UInt8] = []
    private var pasting: [UInt8]?

    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]  // ESC [ 2 0 1 ~

    mutating func feed(_ bytes: [UInt8]) -> [InputEvent] {
        pending.append(contentsOf: bytes)
        var events: [InputEvent] = []
        var i = 0

        func modified(_ key: Key, _ modifier: Int) -> InputEvent {
            let bits = max(modifier, 1) - 1
            return .key(KeyEvent(key: key, shift: bits & 1 != 0, alt: bits & 2 != 0, control: bits & 4 != 0))
        }

        loop: while i < pending.count {
            if var pasted = pasting {
                // Inside a bracketed paste: everything up to the end marker is literal.
                let rest = pending[i...]
                if let end = InputParser.firstRange(of: InputParser.pasteEnd, in: rest) {
                    pasted.append(contentsOf: pending[i..<end])
                    events.append(.paste(pasted))
                    pasting = nil
                    i = end + InputParser.pasteEnd.count
                    continue
                }
                // Keep a possible partial end marker for the next read.
                let keep = min(InputParser.pasteEnd.count - 1, pending.count - i)
                pasted.append(contentsOf: pending[i..<pending.count - keep])
                pasting = pasted
                i = pending.count - keep
                break
            }

            let byte = pending[i]
            if byte == 0x1B {
                // Alone so far: the Escape key, or the start of a sequence whose rest is
                // still on its way (a slow connection). `flush` decides when nothing follows.
                guard i + 1 < pending.count else { break loop }
                let next = pending[i + 1]
                if next == 0x5B {  // CSI
                    var j = i + 2
                    while j < pending.count, !(0x40...0x7E).contains(pending[j]) { j += 1 }
                    guard j < pending.count else { break loop }  // incomplete, wait for more
                    let final = pending[j]
                    let body = String(decoding: pending[i + 2..<j], as: UTF8.self)
                    i = j + 1
                    if body.hasPrefix("<") {
                        let parts = body.dropFirst().split(separator: ";").compactMap { Int($0) }
                        guard parts.count == 3 else { continue }
                        let code = parts[0]
                        var mouse = MouseEvent(kind: .press, column: parts[1] - 1, row: parts[2] - 1, shift: code & 4 != 0)
                        if code & 64 != 0 {
                            mouse.kind = code & 1 == 0 ? .wheelUp : .wheelDown
                        } else if final == 0x6D {
                            mouse.kind = .release
                        } else if code & 32 != 0 {
                            mouse.kind = .drag
                        }
                        if code & 3 == 0 || code & 64 != 0 { events.append(.mouse(mouse)) }
                        continue
                    }
                    let parts = body.split(separator: ";").map { Int($0) ?? 1 }
                    let modifier = parts.count > 1 ? parts[1] : 1
                    switch final {
                    case 0x41: events.append(modified(.up, modifier))
                    case 0x42: events.append(modified(.down, modifier))
                    case 0x43: events.append(modified(.right, modifier))
                    case 0x44: events.append(modified(.left, modifier))
                    case 0x48: events.append(modified(.home, modifier))
                    case 0x46: events.append(modified(.end, modifier))
                    case 0x5A: events.append(.key(KeyEvent(key: .tab, shift: true)))
                    case 0x50...0x53: events.append(modified(.function(Int(final) - 0x50 + 1), modifier))
                    case 0x7E:
                        switch parts.first ?? 0 {
                        case 1, 7: events.append(modified(.home, modifier))
                        case 2: events.append(modified(.insert, modifier))
                        case 3: events.append(modified(.delete, modifier))
                        case 4, 8: events.append(modified(.end, modifier))
                        case 5: events.append(modified(.pageUp, modifier))
                        case 6: events.append(modified(.pageDown, modifier))
                        case 11...15: events.append(modified(.function(parts[0] - 10), modifier))
                        case 17...21: events.append(modified(.function(parts[0] - 11), modifier))
                        case 23, 24: events.append(modified(.function(parts[0] - 12), modifier))
                        case 200: pasting = []
                        default: break
                        }
                    default: break
                    }
                    continue
                }
                if next == 0x4F {  // SS3
                    guard i + 2 < pending.count else { break loop }
                    let final = pending[i + 2]
                    i += 3
                    switch final {
                    case 0x41: events.append(.key(KeyEvent(key: .up)))
                    case 0x42: events.append(.key(KeyEvent(key: .down)))
                    case 0x43: events.append(.key(KeyEvent(key: .right)))
                    case 0x44: events.append(.key(KeyEvent(key: .left)))
                    case 0x48: events.append(.key(KeyEvent(key: .home)))
                    case 0x46: events.append(.key(KeyEvent(key: .end)))
                    case 0x50...0x53: events.append(.key(KeyEvent(key: .function(Int(final) - 0x50 + 1))))
                    default: break
                    }
                    continue
                }
                // ESC followed by something else: Alt + that key. Let the next round parse the key.
                i += 1
                let (parsed, used) = parseOne(pending, at: i)
                i += used
                if case .key(var key)? = parsed {
                    key.alt = true
                    events.append(.key(key))
                } else {
                    events.append(.key(KeyEvent(key: .escape)))
                }
                continue
            }

            let (event, used) = parseOne(pending, at: i)
            if used == 0 { break }  // incomplete UTF-8, wait for more
            i += used
            if let event { events.append(event) }
        }
        pending.removeFirst(i)
        return events
    }

    /// Bytes are held back that may be the start of something longer: a lone ESC, half
    /// an escape sequence, half a character. (Not inside a paste, which just goes on.)
    var isWaiting: Bool { pasting == nil && !pending.isEmpty }

    /// Nothing followed in time: a lone ESC is the Escape key; half a sequence or half
    /// a character is dropped.
    mutating func flush() -> [InputEvent] {
        guard isWaiting else { return [] }
        let held = pending
        pending = []
        return held == [0x1B] ? [.key(KeyEvent(key: .escape))] : []
    }

    /// Parses one plain key or a run of text at `index`. Returns how many bytes were used (0 = need more).
    private func parseOne(_ bytes: [UInt8], at index: Int) -> (InputEvent?, Int) {
        guard index < bytes.count else { return (nil, 0) }
        let byte = bytes[index]
        switch byte {
        case 0x0D, 0x0A: return (.key(KeyEvent(key: .enter)), 1)
        case 0x09: return (.key(KeyEvent(key: .tab)), 1)
        case 0x7F: return (.key(KeyEvent(key: .backspace)), 1)
        case 0x08:
            // Ctrl-H, unless this is what the terminal's Backspace key sends.
            if backspaceIsControlH { return (.key(KeyEvent(key: .backspace)), 1) }
            return (.key(KeyEvent(key: .control("h"), control: true)), 1)
        case 0x00: return (.key(KeyEvent(key: .control(" "), control: true)), 1)
        case 0x01...0x1A:
            return (.key(KeyEvent(key: .control(Character(Unicode.Scalar(byte + 0x60))), control: true)), 1)
        case 0x1B...0x1F: return (nil, 1)
        default: break
        }
        // A run of printable text (typed characters or an unbracketed paste).
        var end = index
        while end < bytes.count, bytes[end] >= 0x20, bytes[end] != 0x7F { end += 1 }
        // Do not cut a UTF-8 sequence in half at the end of the buffer.
        if end == bytes.count {
            var start = end - 1
            while start > index, bytes[start] & 0xC0 == 0x80 { start -= 1 }
            let lead = bytes[start]
            let needed = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
            if end - start < needed { end = start }
        }
        if end == index { return (nil, 0) }
        return (.key(KeyEvent(key: .text(String(decoding: bytes[index..<end], as: UTF8.self)))), end - index)
    }

    private static func firstRange(of pattern: [UInt8], in bytes: ArraySlice<UInt8>) -> Int? {
        guard bytes.count >= pattern.count else { return nil }
        for start in bytes.startIndex...(bytes.endIndex - pattern.count)
        where bytes[start..<start + pattern.count].elementsEqual(pattern) {
            return start
        }
        return nil
    }
}
