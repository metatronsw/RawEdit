#if canImport(RawEditText)
import RawEditText
import RawEditHighlight
#endif

extension TokenClass {
    package init(_ kind: CodeTokenKind) {
        switch kind {
        case .comment: self = .comment
        case .string: self = .string
        case .number: self = .number
        case .keyword: self = .keyword
        case .name: self = .name
        case .type: self = .type
        case .function: self = .function
        case .punctuation: self = .punctuation
        }
    }
}

extension CellStyle {
	init(_ style: CodeTextStyle) {
		self = []
		if style.contains(.bold) { insert(.bold) }
		if style.contains(.italic) { insert(.italic) }
		if style.contains(.underline) { insert(.underline) }
	}
}

/// Syntax colours for the parts of the document that are shown, by byte offset.
///
/// The scanners (`RawEditHighlight`) read a piece of bytes from its beginning and have
/// no state to hand over, so a part of a big file is coloured like this:
///
/// - A *segment* is a stretch of the document that was scanned in one go, or continued
///   from a *restart* (a place the scanner reported where its main loop stood with no
///   state carried over). Going on from a restart gives the same tokens as one scan.
/// - A new segment begins up to `lead` bytes before what is wanted: at the first line
///   start in that part, in the language's starting state. Until the scanner has
///   found its footing the colours can be off; that part is not shown (`trusted`).
///   A construct that began even earlier (a comment of megabytes) is not seen.
/// - Where there is no line start (one huge line), JSON is tried both ways, outside
///   and inside a string, and the one that stays valid JSON for longer is kept.
/// - An edit cuts a segment back to the last restart before it; what follows is
///   scanned again when it is next shown. Segments after the edit only move.
///
/// Languages whose scanner reports no restarts (JavaScript, Swift) are only
/// coloured in files small enough to scan from the start every time (`resumeLimit`).
///
/// Markdown has restarts too, each with what is open there (`MarkdownState`), and a segment
/// begins at a place of the `BlockIndex`, so it is right anywhere in the file. Where the index
/// has not got to yet, a segment is a guess: it is made anew when the index comes to it. Two
/// things stay guesses: the far part of a line of more than `resumeLimit`, and code of a known
/// language that began further back than that.
///
/// The work for one frame is bounded by these limits, never by the size of the file.
struct Colouring {
    /// How far before the wanted part a new segment starts scanning.
    var lead = 64 << 10
    /// The longest stretch scanned again to go on from a restart. A token longer than
    /// this (a string of megabytes) makes the scan start afresh behind it, as a guess.
    var resumeLimit = 256 << 10
    /// How much is scanned beyond what was asked for, so that the next rows are ready.
    var slack = 4 << 10
    /// A segment that has grown this long loses its beginning.
    var trimAt = 1 << 20
    var segmentLimit = 96

    /// No scanner looks further ahead than this from the top of its main loop
    /// (other than over white space, which a restart is never on).
    static let margin = 64

    /// Tokens and restarts of one scan, relative to where it began.
    struct Scan: Sendable {
        var tokens: [CodeToken]
        var restarts: [Int]
        var length: Int
		/// Bold, italic and underlined parts, for a language that has them.
		var styles: [CodeStyledRange] = []
		/// For Markdown: what is open at each of the restarts.
		var states: [MarkdownState] = []
    }

    struct Segment: Sendable {
        var id = 0
        /// Document offset that every other position here is relative to. (An edit
        /// before the segment only changes this.)
        var base: Int
        /// Where scanning began.
        var start = 0
        /// From here on the colours are taken to be right.
        var trusted = 0
        /// Scanned up to here.
        var end: Int
        var tokens: [CodeToken]
        /// Places to go on from, all at least `margin` before the end of the scan that found them.
        var restarts: [Int]
		var styles: [CodeStyledRange] = []
        /// Scanning from `start` in the starting state gives these tokens (false when
        /// the segment began inside a JSON string).
        var startIsRestart = true
		/// For Markdown: what is open at `start` and at each of the restarts.
		var startState: MarkdownState?
		var states: [MarkdownState] = []
		/// Begun without knowing what is open there.
		var isGuess = false
        var used = 0

        /// Where to scan from to go on past `end`.
        var resume: Int? { restarts.last ?? (startIsRestart ? start : nil) }
		var resumeState: MarkdownState? { states.last ?? startState }

