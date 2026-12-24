import Foundation

import Darwin

typealias Line = ArraySlice<UInt8>

/// Replace `range` of a stage's input lines with `lines`. Edits are ascending and do not overlap.
struct Edit {
    var range: Range<Int>
    var lines: [Line]
}

func line(_ s: String) -> Line { ArraySlice(Array(s.utf8)) }

extension ArraySlice where Element == UInt8 {
    var trimmed: Line {
        var s = self
        while let c = s.first, c == 32 || c == 9 { s = s.dropFirst() }
        while let c = s.last, c == 32 || c == 9 || c == 13 { s = s.dropLast() }
        return s
    }
    func has(prefix p: StaticString) -> Bool {
        let n = p.utf8CodeUnitCount
        return count >= n && withUnsafeBytes { memcmp($0.baseAddress, p.utf8Start, n) == 0 }
    }
    func has(suffix p: StaticString) -> Bool {
        let n = p.utf8CodeUnitCount
        return count >= n && withUnsafeBytes { memcmp($0.baseAddress?.advanced(by: $0.count - n), p.utf8Start, n) == 0 }
    }
    /// `memmem`, not a Swift loop: this runs several times per log line.
    func has(_ needle: StaticString) -> Bool {
        withUnsafeBytes { memmem($0.baseAddress, $0.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil }
    }
    func has(bytes needle: [UInt8]) -> Bool {
        withUnsafeBytes { h in needle.withUnsafeBytes { memmem(h.baseAddress, h.count, $0.baseAddress, $0.count) != nil } }
    }
    func has(byte: UInt8) -> Bool {
        withUnsafeBytes { memchr($0.baseAddress, Int32(byte), $0.count) != nil }
    }
    var text: String { String(decoding: self, as: UTF8.self) }
    /// Splits off a read tool's line-number gutter: `   12\t`, `12|` or `12→`.
    var gutter: (number: Int?, rest: Line) {
        var i = startIndex
        while i < endIndex, self[i] == 32 { i += 1 }
        var n = 0
        let digits = i
        while i < endIndex, self[i] >= 48, self[i] <= 57, i - digits < 9 { n = n * 10 + Int(self[i] - 48); i += 1 }
        guard i > digits, i < endIndex else { return (nil, self) }
        if self[i] == 9 || self[i] == UInt8(ascii: "|") { return (n, self[(i + 1)...]) }
        if self[i...].starts(with: [0xE2, 0x86, 0x92]) { return (n, self[(i + 3)...]) }
        return (nil, self)
    }
}

enum Stages {
    // MARK: Strip

    static func strip(_ lines: [Line], call: ToolCall) -> [Edit] {
        if let marker = lockfileMarker(lines, call) ?? binaryMarker(lines, call) {
            return [Edit(range: 0..<lines.count, lines: [line(marker)])]
        }
        var edits: [Edit] = []
        let minified = call.path.map { $0.hasSuffix(".min.js") || $0.hasSuffix(".min.css") || $0.hasSuffix(".map") } ?? false
        for (i, original) in lines.enumerated() {
            var l = original
            var edited = false
            if call.isCommandOutput, l.has(byte: 27) || l.has(byte: 13) {
                l = clean(l)
                edited = l != original
            }
            if l.count > 500, let kind = giantKind(l.gutter.rest, minified: minified) {
                let rest = l.gutter.rest
                let marker = "[token-diet: \(kind) line of \(rest.count) chars omitted; print a slice of it (e.g. cut -c1-400) if needed]"
                l = l[l.startIndex..<rest.startIndex] + line(marker)
                edited = true
            }
            if edited { edits.append(Edit(range: i..<i + 1, lines: [l])) }
        }
        return edits
    }

