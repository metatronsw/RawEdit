import RawEditCore

/// UI-independent editor state: cursor, selection, scrolling, wrapping, text and
/// hex views. A front end feeds it key/mouse commands and draws the `Frame` it renders.
///
/// Not thread-safe; use from one thread. Slow work is handed out as `Sendable`
/// jobs (`prefetchJob`, `searchJob`, `findAllJob`) that can run anywhere and whose
/// results are applied back here.
public final class Editor {
    public enum Mode: Sendable { case text, hex }
    public enum HexPane: Sendable { case hex, ascii }
    public enum Movement: Sendable {
        case left, right, up, down
        case lineStart, lineEnd
        case pageUp, pageDown
        case documentStart, documentEnd
        case wordLeft, wordRight
    }

    public let document: Document

    public private(set) var mode: Mode = .text
    public var encoding: TextEncoding = .utf8
    public var wrap: WrapMode = .word
    /// Wrap at this column instead of the window edge.
    public var wrapColumn: Int?
    public var tabWidth = 4
    /// Typing replaces instead of inserting.
    public var overwrite = false
    public var hexPane: HexPane = .hex
    /// Bytes per row in hex view; nil picks 16 or 8 depending on the width.
    public var hexBytesPerRowSetting: Int?
    /// How many screens of rows to keep laid out above and below the visible part.
    public var bufferScreens = 3

    public private(set) var cursor = 0
    public private(set) var anchor: Int?
    /// Offset of the first visible row.
    public private(set) var topOffset = 0
    public private(set) var horizontalScroll = 0
    /// Current search hit (highlighted).
    public private(set) var match: Range<Int>?
    public private(set) var width: Int
    public private(set) var height: Int
    public var clipboard: [UInt8] = []
    /// Set when a command could not be carried out; the front end shows and clears it.
    public var notice: String?

    private var hexLowNibble = false
    private var preferredColumn: Int?
    private var cache: [Row] = []
    private var cacheVersion = -1
    private var cacheParams: LayoutParams?
    /// What is known about the columns of the long lines in view, by line start.
    private var maps: [Int: ColumnMap] = [:]
    /// Progress of the line index when rows with unknown bounds were last looked at.
    private var provisionalStamp = -1
    /// Tunable for tests; see `TextLayout.longLineLimit` and `ColumnMap`.
    var longLineLimit = TextLayout.longLineLimit
    var columnReach = 8 << 20
    /// How far lookups walk from an estimated position before estimating afresh. Must
    /// be much more than a screen's width, or the view and the cursor would be
    /// estimated separately and drift apart.
    var estimateReach = 64 << 10
    var checkpointSpacing = 16 << 10
    var columnJobSlice = 16 << 20
    private var knownLineCount = 1

    private enum TypingKind { case insert, backspace, delete }
    private var typingRun: (kind: TypingKind, at: Int, version: Int)?

    static let clipboardLimit = 256 << 20

    public init(document: Document, columns: Int = 80, rows: Int = 24) {
        self.document = document
        width = max(columns, 8)
        height = max(rows, 1)
    }

    // MARK: Geometry

    public func resize(columns: Int, rows: Int) {
        width = max(columns, 8)
        height = max(rows, 1)
    }

    private static func digits(_ value: Int, radix: Int = 10) -> Int {
        var n = 1
        var v = value
        while v >= radix {
            v /= radix
            n += 1
        }
        return n
    }

    /// Width of the line-number column. Derived from the file size so it does not
    /// jump around while the line index is still being built.
    public var gutterWidth: Int {
        max(Editor.digits(max(document.count / 20, 9999)), Editor.digits(knownLineCount)) + 1
    }

    var textWidth: Int { max(width - gutterWidth, 4) }

    var params: LayoutParams {
        LayoutParams(
            encoding: encoding, width: max(wrapColumn ?? textWidth, 1), wrap: wrap, tabWidth: tabWidth,
            longLineLimit: longLineLimit)
    }

    private var hexOffsetDigits: Int { max(8, Editor.digits(document.count, radix: 16)) }
    private var hexGutter: Int { hexOffsetDigits + 2 }
    public var hexBytesPerRow: Int {
        if let setting = hexBytesPerRowSetting { return max(setting, 1) }
        return width >= hexGutter + 16 * 3 + 1 + 1 + 16 ? 16 : 8
    }
    private func hexColumn(_ i: Int) -> Int { hexGutter + i * 3 + i / 8 }
    private var asciiStart: Int {
        let b = hexBytesPerRow
        return hexGutter + b * 3 + (b - 1) / 8 + 1
    }

    // MARK: Row cache

    /// Brings cached state in line with the document and the layout settings.
    private func sync() {
        let current = params
        if cacheVersion != document.version || cacheParams != current {
            cache.removeAll()
            // Column positions do not depend on the window width, only on how text is decoded.
            if cacheVersion != document.version || cacheParams?.encoding != current.encoding
                || cacheParams?.tabWidth != current.tabWidth || cacheParams?.wrap != current.wrap
            {
                maps.removeAll()
            }
            cacheVersion = document.version
            cacheParams = current
        }
        let count = document.count
        cursor = min(cursor, count)
        if let a = anchor { anchor = min(a, count) }
        topOffset = min(topOffset, count)
        if let m = match, m.upperBound > count { match = nil }
        resolveProvisionalRows()
    }

    /// With wrapping off, a row may stand in for a line whose start or end the line
    /// index could not tell yet. Once the index has got there, lay those rows out again.
    private func resolveProvisionalRows() {
        guard mode == .text, wrap == .none, let first = cache.first, let last = cache.last else { return }
        let pseudoStart = !first.startsLine && first.start > 0
        guard pseudoStart || last.endIsProvisional else { return }
        let indexer = document.lineIndexer
        let stamp = indexer.isComplete ? Int.max : indexer.indexedBytes
        guard stamp != provisionalStamp else { return }
        provisionalStamp = stamp
        let snapshot = document.snapshot()
        guard pseudoStart, let before = try? snapshot.lineFeed(before: first.start, directScan: 0), before != .unknown
        else {
            // Only the end was open: lay that row out again when it is next needed.
            if last.endIsProvisional,
                (try? snapshot.lineFeed(atOrAfter: last.start, directScan: 0)) ?? .unknown != .unknown
            {
                cache.removeLast()
            }
            return
        }
        // The row began somewhere inside its line and columns were counted from there.
        // Lay the real line out and move the view by the column the old start falls on:
        // exactly if that is within reach, otherwise estimated (and refined in the background).
        let old = first.start
        cache.removeAll()
        guard (try? rebuild(around: old)) != nil, let row = cache.first(where: { $0.start <= old && old < $0.end || $0.isLast }),
            row.start < old
        else { return }
        maps[old] = nil
        var shift = old - row.start
        if row.isLong {
            if shift <= columnReach, let exact = try? locate(row, .byte(old)) {
                shift = exact.column
            } else {
                var map = ColumnMap(start: row.start)
                map.anchor = TextLayout.Position(byte: old, column: shift)
                maps[row.start] = map
            }
        } else {
            shift = row.column(of: old)
        }
        horizontalScroll += shift
        preferredColumn = nil
    }

    // MARK: Long lines (wrapping off)