        /// Forgets everything from `point` on (a restart, or `start`).
        mutating func truncate(to point: Int) {
            var keep = tokens.count
            while keep > 0, tokens[keep - 1].range.lowerBound >= point { keep -= 1 }
            tokens.removeSubrange(keep...)
            // Neighbouring tokens of one kind are joined, so one may reach across the restart.
            if let last = tokens.last, last.range.upperBound > point {
                tokens[tokens.count - 1].range = last.range.lowerBound..<point
            }
            while let last = restarts.last, last > point { restarts.removeLast() }
			if states.count > restarts.count { states.removeLast(states.count - restarts.count) }
			while let last = styles.last, last.range.lowerBound >= point { styles.removeLast() }
			if let last = styles.last, last.range.upperBound > point {
				styles[styles.count - 1].range = last.range.lowerBound..<point
			}
            end = point
        }

        /// Replaces everything from `point` on by a scan that began there.
        mutating func append(_ scan: Scan, at point: Int) {
            truncate(to: point)
            tokens.reserveCapacity(tokens.count + scan.tokens.count)
            for token in scan.tokens {
                tokens.append(CodeToken(kind: token.kind, range: token.range.lowerBound + point..<token.range.upperBound + point))
            }
            for restart in scan.restarts where restart > 0 { restarts.append(restart + point) }
			// (None of Markdown's is at 0.)
			states += scan.states
			for one in scan.styles {
				styles.append(CodeStyledRange(style: one.style, range: one.range.lowerBound + point..<one.range.upperBound + point))
			}
            end = point + scan.length
        }

        /// Drops what is before `point` (a restart): the segment begins there from now on.
        mutating func trim(before point: Int) {
            var first = 0
            while first < tokens.count, tokens[first].range.upperBound <= point { first += 1 }
            tokens.removeSubrange(0..<first)
            if let token = tokens.first, token.range.lowerBound < point {
                tokens[0].range = point..<token.range.upperBound
            }
            var index = 0
            while index < restarts.count, restarts[index] < point { index += 1 }
            restarts.removeSubrange(0..<index)
			if !states.isEmpty {
				states.removeSubrange(0..<index)
				startState = states.first
			}
			styles.removeAll { $0.range.upperBound <= point }
			if let first = styles.first, first.range.lowerBound < point {
				styles[0].range = point..<first.range.upperBound
			}
            start = point
            trusted = max(trusted, point)
            startIsRestart = true
        }
    }

    private(set) var segments: [Segment] = []
    private var clock = 0
    private var nextID = 1
    /// Bytes of lead that new segments may still use in this frame.
    private var leadBudget = 0
    /// How many bytes have been scanned on the editor's own thread (diagnostics).
    private(set) var scannedBytes = 0

    mutating func removeAll() { segments.removeAll() }

    /// Several far-apart places can need a segment of their own in one frame (long
    /// lines, each shown at a column far from its start): together they get four
    /// leads, after that a sixteenth each.
    mutating func beginFrame() { leadBudget = lead * 4 }

    // MARK: Scanning (pure; also run by the background prefetch)

    /// Scans `bytes` in the language's starting state. `isTail`: they run to the end of the document.
	/// `wanted`: how many of them are needed now; what may still depend on the bytes that follow is
	/// only kept as far as that, and scanned again when more is asked for.
	/// `state`: for Markdown that begins somewhere in a file.
    static func scan(
		_ bytes: [UInt8], _ language: CodeLanguageKind, from state: MarkdownState? = nil, isTail: Bool, wanted: Int = .max
	) -> Scan {
		if language == .markdown {
			let part = MarkdownPart(bytes, from: state ?? MarkdownState(), spacing: 1 << 10)
			return Scan(
				tokens: part.tokens, restarts: part.restarts.map { $0.offset },
				length: isTail ? bytes.count : min(max(part.styles.settled, wanted), bytes.count),
				styles: part.styles.ranges, states: part.restarts.map { $0.state })
		}
        var scanner = CodeScanner(bytes: bytes)
        language.scan(&scanner)
        var restarts = scanner.restarts
        if !isTail {
            // What was scanned just before the end may have looked for something beyond it.
            while let last = restarts.last, last > bytes.count - margin { restarts.removeLast() }
        }
		var result = Scan(tokens: scanner.tokens, restarts: restarts, length: bytes.count)
		if let found = language.textStyles(in: bytes) {
			result.styles = found.ranges
			if !isTail { result.length = min(max(found.settled, wanted), bytes.count) }
		}
		return result
    }

