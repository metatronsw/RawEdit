/// How bytes are shown as characters and how typed characters become bytes.
/// The document itself always stays raw bytes; bytes that are invalid in the
/// chosen encoding are displayed as placeholders and never altered.
public enum TextEncoding: String, CaseIterable, Sendable {
    case utf8
    case latin1
    case latin2
    case windows1250
    case windows1252

    public var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .latin1: return "Latin-1"
        case .latin2: return "Latin-2"
        case .windows1250: return "CP1250"
        case .windows1252: return "CP1252"
        }
    }

    public var isSingleByte: Bool { self != .utf8 }

    private var highTable: [UInt16]? {
        switch self {
        case .utf8, .latin1: return nil
        case .latin2: return SingleByteTables.latin2
        case .windows1250: return SingleByteTables.windows1250
        case .windows1252: return SingleByteTables.windows1252
        }
    }

    /// Decodes the character starting at `bytes[index]`.
    /// Returns nil as scalar for a byte that is not valid here; the length is always at least 1.
    @inline(__always)
    func decode(_ bytes: [UInt8], at index: Int) -> (scalar: Unicode.Scalar?, length: Int) {
        let first = bytes[index]
        if first < 0x80 { return (Unicode.Scalar(first), 1) }
        switch self {
        case .utf8:
            return TextEncoding.decodeUTF8(bytes, index)
        case .latin1:
            return (Unicode.Scalar(first), 1)
        default:
            let value = highTable![Int(first) - 0x80]
            return (value == 0xFFFD ? nil : Unicode.Scalar(value), 1)
        }
    }

    private static func decodeUTF8(_ bytes: [UInt8], _ i: Int) -> (Unicode.Scalar?, Int) {
        let b0 = bytes[i]
        let available = bytes.count - i
        @inline(__always) func continuation(_ k: Int) -> UInt32? {
            guard k < available else { return nil }
            let b = bytes[i + k]
            return b & 0xC0 == 0x80 ? UInt32(b & 0x3F) : nil
        }
        if b0 < 0xC2 { return (nil, 1) }
        if b0 < 0xE0 {
            guard let c1 = continuation(1) else { return (nil, 1) }
            return (Unicode.Scalar(UInt32(b0 & 0x1F) << 6 | c1), 2)
        }
        if b0 < 0xF0 {
            guard let c1 = continuation(1), let c2 = continuation(2) else { return (nil, 1) }
            let value = UInt32(b0 & 0x0F) << 12 | c1 << 6 | c2
            if value < 0x800 || (0xD800...0xDFFF).contains(value) { return (nil, 1) }
            return (Unicode.Scalar(value), 3)
        }
        if b0 < 0xF5 {
            guard let c1 = continuation(1), let c2 = continuation(2), let c3 = continuation(3) else { return (nil, 1) }
            let value = UInt32(b0 & 0x07) << 18 | c1 << 12 | c2 << 6 | c3
            if value < 0x10000 || value > 0x10FFFF { return (nil, 1) }
            return (Unicode.Scalar(value), 4)
        }
        return (nil, 1)
    }

    /// Text for `bytes` in this encoding; bytes that are not valid in it become U+FFFD.
    public func string(from bytes: [UInt8]) -> String {
        if self == .utf8 { return String(decoding: bytes, as: UTF8.self) }
        var scalars = String.UnicodeScalarView()
        var index = 0
        while index < bytes.count {
            let (scalar, length) = decode(bytes, at: index)
            scalars.append(scalar ?? "\u{FFFD}")
            index += length
        }
        return String(scalars)
    }

    /// Bytes for `text` in this encoding; characters it cannot express become "?".
    public func encode(_ text: String) -> [UInt8] {
        switch self {
        case .utf8:
            return Array(text.utf8)
        case .latin1:
            return text.unicodeScalars.map { $0.value < 0x100 ? UInt8($0.value) : 0x3F }
        default:
            let reverse = TextEncoding.reverseTables[self]!
            return text.unicodeScalars.map { scalar in
                scalar.value < 0x80 ? UInt8(scalar.value) : (reverse[scalar.value] ?? 0x3F)
            }
        }
    }

    private static let reverseTables: [TextEncoding: [UInt32: UInt8]] = {
        var result: [TextEncoding: [UInt32: UInt8]] = [:]
        for encoding in TextEncoding.allCases {
            guard let table = encoding.highTable else { continue }
            var reverse: [UInt32: UInt8] = [:]
            for (i, value) in table.enumerated() where value != 0xFFFD {
                reverse[UInt32(value)] = UInt8(0x80 + i)
            }
            result[encoding] = reverse
        }
        return result
    }()
}

/// Number of grid columns a character occupies: 0 (combining), 1 or 2 (East Asian wide, emoji).
@inline(__always)
func columnWidth(_ scalar: Unicode.Scalar) -> Int {
    let v = scalar.value
    if v < 0x300 { return 1 }
    if v >= 0x1100 {
        if v <= 0x115F || (0x2E80...0x303E).contains(v) || (0x3041...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xA000...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v)
            || (0xFF00...0xFF60).contains(v) || (0xFFE0...0xFFE6).contains(v) || (0x1F300...0x1F64F).contains(v)
            || (0x1F680...0x1F6FF).contains(v) || (0x1F900...0x1F9FF).contains(v) || (0x20000...0x3FFFD).contains(v)
        {
            return 2
        }
    }
    switch scalar.properties.generalCategory {
    case .nonspacingMark, .enclosingMark, .format: return 0
    default: return 1
    }
}