    /// What is known about the columns of one long line.
    ///
    /// Finding the column of a byte (or the byte of a column) means walking the line,
    /// because tabs and double-width characters make the two differ. `exact` holds
    /// positions measured from the start of the line, a fixed distance apart, so a
    /// lookup only walks from the nearest one. In a line so long that even reaching the
    /// wanted place once would take too long, `anchor` is an estimated position (one
    /// column per byte from the last exact one) that lookups near it are measured from;
    /// a background job extends `exact` until it reaches the anchor and replaces it.
    private struct ColumnMap {
        var exact: [TextLayout.Position]
        var anchor: TextLayout.Position?
        /// Where the latest exact lookup ended, to continue from when scrolling sideways.
        var hint: TextLayout.Position?
        /// The last element of `exact` is where a lookup happened to end, not a regularly
        /// spaced one; the next lookup that goes a little further replaces it.
        var lastIsLoose = false

        /// Records that everything up to `position` has been measured exactly.
        mutating func extend(to position: TextLayout.Position, spacing: Int) {
            guard position.byte > exact[exact.count - 1].byte else { return }
            if lastIsLoose, exact.count >= 2, position.byte - exact[exact.count - 2].byte < spacing {
                exact[exact.count - 1] = position
            } else {
                exact.append(position)
            }
            lastIsLoose = true
        }

        init(start: Int) { exact = [TextLayout.Position(byte: start, column: 0)] }
    }

    private enum ColumnTarget {
        case byte(Int)
        case column(Int)
    }

    /// The position in a long line of a byte offset, or of the character covering a
    /// column (the end of the line's content if the line is shorter than that).
    private func locate(_ row: Row, _ wanted: ColumnTarget) throws -> TextLayout.Position {
        typealias Position = TextLayout.Position
        let end = row.start + row.contentLength
        let snapshot = document.snapshot()
        let layout = params
        var map = maps[row.start] ?? ColumnMap(start: row.start)
        defer { maps[row.start] = map }
        var target = wanted

        func isAtOrBefore(_ position: Position) -> Bool {
            switch target {
            case .byte(let byte): return position.byte <= byte
            case .column(let column): return position.column <= column
            }
        }
        /// How far the walk from `position` to the target is (a column is about a byte).
        func distance(from position: Position) -> Int {
            switch target {
            case .byte(let byte): return byte - position.byte
            case .column(let column): return column - position.column
            }
        }
        /// The nearest exact position at or before the target.
        func nearestExact() -> (index: Int, position: Position) {
            var low = 0
            var high = map.exact.count - 1
            while low < high {
                let mid = (low + high + 1) >> 1
                if isAtOrBefore(map.exact[mid]) { low = mid } else { high = mid - 1 }
            }
            var position = map.exact[low]
            if let hint = map.hint, isAtOrBefore(hint), hint.byte >= position.byte { position = hint }
            return (low, position)
        }
        /// Measures exactly from the end of the measured part up to `byte`.
        func measure(to byte: Int) throws {
            let reached = try TextLayout.advance(
                snapshot, layout, from: map.exact[map.exact.count - 1], toByte: byte, contentEnd: end,
                spacing: checkpointSpacing
            ) {
                map.exact.append($0)
                map.lastIsLoose = false
            }
            map.extend(to: reached, spacing: checkpointSpacing)
        }

        var (low, from) = nearestExact()
        var exact = true

        // Inside the measured part of the line the answer is always exact. Beyond it,
        // only if it is near enough to walk there now.
        if low == map.exact.count - 1, distance(from: from) > columnReach {
            exact = false
            var tries = 0
            var slid = false
            let near = max(columnReach, estimateReach)
            while let anchor = map.anchor, !isAtOrBefore(anchor), -distance(from: anchor) <= near, tries < 8 {
                // Just left of the estimated position.
                tries += 1
                let back: Int
                switch target {
                case .byte(let byte): back = anchor.byte - byte
                // Twice the columns covers two-byte characters; the margin saves doing
                // this again for every further step to the left.
                case .column(let column): back = (anchor.column - column) * 2 + min(4096, near / 4)
                }
                let place = try characterBoundary(
                    atOrAfter: max(anchor.byte - back - min(256, near / 8), from.byte), snapshot: snapshot)
                if place <= map.exact[map.exact.count - 1].byte {
                    // The measured part is that near: measure the rest up to the estimate,
                    // which makes it exact. A wanted column was an estimated one: correct it.
                    try measure(to: anchor.byte)
                    let correction = try settleEstimate(&map, lineStart: row.start, contentEnd: end, snapshot, layout)
                    if case .column(let column) = target { target = .column(max(column + correction, 0)) }
                    (low, from) = nearestExact()
                    exact = true
                    break
                }
                // Move the estimate back, keeping what lies between at the columns it had
                // (as measured from the new place).
                var column = max(anchor.column - (anchor.byte - place), from.column)
                // The width depends on where tab stops fall, which depends on the column
                // it starts from: measure again from the column the first pass gives.
                for _ in 0..<2 {
                    let width = try TextLayout.advance(
                        snapshot, layout, from: Position(byte: place, column: column), toByte: anchor.byte,
                        contentEnd: end
                    ).column - column
                    let better = max(anchor.column - width, from.column)
                    if better == column { break }
                    column = better
                }
                map.anchor = Position(byte: place, column: column)
                slid = true
            }
            if !exact {
                if let anchor = map.anchor, isAtOrBefore(anchor), slid || distance(from: anchor) <= near {
                    from = anchor
                } else {
                    // Far from everything known: estimate one column per byte. A wanted byte
                    // is taken as it is; a wanted column must not land inside a character.
                    var place: Int
                    switch target {
                    case .byte(let wanted):
                        place = min(max(wanted, from.byte), end)
                    case .column(let column):
                        place = min(max(from.byte + (column - from.column), from.byte), end)
                        if encoding == .utf8, place < end {
                            let low = max(place - 3, from.byte)
                            let bytes = try snapshot.bytes(in: low..<place + 1)
                            var i = bytes.count - 1
                            while i > 0, bytes[i] & 0xC0 == 0x80 { i -= 1 }
                            place = low + i
                        }
                    }
                    from = Position(byte: place, column: from.column + (place - from.byte))
                    map.anchor = from
                }
            }
        }

        var toByte = end
        var toColumn = Int.max
        switch target {
        case .byte(let byte): toByte = min(max(byte, from.byte), end)
        case .column(let column): toColumn = column
        }
        let extendsExact = exact && from.byte >= map.exact[map.exact.count - 1].byte
        let found = try TextLayout.advance(
            snapshot, layout, from: from, toByte: toByte, contentEnd: end, toColumn: toColumn,
            spacing: extendsExact ? checkpointSpacing : 0
        ) {
            map.exact.append($0)
            map.lastIsLoose = false
        }
        if exact {
            map.hint = found
            // Remember how far the line is measured, so that this place stays within reach.
            if extendsExact { map.extend(to: found, spacing: checkpointSpacing) }
            try settleEstimate(&map, lineStart: row.start, contentEnd: end, snapshot, layout)
        }
        return found
    }