    /// Scans JSON `bytes` that begin inside a string.
    static func scanInsideString(_ bytes: [UInt8], isTail: Bool) -> Scan {
        var scan = scan([0x22] + bytes, .json, isTail: isTail)
        scan.tokens = scan.tokens.compactMap { token in
            let lower = max(token.range.lowerBound - 1, 0)
            let upper = token.range.upperBound - 1
            return upper > lower ? CodeToken(kind: token.kind, range: lower..<upper) : nil
        }
        scan.restarts = scan.restarts.compactMap { $0 >= 1 ? $0 - 1 : nil }
        scan.length -= 1
        return scan
    }

    /// The bytes that end a literal in JSON.
    private static let jsonMarks = Array("\"{}[],:".utf8)

    @inline(__always) private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    /// Where `bytes` stop being JSON, given the tokens found in them: the first byte
    /// from `from` on that is in no token and is not white space. (Outside strings
    /// JSON only has punctuation, numbers and `true` / `false` / `null`, all of which
    /// are tokens.) A comment counts as well: the scanner allows them, but what
    /// looks like one is far more often the `//` of an address inside a string, and
    /// then it would hide everything up to the next line feed. `Int.max` if there is none.
    static func firstStray(_ bytes: [UInt8], _ tokens: [CodeToken], from: Int) -> Int {
        var position = from
        for token in tokens where token.range.upperBound > position {
            var index = position
            while index < token.range.lowerBound {
                if !isSpace(bytes[index]) { return index }
                index += 1
            }
            if token.kind == .comment { return max(token.range.lowerBound, position) }
            position = token.range.upperBound
        }
        while position < bytes.count {
            if !isSpace(bytes[position]) { return position }
            position += 1
        }
        return .max
    }

	/// Where to begin with Markdown to be right at `offset`, at most `reach` bytes before it. `places`: in
	/// order, all there are in that part.
	static func start(for offset: Int, among places: [MarkdownPlace], reach: Int) -> MarkdownPlace? {
		var inCode: MarkdownPlace?, back = 0
		for place in places.reversed() where place.offset <= offset {
			if offset - place.offset > reach { break }
			if !place.state.isInKnownLanguage { return place }
			// Code that began too far back: it is scanned with some run-up.
			if back < 2 { inCode = place }
			back += 1
		}
		return inCode
	}

	/// A new segment of Markdown for `range` that begins at `place`.
	static func fresh(
		_ snapshot: TextSnapshot, from place: MarkdownPlace, isGuess: Bool, covering range: Range<Int>, slack: Int
	) throws -> Segment {
		let count = snapshot.count
		let to = min(range.upperBound + max(slack, (range.upperBound - place.offset) / 4), count)
		let scan = scan(
			try snapshot.bytes(in: place.offset..<to), .markdown, from: place.state, isTail: to == count,
			wanted: range.upperBound - place.offset)
		return Segment(
			base: place.offset, end: scan.length, tokens: scan.tokens, restarts: scan.restarts, styles: scan.styles,
			startState: place.state, states: scan.states, isGuess: isGuess)
	}