    /// Removes ANSI/OSC escapes and keeps only the final state of carriage-return redraws.
    private static func clean(_ input: Line) -> Line {
        var out: [UInt8] = []
        out.reserveCapacity(input.count)
        var i = input.startIndex
        while i < input.endIndex {
            let c = input[i]
            i += 1
            guard c == 27 else { out.append(c); continue }
            guard i < input.endIndex else { break }
            let kind = input[i]
            i += 1
            if kind == UInt8(ascii: "[") {
                while i < input.endIndex, !(0x40...0x7E).contains(input[i]) { i += 1 }
                if i < input.endIndex { i += 1 }
            } else if kind == UInt8(ascii: "]") {
                while i < input.endIndex, input[i] != 7, input[i] != 27 { i += 1 }
                if i < input.endIndex { i += input[i] == 27 ? 2 : 1 }
                i = min(i, input.endIndex)
            } else if (0x20...0x2F).contains(kind) {
                if i < input.endIndex { i += 1 }
            }
        }
        var result = out[...]
        let crlf = result.last == 13
        while result.last == 13 { result = result.dropLast() }
        if result.contains(13) {
            let parts = result.split(separator: 13)
            let important = parts.dropLast().contains { p in
                let s = p.text.lowercased()
                return s.contains("error") || s.contains("warn") || s.contains("fail")
            }
            if !important, let last = parts.last { result = last }
        }
        if crlf { result.append(13) }
        return result
    }

    private static func giantKind(_ l: Line, minified: Bool) -> String? {
        guard l.count > 500 else { return nil }
        var spaces = 0, semicolons = 0, braces = 0, run = 0, longest = 0
        var upper = false, lower = false, digit = false
        for c in l {
            var base64 = true
            switch c {
            case 65...90: upper = true
            case 97...122: lower = true
            case 48...57: digit = true
            case UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "_"), UInt8(ascii: "-"): break
            default: base64 = false
            }
            run = base64 ? run + 1 : 0
            longest = max(longest, run)
            if c == 32 { spaces += 1 }
            if c == UInt8(ascii: ";") { semicolons += 1 }
            if c == UInt8(ascii: "{") || c == UInt8(ascii: "}") { braces += 1 }
        }
        if longest >= 500, longest * 10 >= l.count * 8, upper, lower, digit { return "base64-like" }
        if let first = l.trimmed.first, first == UInt8(ascii: "{") || first == UInt8(ascii: "[") || first == UInt8(ascii: "\"") {
            return minified ? "minified" : nil
        }
        if minified || (spaces * 100 < l.count * 12 && semicolons * 80 > l.count && braces >= 6) { return "minified" }
        return nil
    }