    /// Once the exactly measured part of a line has reached its estimated position,
    /// drops the estimate. If the cursor is in the part that was estimated, also moves
    /// the view by what the estimate was off, so that the same text stays on screen.
    /// Returns that difference (exact minus estimated column).
    @discardableResult
    private func settleEstimate(
        _ map: inout ColumnMap, lineStart: Int, contentEnd: Int, _ snapshot: DocumentSnapshot, _ layout: LayoutParams
    ) throws -> Int {
        guard let anchor = map.anchor, map.exact[map.exact.count - 1].byte >= anchor.byte else { return 0 }
        map.anchor = nil
        var low = 0
        var high = map.exact.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if map.exact[mid].byte <= anchor.byte { low = mid } else { high = mid - 1 }
        }
        let exact = try TextLayout.advance(
            snapshot, layout, from: map.exact[low], toByte: anchor.byte, contentEnd: contentEnd)
        let correction = exact.column - anchor.column
        if correction != 0, cursor >= anchor.byte, covers(cursor), cache[find(cursor)].start == lineStart {
            horizontalScroll = max(horizontalScroll + correction, 0)
            preferredColumn = nil
        }
        return correction
    }

    /// Column of `offset` in its row.
    private func column(of offset: Int, in row: Row) throws -> Int {
        guard row.isLong else { return row.column(of: offset) }
        return try locate(row, .byte(min(max(offset, row.start), row.start + row.contentLength))).column
    }

    /// Document offset for a cursor placed at `column` of `row`.
    private func offset(atColumn column: Int, in row: Row) throws -> Int {
        guard row.isLong else { return row.offset(atColumn: column) }
        return try locate(row, .column(max(column, 0))).byte
    }

    /// Forgets column positions that an edit at `offset` made wrong.
    private func invalidateMaps(from offset: Int) {
        for (start, var map) in maps {
            if start > offset {
                // The line begins after the edit, so all its offsets moved.
                maps[start] = nil
                continue
            }
            map.exact.removeAll { $0.byte > offset }
            map.lastIsLoose = false
            if let hint = map.hint, hint.byte > offset { map.hint = nil }
            if let anchor = map.anchor, anchor.byte > offset { map.anchor = nil }
            maps[start] = map
        }
    }

    /// Background work that measures a very long line from where its exact column
    /// positions end, towards a place that is only estimated so far.
    public struct ColumnJob: Sendable {
        let snapshot: DocumentSnapshot
        let params: LayoutParams
        let version: Int
        let lineStart: Int
        let from: TextLayout.Position
        let toByte: Int
        let contentEnd: Int
        let spacing: Int

        public func run() throws -> ColumnResult {
            var marks: [TextLayout.Position] = []
            let reached = try TextLayout.advance(
                snapshot, params, from: from, toByte: toByte, contentEnd: contentEnd, spacing: spacing
            ) { marks.append($0) }
            return ColumnResult(
                version: version, params: params, lineStart: lineStart, contentEnd: contentEnd, from: from,
                marks: marks, reached: reached)
        }
    }

    public struct ColumnResult: Sendable {
        let version: Int
        let params: LayoutParams
        let lineStart: Int
        let contentEnd: Int
        let from: TextLayout.Position
        let marks: [TextLayout.Position]
        let reached: TextLayout.Position
    }

    /// Next piece of column measuring, or nil when no line in view has estimated columns.
    public func columnJob() -> ColumnJob? {
        sync()
        guard mode == .text, wrap == .none else { return nil }
        for row in cache where row.isLong {
            guard let map = maps[row.start], let anchor = map.anchor else { continue }
            let from = map.exact[map.exact.count - 1]
            guard from.byte < anchor.byte else { continue }
            return ColumnJob(
                snapshot: document.snapshot(), params: params, version: document.version, lineStart: row.start,
                from: from, toByte: min(from.byte + columnJobSlice, anchor.byte),
                contentEnd: row.start + row.contentLength, spacing: checkpointSpacing)
        }
        return nil
    }

    /// Takes over measured columns. Returns true if the view changed and should be redrawn.
    @discardableResult
    public func apply(_ result: ColumnResult) -> Bool {
        sync()
        guard result.version == document.version, result.params == params, var map = maps[result.lineStart],
            map.exact[map.exact.count - 1] == result.from
        else { return false }
        if !result.marks.isEmpty {
            map.exact.append(contentsOf: result.marks)
            map.lastIsLoose = false
        }
        map.extend(to: result.reached, spacing: checkpointSpacing)
        let hadEstimate = map.anchor != nil
        _ = try? settleEstimate(
            &map, lineStart: result.lineStart, contentEnd: result.contentEnd, document.snapshot(), params)
        maps[result.lineStart] = map
        return hadEstimate && map.anchor == nil
    }

    /// State of the long-line column maps (diagnostics for tests).
    var columnMapSummary: String {
        maps.sorted { $0.key < $1.key }.map { start, map in
            "line@\(start): \(map.exact.count) exact up to \(map.exact[map.exact.count - 1])"
                + (map.anchor.map { " estimate \($0)" } ?? "") + (map.hint.map { " hint \($0)" } ?? "")
        }.joined(separator: "; ")
    }

    // MARK: Row cache continued

    private func covers(_ offset: Int) -> Bool {
        guard let first = cache.first, let last = cache.last else { return false }
        return offset >= first.start && (offset < last.end || last.isLast)
    }

    /// Index of the last cached row that starts at or before `offset`.
    private func find(_ offset: Int) -> Int {
        var low = 0
        var high = cache.count - 1
        while low < high {
            let mid = (low + high + 1) >> 1
            if cache[mid].start <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private func extendForward(_ n: Int) throws {
        guard let last = cache.last, !last.isLast else { return }
        cache.append(contentsOf: try TextLayout.rows(
            document.snapshot(), params, from: last.end, startsLine: last.endsWithNewline, maxRows: max(n, 1)))
    }

    /// Prepends the rows of the previous line. Returns how many rows were added.
    @discardableResult
    private func extendBackward() throws -> Int {
        guard let first = cache.first, first.start > 0 else { return 0 }
        let rows = try TextLayout.rowsBefore(
            document.snapshot(), params, rowStart: first.start, startsLine: first.startsLine)
        cache.insert(contentsOf: rows, at: 0)
        return rows.count
    }

    private func rebuild(around offset: Int) throws {
        let snapshot = document.snapshot()
        let (from, startsLine) = try TextLayout.start(snapshot, params, before: offset)
        cache = try TextLayout.rows(
            snapshot, params, from: from, startsLine: startsLine, maxRows: height * 2, mustCover: offset)
    }

    /// Index of the row holding `offset`, laying out whatever is needed to get there.
    private func rowIndex(for offset: Int) throws -> Int {
        if !covers(offset) {
            let near = 64 << 10
            if let last = cache.last, offset >= last.end, offset - last.end < near {
                while !covers(offset) { try extendForward(64) }
            } else if let first = cache.first, offset < first.start, first.start - offset < near {
                while !covers(offset) { try extendBackward() }
            } else {
                try rebuild(around: offset)
            }
        }
        return find(offset)
    }

    /// `index` moved by `delta` rows, extending the cache as needed and clamping at the document ends.
    private func rowIndex(_ index: Int, offsetBy delta: Int) throws -> Int {
        var target = index + delta
        while target < 0 {
            let added = try extendBackward()
            if added == 0 { break }
            target += added
        }
        target = max(target, 0)
        while target >= cache.count, let last = cache.last, !last.isLast {
            try extendForward(max(target - cache.count + 1, 64))
        }
        return min(target, cache.count - 1)
    }

    /// Drops cached rows that an edit at `offset` may have changed. Rows of earlier
    /// lines are untouched by the edit, and so are this line's rows further up than
    /// two above the edited one: an edit can pull text back onto the row before it
    /// (a shortened word that now fits there), but where that row starts was decided
    /// by text before the edit. Not going back to the start of the line keeps typing
    /// in a line of many megabytes as cheap as anywhere else.
    private func invalidateCache(from offset: Int) {
        guard let first = cache.first else { return }
        if offset < first.start {
            cache.removeAll()
            return
        }
        var i = find(offset)
        var steps = 0
        while i > 0, !cache[i].startsLine, steps < 2 {
            i -= 1
            steps += 1
        }
        // At the top of the cache there is no proof that the row starts are unaffected.
        if i == 0, !cache[0].startsLine, cache[0].start > 0 {
            cache.removeAll()
            return
        }
        cache.removeSubrange(i...)
    }

    private func trimCache() {
        let margin = height * max(bufferScreens, 1) * 2
        guard cache.count > margin * 2 + height + 256, covers(topOffset) else { return }
        let top = find(topOffset)
        let keepEnd = top + height + margin
        if keepEnd < cache.count { cache.removeSubrange(keepEnd...) }
        if top > margin { cache.removeSubrange(0..<top - margin) }
        if maps.count > 64 {
            let kept = Set(cache.lazy.filter { $0.isLong }.map { $0.start })
            maps = maps.filter { kept.contains($0.key) }
        }
    }

    private func didEdit(at offset: Int) {
        invalidateCache(from: offset)
        invalidateMaps(from: offset)
        cacheVersion = document.version
        match = nil
        preferredColumn = nil
        hexLowNibble = false
    }

    // MARK: Background prefetch

    /// Layout work to run off the main thread so rows around the visible part
    /// are ready before the user scrolls to them.
    public struct PrefetchJob: Sendable {
        let snapshot: DocumentSnapshot
        let params: LayoutParams
        let version: Int
        let forward: (offset: Int, startsLine: Bool)?
        let backward: (offset: Int, startsLine: Bool)?
        let rows: Int

        public func run() throws -> PrefetchResult {
            var result = PrefetchResult(version: version, params: params)
            if let forward {
                result.forwardFrom = forward.offset
                result.forward = try TextLayout.rows(
                    snapshot, params, from: forward.offset, startsLine: forward.startsLine, maxRows: rows)
            }
            if let backward {
                result.backwardBefore = backward.offset
                var start = backward.offset
                var startsLine = backward.startsLine
                while result.backward.count < rows, start > 0 {
                    let more = try TextLayout.rowsBefore(snapshot, params, rowStart: start, startsLine: startsLine)
                    guard let first = more.first else { break }
                    result.backward.insert(contentsOf: more, at: 0)
                    start = first.start
                    startsLine = first.startsLine
                }
            }
            return result
        }
    }

    public struct PrefetchResult: Sendable {
        let version: Int
        let params: LayoutParams
        var forwardFrom: Int?
        var forward: [Row] = []
        var backwardBefore: Int?
        var backward: [Row] = []
    }

    /// Next piece of look-ahead layout, or nil when the buffer around the view is full.
    public func prefetchJob() -> PrefetchJob? {
        sync()
        guard mode == .text, covers(topOffset), let first = cache.first, let last = cache.last else { return nil }
        let top = find(topOffset)
        let margin = height * max(bufferScreens, 0)
        let forward = cache.count - (top + height) < margin && !last.isLast
            ? (offset: last.end, startsLine: last.endsWithNewline) : nil
        let backward = top < margin && first.start > 0
            ? (offset: first.start, startsLine: first.startsLine) : nil
        guard forward != nil || backward != nil else { return nil }
        return PrefetchJob(
            snapshot: document.snapshot(), params: params, version: document.version,
            forward: forward, backward: backward, rows: max(margin, height))
    }

    /// Adds prefetched rows; silently ignored if the document or layout changed meanwhile.
    public func apply(_ result: PrefetchResult) {
        sync()
        guard result.version == document.version, result.params == params, !cache.isEmpty else { return }
        if let from = result.forwardFrom, let last = cache.last, from == last.end, !last.isLast {
            cache.append(contentsOf: result.forward)
        }
        if let before = result.backwardBefore, before == cache[0].start {
            cache.insert(contentsOf: result.backward, at: 0)
        }
        trimCache()
    }

    /// Rows currently laid out (diagnostics).
    public var bufferedRowCount: Int { cache.count }

    // MARK: Mode and view

    public func setMode(_ newMode: Mode) throws {
        guard newMode != mode else { return }
        mode = newMode
        hexLowNibble = false
        preferredColumn = nil
        horizontalScroll = 0
        cache.removeAll()
        maps.removeAll()
        topOffset = cursor
        try reveal(center: true)
    }

    public var selection: Range<Int>? {
        guard let anchor, anchor != cursor else { return nil }
        return min(anchor, cursor)..<max(anchor, cursor)
    }

    /// Makes sure the cursor is on screen, scrolling as little as possible
    /// (or centring it when `center` is set and it was out of view).
    public func reveal(center: Bool = false) throws {
        sync()
        if mode == .hex {
            let b = hexBytesPerRow
            let cursorRow = cursor / b
            var topRow = topOffset / b
            if cursorRow < topRow || cursorRow >= topRow + height {
                if center {
                    topRow = max(cursorRow - height / 2, 0)
                } else {
                    topRow = cursorRow < topRow ? cursorRow : cursorRow - height + 1
                }
            }
            topOffset = topRow * b
            return
        }

        var cursorIndex = try rowIndex(for: cursor)
        var topIndex: Int
        if covers(topOffset) {
            topIndex = find(topOffset)
            if cursorIndex < topIndex || cursorIndex >= topIndex + height {
                if center {
                    topIndex = try rowIndex(cursorIndex, offsetBy: -(height / 2))
                } else {
                    topIndex = cursorIndex < topIndex ? cursorIndex : cursorIndex - height + 1
                }
            }
        } else {
            topIndex = try rowIndex(cursorIndex, offsetBy: -(height / 2))
        }
        topOffset = cache[topIndex].start
        cursorIndex = find(cursor)

        try revealColumn(of: cache[cursorIndex], center: center)
        trimCache()
    }

    /// Scrolls sideways, as little as possible, so that the cursor's column is in view.
    /// (With `center`, a cursor that was out of view ends up mid-screen, with text on both sides.)
    private func revealColumn(of row: Row, center: Bool = false) throws {
        let visible = textWidth
        for _ in 0..<4 {
            let column = try column(of: cursor, in: row)
            if column < horizontalScroll {
                horizontalScroll = max(column - (center ? visible / 2 : 8), 0)
            } else if column >= horizontalScroll + visible {
                horizontalScroll = column - (center ? visible / 2 : visible - 1)
            } else if !row.isLong {
                return
            }
            guard row.isLong else { return }
            // In a line whose columns are estimated, looking up the left edge can adjust
            // the estimate and with it the cursor's column: settle that here, so that
            // drawing finds the cursor where this leaves it.
            let before = horizontalScroll
            _ = try locate(row, .column(horizontalScroll))
            let settled = try self.column(of: cursor, in: row)
            if horizontalScroll == before, settled >= horizontalScroll, settled < horizontalScroll + visible { return }
        }
    }

    public func scroll(rows delta: Int) throws {
        sync()
        if mode == .hex {
            let b = hexBytesPerRow
            let lastRow = document.count / b
            topOffset = min(max(topOffset / b + delta, 0), lastRow) * b
            return
        }
        let index = try rowIndex(for: topOffset)
        topOffset = cache[try rowIndex(index, offsetBy: delta)].start
        trimCache()
    }

    public func scroll(columns delta: Int) {
        horizontalScroll = max(horizontalScroll + delta, 0)
    }

    /// Jumps the view to a position given as a fraction of the document (scroll bar).
    public func scroll(toFraction fraction: Double) throws {
        sync()
        let offset = min(Int(Double(document.count) * min(max(fraction, 0), 1)), document.count)
        if mode == .hex {
            topOffset = offset / hexBytesPerRow * hexBytesPerRow
        } else {
            topOffset = cache[try rowIndex(for: offset)].start
        }
    }

    /// Position of the view in the document, 0...1.
    public var scrollFraction: Double {
        document.count == 0 ? 0 : Double(topOffset) / Double(document.count)
    }

    // MARK: Cursor movement

    private func previousBoundary(_ offset: Int) throws -> Int {
        guard offset > 0 else { return 0 }
        let low = max(0, offset - 8)
        let bytes = try document.bytes(in: low..<offset)
        var i = bytes.count - 1
        if encoding == .utf8 {
            while i > 0, bytes[i] & 0xC0 == 0x80, bytes.count - i < 4 { i -= 1 }
        }
        if bytes[i] == 0x0A, i > 0, bytes[i - 1] == 0x0D { i -= 1 }
        return low + i
    }

    private func nextBoundary(_ offset: Int) throws -> Int {
        let count = document.count
        guard offset < count else { return count }
        let bytes = try document.bytes(in: offset..<min(offset + 8, count))
        if bytes[0] == 0x0D, bytes.count > 1, bytes[1] == 0x0A { return offset + 2 }
        return offset + encoding.decode(bytes, at: 0).length
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        byte >= 0x80 || byte == 0x5F || (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte)
            || (0x61...0x7A).contains(byte)
    }

    private func wordBoundary(from offset: Int, forward: Bool) throws -> Int {
        let count = document.count
        let span = 4096
        if forward {
            let bytes = try document.bytes(in: offset..<min(offset + span, count))
            var i = 0
            while i < bytes.count, Editor.isWordByte(bytes[i]) { i += 1 }
            while i < bytes.count, !Editor.isWordByte(bytes[i]) { i += 1 }
            return offset + i
        }
        let low = max(0, offset - span)
        let bytes = try document.bytes(in: low..<offset)
        var i = bytes.count
        while i > 0, !Editor.isWordByte(bytes[i - 1]) { i -= 1 }
        while i > 0, Editor.isWordByte(bytes[i - 1]) { i -= 1 }
        return low + i
    }

    public func move(_ movement: Movement, extend: Bool = false) throws {
        sync()
        typingRun = nil
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        match = nil
        hexLowNibble = false
        let count = document.count
        var scrolled = 0

        if mode == .hex {
            let b = hexBytesPerRow
            switch movement {
            case .left: cursor = max(cursor - 1, 0)
            case .right: cursor = min(cursor + 1, count)
            case .up: if cursor >= b { cursor -= b }
            case .down: cursor = min(cursor + b, count)
            case .lineStart: cursor = cursor / b * b
            case .lineEnd: cursor = min(cursor / b * b + b - 1, count)
            case .pageUp:
                cursor = max(cursor - b * height, cursor % b)
                scrolled = -height
            case .pageDown:
                cursor = min(cursor + b * height, count)
                scrolled = height
            case .documentStart: cursor = 0
            case .documentEnd: cursor = count
            case .wordLeft: cursor = max(cursor - 8, 0)
            case .wordRight: cursor = min(cursor + 8, count)
            }
        } else {
            switch movement {
            case .left:
                cursor = try previousBoundary(cursor)
                preferredColumn = nil
            case .right:
                cursor = try nextBoundary(cursor)
                preferredColumn = nil
            case .up, .down, .pageUp, .pageDown:
                let delta: Int
                switch movement {
                case .up: delta = -1
                case .down: delta = 1
                case .pageUp: delta = -height
                default: delta = height
                }
                let index = try rowIndex(for: cursor)
                let column = try preferredColumn ?? column(of: cursor, in: cache[index])
                // Extending backwards shifts indexes, so look the row up again afterwards.
                let target = try rowIndex(index, offsetBy: delta)
                cursor = try offset(atColumn: column, in: cache[target])
                preferredColumn = column
                if movement == .pageUp || movement == .pageDown { scrolled = delta }
            case .lineStart:
                cursor = cache[try rowIndex(for: cursor)].start
                preferredColumn = nil
            case .lineEnd:
                cursor = cache[try rowIndex(for: cursor)].cursorEnd
                preferredColumn = nil
            case .documentStart:
                cursor = 0
                preferredColumn = nil
            case .documentEnd:
                cursor = count
                preferredColumn = nil
            case .wordLeft:
                cursor = try wordBoundary(from: cursor, forward: false)
                preferredColumn = nil
            case .wordRight:
                cursor = try wordBoundary(from: cursor, forward: true)
                preferredColumn = nil
            }
        }
        if scrolled != 0 { try scroll(rows: scrolled) }
        try reveal()
    }

    /// Places the cursor at a frame position (mouse click).
    public func click(column: Int, row: Int, extend: Bool = false) throws {
        sync()
        typingRun = nil
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        match = nil
        hexLowNibble = false
        preferredColumn = nil
        let row = min(max(row, 0), height - 1)
        if mode == .hex {
            let b = hexBytesPerRow
            let rowStart = topOffset / b * b + row * b
            var i = 0
            if column >= asciiStart {
                hexPane = .ascii
                i = min(column - asciiStart, b - 1)
            } else {
                hexPane = .hex
                while i + 1 < b, hexColumn(i + 1) <= column { i += 1 }
            }
            cursor = min(rowStart + i, document.count)
            return
        }
        let top = try rowIndex(for: topOffset)
        let index = try rowIndex(top, offsetBy: row)
        cursor = try offset(atColumn: max(column - gutterWidth + horizontalScroll, 0), in: cache[index])
    }

    public func clearSelection() {
        anchor = nil
        match = nil
    }

    public func selectAll() {
        sync()
        typingRun = nil
        anchor = 0
        cursor = document.count
    }

    public func goTo(offset: Int) throws {
        sync()
        typingRun = nil
        cursor = min(max(offset, 0), document.count)
        anchor = nil
        match = nil
        preferredColumn = nil
        hexLowNibble = false
        try reveal(center: true)
    }

    /// Jumps to a 1-based line number. False if that line is not known (yet).
    public func goTo(line: Int) throws -> Bool {
        guard let offset = try document.offset(ofLine: line - 1) else { return false }
        try goTo(offset: offset)
        return true
    }

    /// Jumps to a position given as a fraction of the document's size (0...1), measured
    /// in bytes, landing on the start of a line (of a row in hex view).
    public func goTo(fraction: Double) throws {
        let count = document.count
        let target = min(Int(Double(count) * min(max(fraction, 0), 1)), count)
        if mode == .hex {
            try goTo(offset: target / hexBytesPerRow * hexBytesPerRow)
        } else if target >= count {
            try goTo(offset: count)
        } else {
            try goTo(offset: try lineStart(near: target, snapshot: document.snapshot()))
        }
    }

    /// Start of the line containing `target`; in a line too long to search back through
    /// (a file without line feeds), `target` itself, moved onto a character boundary.
    private func lineStart(near target: Int, snapshot: DocumentSnapshot) throws -> Int {
        let found = try TextLayout.anchor(snapshot, before: target)
        return found.startsLine ? found.offset : try characterBoundary(atOrAfter: target, snapshot: snapshot)
    }

    private func characterBoundary(atOrAfter offset: Int, snapshot: DocumentSnapshot) throws -> Int {
        guard encoding == .utf8 else { return offset }
        var aligned = offset
        for byte in try snapshot.bytes(in: offset..<min(offset + 4, snapshot.count)) {
            if byte & 0xC0 == 0x80 { aligned += 1 } else { break }
        }
        return aligned
    }

    /// Moves the cursor by a fraction of the document's size (0.01 = 1%), measured in
    /// bytes so that it costs the same in any file, and lands on the start of a line
    /// (of a row in hex view). With `extend` the selection grows to the new position.
    public func jump(byFraction fraction: Double, extend: Bool = false) throws {
        sync()
        typingRun = nil
        if extend {
            if anchor == nil { anchor = cursor }
        } else {
            anchor = nil
        }
        match = nil
        preferredColumn = nil
        hexLowNibble = false
        let count = document.count
        let forward = fraction > 0
        let step = max(Int(Double(count) * abs(fraction)), 1)
        let target = forward ? cursor + min(step, count - cursor) : max(cursor - step, 0)

        if mode == .hex {
            let b = hexBytesPerRow
            var landed = target / b * b
            if forward, landed <= cursor { landed = min(landed + b, count) }
            cursor = landed
        } else if target >= count {
            cursor = count
        } else {
            let snapshot = document.snapshot()
            var landed = try lineStart(near: target, snapshot: snapshot)
            if forward, landed <= cursor {
                // The step is shorter than this line: go on to the start of the next one,
                // or just move by the step if no line ends within reach.
                let limit = min(target + TextLayout.backScanLimit, count)
                landed = try snapshot.firstRange(of: [0x0A], in: target..<limit)?.upperBound
                    ?? characterBoundary(atOrAfter: target, snapshot: snapshot)
            }
            cursor = landed
        }
        try reveal(center: true)
    }

    // MARK: Editing

    public func insert(text: String) throws {
        sync()
        if mode == .hex, hexPane == .hex {
            for scalar in text.unicodeScalars {
                guard let digit = Editor.hexValue(scalar) else {
                    notice = "Only hex digits can be typed here (Tab switches to the text column)"
                    return
                }
                try typeHexDigit(digit)
            }
            return
        }
        try insertBytes(encoding.encode(text), characters: text.unicodeScalars.count, typed: true)
    }

    /// Inserts raw bytes (paste).
    public func insert(bytes: [UInt8]) throws {
        sync()
        try insertBytes(bytes, characters: bytes.count, typed: false)
    }

    private func insertBytes(_ bytes: [UInt8], characters: Int, typed: Bool) throws {
        guard !bytes.isEmpty else { return }
        let count = document.count
        var range = cursor..<cursor
        let selected = selection
        if let selected {
            if mode == .hex, overwrite, selected.count != bytes.count {
                notice = "Overwrite mode cannot change the length (Insert key switches mode)"
                return
            }
            range = selected
        } else if overwrite, mode == .hex {
            range = cursor..<min(cursor + bytes.count, count)
        } else if overwrite, bytes != [0x0A] {
            var end = cursor
            for _ in 0..<characters {
                guard end < count else { break }
                let next = try document.bytes(in: end..<end + 1)[0]
                if next == 0x0A || next == 0x0D { break }
                end = try nextBoundary(end)
            }
            range = cursor..<end
        }
        var coalesce = false
        if typed, selected == nil, let run = typingRun, run.kind == .insert, run.at == cursor,
            run.version == document.version, bytes != [0x0A]
        {
            coalesce = true
        }
        document.replace(range, with: bytes, coalesce: coalesce)
        didEdit(at: range.lowerBound)
        cursor = range.lowerBound + bytes.count
        anchor = nil
        typingRun = typed ? (.insert, cursor, document.version) : nil
        try reveal()
    }

    private static func hexValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar.value {
        case 0x30...0x39: return UInt8(scalar.value - 0x30)
        case 0x41...0x46: return UInt8(scalar.value - 0x41 + 10)
        case 0x61...0x66: return UInt8(scalar.value - 0x61 + 10)
        default: return nil
        }
    }

    private func typeHexDigit(_ digit: UInt8) throws {
        if let selected = selection {
            cursor = selected.lowerBound
            anchor = nil
            hexLowNibble = false
        }
        if !hexLowNibble {
            if overwrite, cursor < document.count {
                let old = try document.bytes(in: cursor..<cursor + 1)[0]
                document.replace(cursor..<cursor + 1, with: [digit << 4 | old & 0x0F])
            } else {
                document.replace(cursor..<cursor, with: [digit << 4])
            }
            didEdit(at: cursor)
            hexLowNibble = true
        } else {
            let old = try document.bytes(in: cursor..<cursor + 1)[0]
            document.replace(cursor..<cursor + 1, with: [old & 0xF0 | digit], coalesce: true)
            didEdit(at: cursor)
            cursor += 1
        }
        typingRun = nil
        try reveal()
    }

    private func delete(_ range: Range<Int>, kind: TypingKind?) throws {
        var coalesce = false
        if let kind, let run = typingRun, run.kind == kind, run.at == cursor, run.version == document.version {
            coalesce = true
        }
        document.replace(range, with: [], coalesce: coalesce)
        didEdit(at: range.lowerBound)
        cursor = range.lowerBound
        anchor = nil
        typingRun = kind.map { ($0, cursor, document.version) }
        try reveal()
    }

    private func refuseLengthChange() -> Bool {
        if mode == .hex, overwrite {
            notice = "Overwrite mode cannot change the length (Insert key switches mode)"
            return true
        }
        return false
    }

    public func deleteBackward() throws {
        sync()
        if let selected = selection {
            if refuseLengthChange() { return }
            try delete(selected, kind: nil)
        } else if mode == .hex, overwrite {
            try move(.left)
        } else if cursor > 0 {
            let previous = mode == .text ? try previousBoundary(cursor) : cursor - 1
            try delete(previous..<cursor, kind: .backspace)
        }
    }

    public func deleteForward() throws {
        sync()
        if let selected = selection {
            if refuseLengthChange() { return }
            try delete(selected, kind: nil)
        } else if refuseLengthChange() {
            return
        } else if cursor < document.count {
            let next = mode == .text ? try nextBoundary(cursor) : cursor + 1
            try delete(cursor..<next, kind: .delete)
        }
    }

    @discardableResult
    public func undo() throws -> Bool {
        sync()
        typingRun = nil
        guard let result = document.undo() else { return false }
        didEdit(at: result.lowestOffset)
        cursor = min(result.affected.upperBound, document.count)
        anchor = nil
        try reveal(center: true)
        return true
    }

    @discardableResult
    public func redo() throws -> Bool {
        sync()
        typingRun = nil
        guard let result = document.redo() else { return false }
        didEdit(at: result.lowestOffset)
        cursor = min(result.affected.upperBound, document.count)
        anchor = nil
        try reveal(center: true)
        return true
    }

    // MARK: Clipboard

    /// Copies the selection into `clipboard` and returns it.
    @discardableResult
    public func copy() throws -> [UInt8]? {
        sync()
        guard let selected = selection else { return nil }
        guard selected.count <= Editor.clipboardLimit else {
            notice = "Selection is too large to copy (\(selected.count) bytes)"
            return nil
        }
        clipboard = try document.bytes(in: selected)
        return clipboard
    }

    public func cut() throws {
        guard try copy() != nil else { return }
        try deleteBackward()
    }

    public func paste() throws {
        try insert(bytes: clipboard)
    }

    // MARK: Search and replace

    /// Bytes to search for: hex digits in the hex column of the hex view, otherwise the text in the current encoding.
    public func pattern(from input: String) -> [UInt8]? {
        if mode == .hex, hexPane == .hex {
            let digits = input.unicodeScalars.filter { $0 != " " }.map(Editor.hexValue)
            if !digits.isEmpty, digits.count % 2 == 0, !digits.contains(where: { $0 == nil }) {
                return stride(from: 0, to: digits.count, by: 2).map { digits[$0]! << 4 | digits[$0 + 1]! }
            }
        }
        let bytes = encoding.encode(input)
        return bytes.isEmpty ? nil : bytes
    }

    /// A search that can run on any thread. Wraps around the ends of the document.
    public struct SearchJob: Sendable {
        let snapshot: DocumentSnapshot
        public let pattern: [UInt8]
        let origin: Int
        let backward: Bool
        let wraps: Bool
        public let version: Int

        public func run(isCancelled: () -> Bool = { false }) throws -> Range<Int>? {
            let count = snapshot.count
            let overlap = pattern.count - 1
            if backward {
                if let found = try snapshot.lastRange(of: pattern, in: 0..<min(count, origin + overlap), isCancelled: isCancelled) {
                    return found
                }
                if isCancelled() || !wraps { return nil }
                return try snapshot.lastRange(of: pattern, in: min(origin, count)..<count, isCancelled: isCancelled)
            }
            if let found = try snapshot.firstRange(of: pattern, in: min(origin, count)..<count, isCancelled: isCancelled) {
                return found
            }
            if isCancelled() || !wraps { return nil }
            return try snapshot.firstRange(of: pattern, in: 0..<min(count, origin + overlap), isCancelled: isCancelled)
        }
    }

    /// Search from the cursor. With `wraps` it continues from the other end of the document.
    public func searchJob(pattern: [UInt8], backward: Bool = false, wraps: Bool = true) -> SearchJob {
        sync()
        let origin: Int
        if backward {
            origin = selection?.lowerBound ?? cursor
        } else if let selected = selection, selected == match {
            origin = selected.lowerBound + 1
        } else {
            origin = selection?.lowerBound ?? cursor
        }
        return SearchJob(
            snapshot: document.snapshot(), pattern: pattern, origin: origin, backward: backward, wraps: wraps,
            version: document.version)
    }

    /// Selects and highlights a search hit. False if the document changed since the search started.
    @discardableResult
    public func show(match found: Range<Int>, version: Int) throws -> Bool {
        sync()
        guard version == document.version, found.upperBound <= document.count else { return false }
        typingRun = nil
        anchor = found.lowerBound
        cursor = found.upperBound
        match = found
        hexLowNibble = false
        preferredColumn = nil
        try reveal(center: true)
        return true
    }

    /// Convenience for small documents and tests: searches on the calling thread.
    @discardableResult
    public func find(_ pattern: [UInt8], backward: Bool = false) throws -> Bool {
        let job = searchJob(pattern: pattern, backward: backward)
        guard let found = try job.run() else { return false }
        return try show(match: found, version: job.version)
    }

    /// Collects every (non-overlapping) occurrence; for "replace all".
    public struct FindAllJob: Sendable {
        let snapshot: DocumentSnapshot
        public let pattern: [UInt8]
        public let version: Int

        public func run(limit: Int = 20_000_000, isCancelled: () -> Bool = { false }) throws -> [Range<Int>] {
            try snapshot.ranges(of: pattern, limit: limit, isCancelled: isCancelled)
        }
    }

    public func findAllJob(pattern: [UInt8]) -> FindAllJob {
        FindAllJob(snapshot: document.snapshot(), pattern: pattern, version: document.version)
    }

    /// Replaces the current selection (normally the search hit) and leaves the cursor after it.
    public func replaceSelection(with bytes: [UInt8]) throws {
        sync()
        guard let selected = selection else { return }
        if mode == .hex, overwrite, selected.count != bytes.count {
            notice = "Overwrite mode cannot change the length (Insert key switches mode)"
            return
        }
        document.replace(selected, with: bytes)
        didEdit(at: selected.lowerBound)
        cursor = selected.lowerBound + bytes.count
        anchor = nil
        typingRun = nil
        try reveal()
    }

    /// Replaces all `matches` in one undo step. False if the document changed since they were found.
    @discardableResult
    public func replaceAll(_ matches: [Range<Int>], with bytes: [UInt8], version: Int) throws -> Bool {
        sync()
        guard version == document.version, let first = matches.first else { return false }
        document.replace(ranges: matches, with: bytes)
        didEdit(at: first.lowerBound)
        cursor = first.lowerBound + bytes.count
        anchor = nil
        typingRun = nil
        try reveal(center: true)
        return true
    }

    // MARK: Status

    public struct Status: Sendable {
        public var offset: Int
        public var count: Int
        /// 1-based line of the cursor; nil while the line index has not reached it.
        public var line: Int?
        /// 1-based byte column within the line; nil when the line is unknown.
        public var column: Int?
        /// Total number of lines; nil until the index is complete.
        public var lineCount: Int?
        /// How much of the document the line index covers, 0...1.
        public var indexedFraction: Double
        public var selectionLength: Int
    }

    public func status() throws -> Status {
        sync()
        let summary = try document.lineSummary()
        knownLineCount = summary.lineCount
        var status = Status(
            offset: cursor, count: document.count, line: nil, column: nil,
            lineCount: summary.isComplete ? summary.lineCount : nil,
            indexedFraction: document.count == 0 ? 1 : Double(summary.coveredBytes) / Double(document.count),
            selectionLength: selection?.count ?? 0)
        if summary.isComplete {
            status.indexedFraction = 1
        } else {
            // Progress of the background pass over the file itself; the summary only
            // counts whole pieces, which for an unedited file is all or nothing.
            let indexer = document.lineIndexer
            if indexer.totalBytes > 0, !indexer.isComplete {
                status.indexedFraction = Double(indexer.indexedBytes) / Double(indexer.totalBytes)
            }
        }
        if let line = try document.line(at: cursor) {
            status.line = line + 1
            if let start = try document.offset(ofLine: line) { status.column = cursor - start + 1 }
        }
        return status
    }

    // MARK: Rendering

    public func render() throws -> Frame {
        sync()
        var frame = Frame(
            columns: width, rows: height, cells: Array(repeating: .blank, count: width * height), cursor: nil)
        switch mode {
        case .text:
            // Looking up columns can replace an estimate in a very long line by the exact
            // value, which moves the view sideways; then draw again from the new place.
            for attempt in 0..<4 {
                let before = horizontalScroll
                try renderText(&frame)
                if horizontalScroll == before || attempt == 3 { break }
                if covers(cursor), covers(topOffset) {
                    let index = find(cursor)
                    let top = find(topOffset)
                    if index >= top, index < top + height { try revealColumn(of: cache[index]) }
                }
                frame.cells = Array(repeating: .blank, count: width * height)
                frame.cursor = nil
            }
        case .hex: try renderHex(&frame)
        }
        return frame
    }

    private func put(_ cell: Cell, _ column: Int, _ row: Int, _ frame: inout Frame) {
        guard column >= 0, column < frame.columns, row >= 0, row < frame.rows else { return }
        frame[column, row] = cell
    }

    private func renderText(_ frame: inout Frame) throws {
        let gutter = gutterWidth
        let visible = textWidth
        if wrap != .none, wrapColumn == nil { horizontalScroll = 0 }
        let scroll = horizontalScroll
        let top = try rowIndex(for: topOffset)
        topOffset = cache[top].start
        // Only what is shown; rows beyond the screen are prepared by the background prefetch.
        while top + height > cache.count, let last = cache.last, !last.isLast {
            try extendForward(top + height - cache.count)
        }
        let selected = selection
        var lineNumber: Int?
        var lineLookedUp = false

        for r in 0..<height {
            let index = top + r
            guard index < cache.count else {
                put(Cell("~", [.gutter, .dim]), 0, r, &frame)
                continue
            }
            let row = cache[index]
            for c in 0..<gutter { put(Cell(" ", .gutter), c, r, &frame) }
            if row.startsLine {
                if !lineLookedUp {
                    lineNumber = try document.line(at: row.start)
                    lineLookedUp = true
                } else if let n = lineNumber {
                    lineNumber = n + 1
                }
                if let n = lineNumber {
                    var c = gutter - 2
                    for digit in String(n + 1).unicodeScalars.reversed() {
                        guard c >= 0 else { break }
                        put(Cell(digit, .gutter), c, r, &frame)
                        c -= 1
                    }
                }
            }
            // A long line only has the cells of the visible columns (plus one, to see
            // whether a double-width character is cut by the right edge).
            var cells = row.cells
            var first = scroll
            var window: TextLayout.Window?
            if row.isLong {
                let contentEnd = row.start + Int(row.contentLength)
                let from = try locate(row, .column(scroll))
                let laidOut = try TextLayout.window(
                    document.snapshot(), params, from: from, contentEnd: contentEnd, columns: scroll..<scroll + visible + 1)
                cells = laidOut.cells
                first = 0
                window = laidOut
                // Shorter than the left edge: nothing of it, not even its line end, is in view.
                if from.byte >= contentEnd, from.column < scroll { window?.reachedEnd = false }
            }
            for c in 0..<visible {
                let i = c + first
                guard i < cells.count else { break }
                var cell = cells[i]
                // A double-width character cut in half by the edge shows as a blank.
                if cell.isContinuation, c == 0 { cell = .blank }
                if !cell.isContinuation, c == visible - 1, i + 1 < cells.count, cells[i + 1].isContinuation {
                    cell = .blank
                }
                let offset = window.map { $0.offsets[i] } ?? row.start + Int(row.offsets[i])
                if let selected, selected.contains(offset) { cell.style.insert(.selected) }
                if let match, match.contains(offset) { cell.style.insert(.match) }
                put(cell, gutter + c, r, &frame)
            }
            if row.endsWithNewline, let selected, selected.contains(row.start + Int(row.contentLength)),
                window?.reachedEnd ?? true
            {
                let c = cells.count - first
                if c >= 0, c < visible { put(Cell(" ", .selected), gutter + c, r, &frame) }
            }
        }

        if covers(cursor) {
            let index = find(cursor)
            if index >= top, index < top + height {
                let column = try column(of: cursor, in: cache[index]) - scroll
                if column >= 0, column <= visible {
                    frame.cursor = (min(gutter + column, width - 1), index - top)
                }
            }
        }
    }

    private static let hexDigits = Array("0123456789ABCDEF".unicodeScalars)

    private func renderHex(_ frame: inout Frame) throws {
        let b = hexBytesPerRow
        let count = document.count
        topOffset = topOffset / b * b
        let bytes = try document.bytes(in: min(topOffset, count)..<min(count, topOffset + b * height))
        let selected = selection
        let ascii = asciiStart

        for r in 0..<height {
            let rowStart = topOffset + r * b
            guard rowStart <= count else {
                put(Cell("~", [.gutter, .dim]), 0, r, &frame)
                continue
            }
            var value = rowStart
            for c in stride(from: hexOffsetDigits - 1, through: 0, by: -1) {
                put(Cell(Editor.hexDigits[value & 0xF], .gutter), c, r, &frame)
                value >>= 4
            }
            for c in hexOffsetDigits..<hexGutter { put(Cell(" ", .gutter), c, r, &frame) }
            for i in 0..<b {
                let offset = rowStart + i
                guard offset < count else { break }
                let byte = bytes[offset - topOffset]
                var style: CellStyle = byte == 0 ? .dim : []
                if let selected, selected.contains(offset) { style.insert(.selected) }
                if let match, match.contains(offset) { style.insert(.match) }
                let column = hexColumn(i)
                put(Cell(Editor.hexDigits[Int(byte >> 4)], style), column, r, &frame)
                put(Cell(Editor.hexDigits[Int(byte & 0xF)], style), column + 1, r, &frame)

                var shown = Cell(".", style.union(.dim))
                if byte >= 0x20, byte < 0x7F {
                    shown = Cell(Unicode.Scalar(byte), style)
                } else if byte >= 0xA0, encoding.isSingleByte,
                    let scalar = encoding.decode([byte], at: 0).scalar, columnWidth(scalar) == 1
                {
                    shown = Cell(scalar, style)
                }
                put(shown, ascii + i, r, &frame)
            }
        }

        let relative = cursor - topOffset
        if relative >= 0, relative < b * height {
            let i = relative % b
            let column = hexPane == .hex ? hexColumn(i) + (hexLowNibble ? 1 : 0) : ascii + i
            frame.cursor = (min(column, width - 1), relative / b)
        }
    }
}