    /// A new segment for `range`, which it reaches after up to `lead` bytes of run-up.
    static func fresh(
        _ snapshot: TextSnapshot, _ language: CodeLanguageKind, covering range: Range<Int>, lead: Int, slack: Int
    ) throws -> Segment {
        let count = snapshot.count
        let to = min(range.upperBound + slack, count)
		let isMarkdown = language == .markdown
        let from = language.isRestartable || isMarkdown ? max(range.lowerBound - lead, 0) : 0
        guard from > 0 else {
            let scan = scan(try snapshot.bytes(in: 0..<to), language, isTail: to == count, wanted: range.upperBound)
            return Segment(base: 0, end: scan.length, tokens: scan.tokens, restarts: scan.restarts, styles: scan.styles,
				startState: isMarkdown ? MarkdownState() : nil, states: scan.states)
        }
        // With the byte before, to see whether `from` itself starts a line.
        let bytes = try snapshot.bytes(in: from - 1..<to)
        let wanted = range.lowerBound - (from - 1)
        var first = 1
        var atLineStart = false
        if let lineFeed = bytes[0..<wanted].firstIndex(of: 0x0A) {
            first = lineFeed + 1
            atLineStart = true
        } else if language == .json {
            // Not on a character that a backslash before it changes the meaning of.
            while first < wanted, bytes[first - 1] == 0x5C { first += 1 }
        }
        let content = Array(bytes[first...])
        let isTail = to == count
		var scan = scan(content, language, isTail: isTail, wanted: isMarkdown ? range.upperBound - (from - 1 + first) : .max)
        var startIsRestart = true
        if !atLineStart, language == .json {
            // Nothing tells whether this is inside a string: try both. The first
            // literal may be cut in half, which is not held against starting outside.
            var word = 0
            while word < content.count, content[word] > 0x20, !Colouring.jsonMarks.contains(content[word]) { word += 1 }
            let inside = scanInsideString(content, isTail: isTail)
            if firstStray(content, inside.tokens, from: 0) > firstStray(content, scan.tokens, from: word) {
                scan = inside
                startIsRestart = false
            }
        }
        let start = from - 1 + first
        return Segment(
            base: start, trusted: min(range.lowerBound - start, lead / 2), end: scan.length, tokens: scan.tokens,
            restarts: scan.restarts, styles: scan.styles, startIsRestart: startIsRestart,
			startState: isMarkdown ? MarkdownState() : nil, states: scan.states, isGuess: isMarkdown)
    }

    // MARK: Lookup

    /// Tokens around some part of the document, relative to `base`.
    struct Run {
        let tokens: [CodeToken]
		let styles: [CodeStyledRange]
        let base: Int

		init(_ segment: Segment) {
			tokens = segment.tokens
			styles = segment.styles
			base = segment.base
		}
    }

    /// Index of the segment to use for something that begins at `offset`: one whose
    /// trusted part has begun by then and that ends not too far before it. Of several,
    /// the one that reaches furthest.
    private func segment(for offset: Int) -> Int? {
        var best: Int?
        for index in segments.indices {
            let segment = segments[index]
            guard segment.base + segment.trusted <= offset, offset <= segment.base + segment.end + lead else { continue }
            if let other = best, segments[other].base + segments[other].end >= segment.base + segment.end { continue }
            best = index
        }
        return best
    }

    private mutating func add(_ segment: Segment) -> Int {
        var segment = segment
        segment.id = nextID
        segment.used = clock
        nextID += 1
        if segments.count >= segmentLimit, let oldest = segments.indices.min(by: { segments[$0].used < segments[$1].used }) {
            segments.remove(at: oldest)
        }
        segments.append(segment)
        return segments.count - 1
    }

    /// The tokens for `range` of the document, scanning what is missing. Nil if this
    /// part cannot be coloured (a language that only works from the start of a file,
    /// in a file too big for that).
    mutating func run(
        covering wanted: Range<Int>, _ snapshot: TextSnapshot, _ language: CodeLanguageKind, _ blocks: BlockIndex
    ) throws -> Run? {
        let count = snapshot.count
        let range = wanted.clamped(to: 0..<count)
        guard !range.isEmpty else { return nil }
        clock += 1
		let isMarkdown = language == .markdown
		var place: MarkdownPlace?
		if isMarkdown {
			// (A part of the lead is always allowed, see `beginFrame`.)
			let reach = min(resumeLimit, max(leadBudget, lead / 16))
			place = Colouring.start(for: range.lowerBound, among: blocks.places(before: range.lowerBound, reach: reach), reach: reach)
			if place != nil {
				segments.removeAll { $0.isGuess && $0.base <= range.lowerBound && range.lowerBound <= $0.base + $0.end + lead }
			}
		}
        if let index = segment(for: range.lowerBound) {
            let base = segments[index].base
            let covered = base + segments[index].end
            if range.upperBound <= covered || covered >= count {
                segments[index].used = clock
                return Run(segments[index])
            }
            if let resume = segments[index].resume, range.upperBound - (base + resume) <= resumeLimit {
                let from = base + resume
                // The further back the restart, the more is scanned ahead, so that
                // going on costs about the same per byte either way.
                let to = min(range.upperBound + max(slack, (range.upperBound - from) / 4), count)
				let scan = Colouring.scan(
					try snapshot.bytes(in: from..<to), language, from: segments[index].resumeState, isTail: to == count,
					wanted: range.upperBound - from)
                scannedBytes += scan.length
                segments[index].append(scan, at: resume)
                segments[index].used = clock
                if range.lowerBound - (base + segments[index].start) > trimAt {
                    let keep = range.lowerBound - base - lead
                    if let cut = segments[index].restarts.last(where: { $0 <= keep }) { segments[index].trim(before: cut) }
                }
                return Run(segments[index])
            }
        }
		guard language.isRestartable || isMarkdown || count <= resumeLimit else { return nil }
		if isMarkdown {
			let guess = place == nil ? blocks.guess(before: range.lowerBound) : nil
			if let from = place ?? guess, range.lowerBound - from.offset <= max(min(resumeLimit, leadBudget), lead / 16) {
				let segment = try Colouring.fresh(snapshot, from: from, isGuess: place == nil, covering: range, slack: slack)
				leadBudget -= range.lowerBound - segment.base
				scannedBytes += segment.end
				return Run(segments[add(segment)])
			}
		}
        let run = min(lead, max(leadBudget, lead / 16))
        let segment = try Colouring.fresh(
            snapshot, language, covering: range, lead: run,
            slack: language.isRestartable || isMarkdown ? slack : max(slack, range.upperBound / 4))
        leadBudget -= range.lowerBound - segment.base
        // (A start that was tried both ways was scanned twice.)
        scannedBytes += segment.end * (segment.startIsRestart ? 1 : 2)
        let index = add(segment)
        return Run(segments[index])
    }