    private static let lockNames: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Podfile.lock",
    ]

    private static func lockfileMarker(_ lines: [Line], _ call: ToolCall) -> String? {
        guard !call.isTargeted, lines.reduce(0, { $0 + $1.count + 1 }) > 2048 else { return nil }
        var name = call.path.flatMap { $0.split(separator: "/").last.map(String.init) }.flatMap {
            lockNames.contains($0) ? $0 : nil
        }
        // A path match on command output would also catch `npm install package-lock.json`-style logs.
        if call.isCommandOutput { name = nil }
        if name == nil {
            let head = lines.prefix(12).map { $0.gutter.rest }
            func starts(_ p: StaticString) -> Bool { head.contains { $0.has(prefix: p) } }
            if head.first?.trimmed == line("{"), head.contains(where: { $0.trimmed.has(prefix: "\"lockfileVersion\":") }) {
                name = "package-lock.json"
            } else if starts("# yarn lockfile v1") || (starts("__metadata:") && starts("  version:")) {
                name = "yarn.lock"
            } else if starts("lockfileVersion:") {
                name = "pnpm-lock.yaml"
            } else if starts("# This file is automatically @generated by Cargo") {
                name = "Cargo.lock"
            } else if head.first == line("PODS:"), lines.contains(where: { $0.gutter.rest.has(prefix: "SPEC CHECKSUMS:") }) {
                name = "Podfile.lock"
            }
        }
        guard let name else { return nil }
        return "[token-diet: lockfile \(name) omitted (\(lines.count) lines); grep it for one package, e.g. grep -A4 '<name>' \(call.path ?? name)]"
    }

    private static func binaryMarker(_ lines: [Line], _ call: ToolCall) -> String? {
        let total = lines.reduce(0) { $0 + $1.count + 1 }
        guard total > 500 else { return nil }
        var isDump = call.path?.contains(".git/objects/") ?? false
        if !isDump {
            var junk = 0
            for l in lines {
                l.withUnsafeBufferPointer { b in
                    for i in 0..<b.count {
                        let c = b[i]
                        if c < 9 || (c > 13 && c < 32 && c != 27) { junk += 1 }
                        // U+FFFD is EF BF BD.
                        if c == 0xEF, i + 2 < b.count, b[i + 1] == 0xBF, b[i + 2] == 0xBD { junk += 3 }
                    }
                }
            }
            isDump = junk * 10 > total
        }
        guard isDump else { return nil }
        return "[token-diet: binary or git object dump of \(total) bytes omitted; inspect it with file, xxd | head, or git cat-file -p]"
    }

    // MARK: Logs

    private struct Frame {
        var range: Range<Int>
        var isInternal: Bool
    }

    private static func frame(_ lines: [Line], at i: Int) -> Frame? {
        let l = lines[i]
        let t = l.trimmed
        guard let first = t.first else { return nil }
        let indented = l.first == 32 || l.first == 9
        let next: Line? = i + 1 < lines.count ? lines[i + 1] : nil
        func one(_ internals: [StaticString]) -> Frame {
            Frame(range: i..<i + 1, isInternal: internals.contains { t.has($0) })
        }
        if indented, t.has(prefix: "at ") {
            // JavaScript ends in :line:col, Java in (File.java:12) / (Native Method).
            var s = t
            if s.last == UInt8(ascii: ")") { s = s.dropLast() }
            let parts = s.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false)
            let jsLike = parts.count >= 3 && parts.suffix(2).allSatisfy { !$0.isEmpty && $0.allSatisfy { (48...57).contains($0) } }
            let javaLike = t.last == UInt8(ascii: ")")
                && ([".java:", ".kt:", ".scala:", "Native Method", "Unknown Source", "<anonymous>", "(native"] as [StaticString]).contains { t.has($0) }
            guard jsLike || javaLike else { return nil }
            return one(["node_modules", "node:", "(internal/", "at java.", "at javax.", "at sun.", "at jdk.",
                        "at org.junit.", "at org.springframework.", "at org.apache.", "(native"])
        }
        if t.has(prefix: "File \""), t.has("\", line ") {
            var end = i + 1
            while end < lines.count, lines[end].has(prefix: "    "), !lines[end].trimmed.has(prefix: "File \"") { end += 1 }
            return Frame(range: i..<end, isInternal: (["site-packages", "/lib/python", "<frozen "] as [StaticString]).contains { t.has($0) })
        }
        if first >= 48, first <= 57 {
            // Swift / Darwin backtrace: index, image, address, symbol.
            let words = t.split(separator: 32, maxSplits: 3)
            if words.count == 4, words[2].has(prefix: "0x"), words[2].count > 6 {
                return one(["libswift", "Foundation", "CoreFoundation", "libdispatch", "libsystem", "XCTest", "AppKit", "SwiftUI", "dyld"])
            }
            // Rust: `12: path::symbol` then `at file:line`.
            if t.has(": "), let next, next.trimmed.has(prefix: "at "), next.has(":") {
                let internals: [StaticString] = ["std::", "core::", "tokio::", "test::", "__rust", "/rustc/", ".cargo/registry"]
                return Frame(range: i..<i + 2, isInternal: internals.contains { t.has($0) || next.has($0) })
            }
        }
        // Go: `pkg.func(args)` then a tab-indented `file.go:12`.
        if !indented, t.last == UInt8(ascii: ")"), t.contains(UInt8(ascii: "(")), let next, next.first == 9, next.has(".go:") {
            let internals = t.has(prefix: "runtime.") || t.has(prefix: "testing.") || next.has("/go/src/") || next.has("/pkg/mod/")
            return Frame(range: i..<i + 2, isInternal: internals)
        }
        return nil
    }

    private static func isPassing(_ lines: [Line], at i: Int) -> Bool {
        let l = lines[i]
        let t = l.trimmed
        guard let first = t.first else { return false }
        switch first {
        case 0xE2: return t.has(prefix: "✓ ") || t.has(prefix: "✔ ") || t.has(prefix: "√ ")
        case UInt8(ascii: "t"): return t.has(prefix: "test ") && t.has(suffix: " ... ok")
        case UInt8(ascii: "-"): return t.has(prefix: "--- PASS: ")
        case UInt8(ascii: "="):
            guard t.has(prefix: "=== RUN ") || t.has(prefix: "=== PAUSE ") || t.has(prefix: "=== CONT ") else { return false }
            // A test that logs or fails keeps its header.
            guard i + 1 < lines.count else { return false }
            let n = lines[i + 1].trimmed
            return n.has(prefix: "--- PASS") || n.has(prefix: "=== ")
        case UInt8(ascii: "T"):
            guard t.has(prefix: "Test Case '") else { return false }
            if t.has("' passed (") { return true }
            return t.has(suffix: "' started.") && i + 1 < lines.count && lines[i + 1].has("' passed (")
        default:
            if t.has(prefix: "PASS ") { return t.has(".test.") || t.has(".spec.") }
            return t.has("::") && (t.has(suffix: " PASSED") || (t.has(" PASSED [") && t.has(suffix: "%]")))
        }
    }

    static func condenseLogs(_ lines: [Line]) -> [Edit] {
        var edits: [Edit] = []
        var i = 0
        while i < lines.count {
            if isPassing(lines, at: i) {
                var end = i + 1
                while end < lines.count, isPassing(lines, at: end) { end += 1 }
                if end - i >= 4 {
                    edits.append(Edit(range: i..<end, lines: [line(
                        "[token-diet: \(end - i) passing-test lines omitted; re-run the tests filtered to a name to see one]")]))
                }
                i = end
            } else if let start = frame(lines, at: i) {
                var run = [start]
                var end = start.range.upperBound
                while end < lines.count, let f = frame(lines, at: end) {
                    run.append(f)
                    end = f.range.upperBound
                }
                if run.count >= 6 { drop(run, lines, into: &edits) }
                i = end
            } else {
                i += 1
            }
        }
        return edits
    }

    /// Drops framework and repeated frames, keeping both ends of the run.
    private static func drop(_ run: [Frame], _ lines: [Line], into edits: inout [Edit]) {
        var seen = Set<Line>()
        var pending: [Frame] = []
        for (n, f) in run.enumerated() {
            let key = ArraySlice(lines[f.range].joined(separator: [10]))
            let repeated = !seen.insert(key).inserted
            if n > 0, n < run.count - 1, f.isInternal || repeated {
                pending.append(f)
                continue
            }
            if pending.count >= 3, let a = pending.first, let b = pending.last {
                edits.append(Edit(range: a.range.lowerBound..<b.range.upperBound, lines: [line(
                    "    [token-diet: \(pending.count) framework/repeated frames omitted; re-run and filter the output to see them]")]))
            }
            pending = []
        }
    }

    // MARK: Whitespace

    static func whitespace(_ lines: [Line]) -> [Edit] {
        var edits: [Edit] = []
        var fenced = false
        var i = 0
        while i < lines.count {
            let t = lines[i].trimmed
            if t.has(prefix: "```") { fenced.toggle() }
            if fenced { i += 1; continue }
            if t.isEmpty {
                var end = i + 1
                while end < lines.count, lines[end].trimmed.isEmpty { end += 1 }
                // The last element is the text after the final newline, not a blank line.
                let blanks = (end == lines.count ? end - 1 : end) - i
                if blanks >= 3 {
                    edits.append(Edit(range: i..<i + blanks, lines: [[]]))
                } else {
                    for j in i..<end where !lines[j].isEmpty && lines[j] != [13] {
                        edits.append(Edit(range: j..<j + 1, lines: [lines[j].last == 13 ? [13] : []]))
                    }
                }
                i = end
                continue
            }
            var l = lines[i]
            let cr = l.last == 13
            if cr { l = l.dropLast() }
            if l.last == 32 || l.last == 9 {
                while l.last == 32 || l.last == 9 { l = l.dropLast() }
                if cr { l.append(13) }
                edits.append(Edit(range: i..<i + 1, lines: [l]))
            }
            i += 1
        }
        return edits
    }
}
