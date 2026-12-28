import AppKit
import CoreText
import RawEditEditor

/// Draws the grid with Core Text: every cell at its own place, glyph by glyph, in
/// the system's fixed-width font (and whatever font has a character that one lacks).
final class CoreTextRenderer: NSView, FrameRenderer {
    var view: NSView { self }
    private(set) var cellSize = CGSize(width: 8, height: 16)

    var fontSize: CGFloat {
        didSet { if fontSize != oldValue { loadFont() } }
    }

    var isCursorVisible = true {
        didSet { if isCursorVisible != oldValue { needsDisplay = true } }
    }

    /// The fixed-width font first, then the fonts found for characters it does not have.
    private var fonts: [CTFont] = []
    private var ascent: CGFloat = 12
    /// For each character seen so far: which font draws it and with which glyph (0 = none does).
    private var glyphs: [UInt32: (font: Int, glyph: CGGlyph)] = [:]
    private var grid: Frame?
    private var cursorShape = CursorShape.bar
    private var isActive = true

    init(fontSize: CGFloat) {
        self.fontSize = fontSize
        super.init(frame: .zero)
        loadFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    /// Events go to the view this one sits in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func loadFont() {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular) as CTFont
        fonts = [font]
        glyphs = [:]
        let up = CTFontGetAscent(font).rounded(.up)
        let down = CTFontGetDescent(font).rounded(.up)
        let gap = CTFontGetLeading(font).rounded(.up)
        ascent = up
        var letter: [UniChar] = [0x4D]
        var glyph: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        // Whole half points, so that cells meet without seams on any screen.
        cellSize = CGSize(width: max((advance * 2).rounded(.up) / 2, 1), height: max(up + down + gap, 1))
        needsDisplay = true
    }

    func show(_ frame: Frame, cursor: CursorShape, isActive: Bool) {
        grid = frame
        cursorShape = cursor
        self.isActive = isActive
        needsDisplay = true
    }

    private func glyph(for value: UInt32) -> (font: Int, glyph: CGGlyph)? {
        if let known = glyphs[value] { return known.glyph == 0 ? nil : known }
        var found: (font: Int, glyph: CGGlyph)?
        if let scalar = Unicode.Scalar(value) {
            let text = String(scalar)
            let units = Array(text.utf16)
            var out = [CGGlyph](repeating: 0, count: units.count)
            if CTFontGetGlyphsForCharacters(fonts[0], units, &out, units.count), out[0] != 0 {
                found = (0, out[0])
            } else {
                let other = CTFontCreateForString(fonts[0], text as CFString, CFRange(location: 0, length: units.count))
                if CTFontGetGlyphsForCharacters(other, units, &out, units.count), out[0] != 0 {
                    let name = CTFontCopyPostScriptName(other)
                    var index = fonts.firstIndex { CFEqual(CTFontCopyPostScriptName($0), name) }
                    if index == nil {
                        fonts.append(other)
                        index = fonts.count - 1
                    }
                    found = (index!, out[0])
                }
            }
        }
        glyphs[value] = found ?? (0, 0)
        return found
    }

    /// 0 = none, 1 = selection, 2 = search hit.
    private static func backgroundKind(_ style: CellStyle) -> Int {
        style.contains(.match) ? 2 : style.contains(.selected) ? 1 : 0
    }

    /// 0 = text, 1 = dim, 2 = control character, 3 = on a search hit, 4 = selected;
    /// from 5 on the syntax classes, which only show where nothing else marks the cell.
    private static func foregroundKind(_ style: CellStyle) -> Int {
        if style.contains(.match) { return 3 }
        if style.contains(.selected) { return 4 }
        if style.contains(.control) { return 2 }
        if style.contains(.gutter) || style.contains(.dim) { return 1 }
        let token = style.token
        return token == .none ? 0 : 4 + Int(token.rawValue)
    }