    // MARK: Edits

    /// Brings the segments in line with an edit that replaced `removed` bytes at
    /// `offset` by `inserted` bytes (nil: some other change from `offset` on).
    mutating func edited(at offset: Int, removed: Int?, inserted: Int?) {
        var index = 0
        while index < segments.count {
            let base = segments[index].base
            let start = base + segments[index].start
            if offset > base + segments[index].end {
                // Before the edit: nothing in it looked that far.
            } else if offset < start {
                // After the edit: the same bytes, somewhere else. (If it begins so soon
                // after the edit that a new segment's run-up would have covered the
                // edit, it is made anew instead.)
				// (And what is open in Markdown may have changed with it.)
                guard let removed, let inserted, offset + removed + lead <= start, segments[index].startState == nil else {
                    segments.remove(at: index)
                    continue
                }
                segments[index].base += inserted - removed
            } else {
                // Cut back to the last restart that did not look as far as the edit.
                let limit = offset - base - Colouring.margin
                let restarts = segments[index].restarts
                var low = 0
                var high = restarts.count
                while low < high {
                    let mid = (low + high) >> 1
                    if restarts[mid] <= limit { low = mid + 1 } else { high = mid }
                }
                if low > 0 {
                    segments[index].truncate(to: restarts[low - 1])
                } else if segments[index].startIsRestart {
                    segments[index].truncate(to: segments[index].start)
                } else {
                    segments.remove(at: index)
                    continue
                }
            }
            index += 1
        }
    }

    // MARK: Background prefetch

    /// What the background layout job needs to colour the rows it lays out.
    struct Plan: Sendable {
        let language: CodeLanguageKind
        let lead: Int
        let slack: Int
        let resumeLimit: Int
        /// The segment to continue for rows after the buffer: where to scan from, and
        /// how far it is scanned already.
        var forward: (segment: Int, from: Int, covered: Int)?
		/// What is open there, for Markdown, and where to begin for rows before the buffer.
		var forwardState: MarkdownState?
		var places: [MarkdownPlace] = []
        /// Rows before the buffer need a segment of their own if they begin before this.
        var trustedFrom: Int
    }

    struct Prefetched: Sendable {
        var forward: (segment: Int, from: Int, covered: Int, scan: Scan)?
        var backward: Segment?
    }

    /// For a buffer of rows covering `buffer`.
    func plan(_ language: CodeLanguageKind, buffer: Range<Int>, _ blocks: BlockIndex) -> Plan {
        var plan = Plan(
            language: language, lead: lead, slack: slack, resumeLimit: resumeLimit, forward: nil, trustedFrom: .max)
        if let index = segment(for: buffer.upperBound), let resume = segments[index].resume {
            let segment = segments[index]
            plan.forward = (segment.id, segment.base + resume, segment.base + segment.end)
			plan.forwardState = segment.resumeState
        }
		if language == .markdown { plan.places = blocks.places(before: buffer.lowerBound, reach: resumeLimit * 2) }
        if let index = segment(for: buffer.lowerBound) { plan.trustedFrom = segments[index].base + segments[index].trusted }
        return plan
    }

