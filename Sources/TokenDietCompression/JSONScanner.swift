import Darwin

/// Minimal JSON reader that keeps byte ranges, so strings can be rewritten by splicing without re-serialising.
struct JSONNode {
    enum Kind { case object, array, string, scalar }
    var kind: Kind
    var range: Range<Int>
    var keys: [String] = []
    var children: [JSONNode] = []

    subscript(_ key: String) -> JSONNode? {
        keys.lastIndex(of: key).map { children[$0] }
    }
    var items: [JSONNode] { kind == .array ? children : [] }
    func string(in bytes: [UInt8]) -> String? {
        kind == .string ? JSONScanner.decode(bytes[range]).flatMap { String(bytes: $0, encoding: .utf8) } : nil
    }
}

struct JSONScanner {
    private let bytes: [UInt8]
    private var i = 0

    private init(_ bytes: [UInt8]) { self.bytes = bytes }

    static func parse(_ bytes: [UInt8]) -> JSONNode? {
        var scanner = JSONScanner(bytes)
        guard let node = scanner.value(depth: 0) else { return nil }
        scanner.skipSpace()
        return scanner.i == bytes.count ? node : nil
    }

    private mutating func skipSpace() {
        while i < bytes.count, bytes[i] == 32 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 9 { i += 1 }
    }

    private mutating func eat(_ c: UInt8) -> Bool {
        skipSpace()
        guard i < bytes.count, bytes[i] == c else { return false }
        i += 1
        return true
    }

    private mutating func value(depth: Int) -> JSONNode? {
        skipSpace()
        guard depth < 200, i < bytes.count else { return nil }
        let start = i
        switch bytes[i] {
        case UInt8(ascii: "\""):
            return stringLiteral()
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            let isObject = bytes[i] == UInt8(ascii: "{")
            let close = UInt8(ascii: isObject ? "}" : "]")
            i += 1
            var node = JSONNode(kind: isObject ? .object : .array, range: start..<start)
            if !eat(close) {
                repeat {
                    if isObject {
                        skipSpace()
                        guard i < bytes.count, bytes[i] == UInt8(ascii: "\""), let key = stringLiteral(),
                              let name = key.string(in: bytes), eat(UInt8(ascii: ":")) else { return nil }
                        node.keys.append(name)
                    }
                    guard let child = value(depth: depth + 1) else { return nil }
                    node.children.append(child)
                } while eat(UInt8(ascii: ","))
                guard eat(close) else { return nil }
            }
            node.range = start..<i
            return node
        default:
            for word in ["true", "false", "null"] where bytes[i...].starts(with: word.utf8) {
                i += word.utf8.count
                return JSONNode(kind: .scalar, range: start..<i)
            }
            while i < bytes.count, "0123456789+-.eE".utf8.contains(bytes[i]) { i += 1 }
            guard i > start, Double(String(decoding: bytes[start..<i], as: UTF8.self)) != nil else { return nil }
            return JSONNode(kind: .scalar, range: start..<i)
        }
    }

    /// Hot path: most of a request body is string content, so scan it without per-byte bounds checks.
    private mutating func stringLiteral() -> JSONNode? {
        let start = i
        let end: Int? = bytes.withUnsafeBufferPointer { b in
            var j = start + 1
            while j < b.count {
                let c = b[j]
                if c == 34 { return j + 1 }
                if c < 0x20 { return nil }
                if c != 92 { j += 1; continue }
                guard j + 1 < b.count else { return nil }
                if b[j + 1] == UInt8(ascii: "u") {
                    guard j + 6 <= b.count, b[j + 2..<j + 6].allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }) else { return nil }
                    j += 6
                } else {
                    switch b[j + 1] {
                    case 34, 92, 47, 98, 102, 110, 114, 116: j += 2
                    default: return nil
                    }
                }
            }
            return nil
        }
        guard let end else { return nil }
        i = end
        return JSONNode(kind: .string, range: start..<end)
    }

    private static func hex(_ b: ArraySlice<UInt8>, _ at: Int) -> UInt32? {
        guard at + 4 <= b.endIndex else { return nil }
        var v: UInt32 = 0
        for c in b[at..<at + 4] {
            guard let d = Character(UnicodeScalar(c)).hexDigitValue else { return nil }
            v = v << 4 | UInt32(d)
        }
        return v
    }

    /// Decodes a literal including its quotes. Lone surrogates give nil, so that string is left alone.
    static func decode(_ literal: ArraySlice<UInt8>) -> [UInt8]? {
        let body = literal.dropFirst().dropLast()
        guard body.contains(UInt8(ascii: "\\")) else { return Array(body) }
        var out: [UInt8] = []
        out.reserveCapacity(body.count)
        var i = body.startIndex
        while i < body.endIndex {
            if body[i] != 92 {
                // Copy the whole run up to the next escape at once.
                let run = body[i...].withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress, let hit = memchr(base, 92, raw.count) else { return raw.count }
                    return base.distance(to: UnsafeRawPointer(hit))
                }
                out.append(contentsOf: body[i..<i + run])
                i += run
                continue
            }
            let e = body[i + 1]
            i += 2
            switch e {
            case UInt8(ascii: "n"): out.append(10)
            case UInt8(ascii: "t"): out.append(9)
            case UInt8(ascii: "r"): out.append(13)
            case UInt8(ascii: "b"): out.append(8)
            case UInt8(ascii: "f"): out.append(12)
            case UInt8(ascii: "u"):
                guard var v = hex(body, i) else { return nil }
                i += 4
                if (0xD800..<0xDC00).contains(v) {
                    guard i + 6 <= body.endIndex, body[i] == UInt8(ascii: "\\"), body[i + 1] == UInt8(ascii: "u"),
                          let low = hex(body, i + 2), (0xDC00..<0xE000).contains(low) else { return nil }
                    v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                }
                guard let scalar = UnicodeScalar(v) else { return nil }
                out.append(contentsOf: String(Character(scalar)).utf8)
            default: out.append(e)
            }
        }
        return out
    }

    static func encode(_ text: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [UInt8(ascii: "\"")]
        out.reserveCapacity(text.count + 2)
        var from = text.startIndex
        for (i, c) in text.enumerated() where c < 0x20 || c == 34 || c == 92 {
            out.append(contentsOf: text[from..<i])
            from = i + 1
            out.append(92)
            switch c {
            case 34, 92: out.append(c)
            case 10: out.append(UInt8(ascii: "n"))
            case 13: out.append(UInt8(ascii: "r"))
            case 9: out.append(UInt8(ascii: "t"))
            default:
                let digits = Array("0123456789abcdef".utf8)
                out.append(contentsOf: "u00".utf8)
                out.append(digits[Int(c >> 4)])
                out.append(digits[Int(c & 15)])
            }
        }
        out.append(contentsOf: text[from...])
        out.append(UInt8(ascii: "\""))
        return out
    }
}