    /// A colour for light and for dark windows: the hue mixed with a third of the
    /// text colour (black or white), so that it reads well on either background.
    private static func tint(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            func mix(_ value: CGFloat) -> CGFloat { (value * 0.65 + (dark ? 255 * 0.35 : 0)) / 255 }
            return NSColor(srgbRed: mix(red), green: mix(green), blue: mix(blue), alpha: 1)
        }
    }

    /// Colours of the syntax classes, in the order of `TokenClass` (after `.none`).
    private static let tokenColors: [NSColor] = [
        .secondaryLabelColor,  // comment
        tint(0x2F, 0x9E, 0x44),  // string: green
        tint(0xE8, 0x75, 0x0A),  // number: orange
        tint(0xD6, 0x33, 0x6C),  // keyword: pink
        tint(0x1C, 0x7E, 0xD6),  // name: blue
        tint(0x0C, 0x9A, 0xA6),  // type: teal
        tint(0x79, 0x50, 0xF2),  // function: violet
        // punctuation: the text colour, a little fainter
        NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0, alpha: 0.7)
        },
    ]

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.textBackgroundColor.cgColor)
        context.fill(dirtyRect)
        guard let grid, grid.columns > 0, grid.rows > 0 else { return }

        let width = cellSize.width
        let height = cellSize.height
        let foregrounds: [CGColor] = [
            NSColor.textColor.cgColor,
            NSColor.tertiaryLabelColor.cgColor,
            NSColor.systemRed.cgColor,
            NSColor.black.cgColor,
            (isActive ? NSColor.selectedTextColor : NSColor.textColor).cgColor,
        ] + CoreTextRenderer.tokenColors.map { $0.cgColor }
        let backgrounds: [CGColor?] = [
            nil,
            (isActive ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).cgColor,
            NSColor.systemYellow.cgColor,
        ]

        let firstRow = max(Int(dirtyRect.minY / height), 0)
        let lastRow = min(Int(dirtyRect.maxY / height), grid.rows - 1)
        guard firstRow <= lastRow else { return }
        // The view is flipped; without this the glyphs would be upside down. Glyph
        // positions go through the same matrix, so their y is given negated.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        var batch: [CGGlyph] = []
        var places: [CGPoint] = []
        var batchFont = 0
        var batchColor = 0
        func flush() {
            guard !batch.isEmpty else { return }
            context.setFillColor(foregrounds[batchColor])
            CTFontDrawGlyphs(fonts[batchFont], batch, places, batch.count, context)
            batch.removeAll(keepingCapacity: true)
            places.removeAll(keepingCapacity: true)
        }

        for row in firstRow...lastRow {
            let top = CGFloat(row) * height
            // Backgrounds, as runs of cells of the same kind.
            var column = 0
            while column < grid.columns {
                let kind = CoreTextRenderer.backgroundKind(grid[column, row].style)
                var end = column + 1
                while end < grid.columns, CoreTextRenderer.backgroundKind(grid[end, row].style) == kind { end += 1 }
                if let color = backgrounds[kind] {
                    context.setFillColor(color)
                    context.fill(CGRect(
                        x: CGFloat(column) * width, y: top, width: CGFloat(end - column) * width, height: height))
                }
                column = end
            }
            // Characters, drawn together as long as font and colour stay the same.
            for column in 0..<grid.columns {
                let cell = grid[column, row]
                let color = CoreTextRenderer.foregroundKind(cell.style)
                if cell.style.contains(.underline) {
                    flush()
                    context.setFillColor(foregrounds[color == 1 ? 0 : color])
                    context.fill(CGRect(x: CGFloat(column) * width, y: top + ascent + 2, width: width, height: 1))
                }
                let value = cell.scalar.value
                guard value > 0x20, let (font, glyph) = glyph(for: value) else { continue }
                if font != batchFont || color != batchColor {
                    flush()
                    batchFont = font
                    batchColor = color
                }
                batch.append(glyph)
                places.append(CGPoint(x: CGFloat(column) * width, y: -(top + ascent)))
            }
            flush()
        }

        if isCursorVisible, let cursor = grid.cursor {
            let cell = CGRect(
                x: CGFloat(cursor.column) * width, y: CGFloat(cursor.row) * height, width: width, height: height)
            if !isActive {
                context.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
                context.stroke(cell.insetBy(dx: 0.5, dy: 0.5), width: 1)
            } else if cursorShape == .bar {
                context.setFillColor(NSColor.textColor.cgColor)
                context.fill(CGRect(x: cell.minX, y: cell.minY, width: 2, height: height))
            } else {
                context.setFillColor(NSColor.textColor.withAlphaComponent(0.4).cgColor)
                context.fill(cell)
            }
        }
    }
}