    /// Runs on any thread: colours rows that were laid out after and before the buffer.
    static func prefetch(
        _ plan: Plan, _ snapshot: TextSnapshot, forward: Range<Int>?, backward: Range<Int>?
    ) throws -> Prefetched {
        var result = Prefetched()
        let count = snapshot.count
        if let rows = forward, let from = plan.forward, rows.upperBound > from.covered, from.covered < count,
            rows.upperBound - from.from <= plan.resumeLimit
        {
            let to = min(rows.upperBound + plan.slack, count)
			let scan = scan(
				try snapshot.bytes(in: from.from..<to), plan.language, from: plan.forwardState, isTail: to == count,
				wanted: rows.upperBound - from.from)
            result.forward = (from.segment, from.from, from.covered, scan)
        }
		let isMarkdown = plan.language == .markdown
        if let rows = backward, plan.language.isRestartable || isMarkdown, rows.lowerBound < plan.trustedFrom,
            rows.count <= plan.resumeLimit
        {
			if isMarkdown, let place = start(for: rows.lowerBound, among: plan.places, reach: plan.resumeLimit) {
				result.backward = try fresh(snapshot, from: place, isGuess: false, covering: rows, slack: plan.slack)
				return result
			}
            result.backward = try fresh(snapshot, plan.language, covering: rows, lead: plan.lead, slack: plan.slack)
        }
        return result
    }

    /// Takes over what `prefetch` made, unless the segments have changed since the plan.
    mutating func adopt(_ result: Prefetched) {
        clock += 1
        if let forward = result.forward, let index = segments.firstIndex(where: { $0.id == forward.segment }),
            let resume = segments[index].resume, segments[index].base + resume == forward.from,
            segments[index].base + segments[index].end == forward.covered
        {
            segments[index].append(forward.scan, at: resume)
            segments[index].used = clock
        }
        if let backward = result.backward { _ = add(backward) }
    }

	/// Whether something in `range` was only guessed and can now be known.
	func isOutdated(_ range: Range<Int>, _ blocks: BlockIndex) -> Bool {
		segments.contains { segment in
			let shown = max(range.lowerBound, segment.base + segment.trusted)
			guard segment.isGuess, shown < range.upperBound, range.lowerBound < segment.base + segment.end else { return false }
			return Colouring.start(for: shown, among: blocks.places(before: shown, reach: resumeLimit), reach: resumeLimit) != nil
		}
	}
}

/// Walks the tokens of a run along one row: offsets must not decrease.
struct TokenCursor {
    private let tokens: [CodeToken]
	private let styles: [CodeStyledRange]
    private let base: Int
    private var index: Int
	private var styleIndex: Int

    init(_ run: Colouring.Run, from offset: Int) {
        tokens = run.tokens
		styles = run.styles
        base = run.base
        let relative = offset - run.base
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = (low + high) >> 1
            if tokens[mid].range.upperBound <= relative { low = mid + 1 } else { high = mid }
        }
        index = low
		low = 0
		high = styles.count
		while low < high {
			let mid = (low + high) >> 1
			if styles[mid].range.upperBound <= relative { low = mid + 1 } else { high = mid }
		}
		styleIndex = low
    }

	/// The look of the character at `offset`: its token class, and bold, italic, underlined.
    mutating func style(at offset: Int) -> CellStyle {
		while styleIndex < styles.count, styles[styleIndex].range.upperBound <= offset - base { styleIndex += 1 }
		guard styleIndex < styles.count, styles[styleIndex].range.lowerBound <= offset - base else { return token(at: offset) }
		return token(at: offset).union(CellStyle(styles[styleIndex].style))
	}

	private mutating func token(at offset: Int) -> CellStyle {
        let relative = offset - base
        while index < tokens.count, tokens[index].range.upperBound <= relative { index += 1 }
        guard index < tokens.count, tokens[index].range.lowerBound <= relative else { return [] }
        return CellStyle(token: TokenClass(tokens[index].kind))
    }
}
