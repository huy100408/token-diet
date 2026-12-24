/// Folds a source file to imports and declarations. Heuristic, not a parser: when unsure it returns nil.
enum Skeleton {
    private static let braceExtensions: Set<String> = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "go", "rs", "java", "kt", "kts",
        "c", "h", "cc", "cpp", "cxx", "hpp", "cs", "m", "mm",
    ]
    private static let modifiers: Set<String> = [
        "public", "private", "internal", "fileprivate", "open", "final", "static", "export", "default", "async",
        "abstract", "protected", "override", "mutating", "nonisolated", "pub", "pub(crate)", "unsafe", "extern",
        "data", "sealed", "suspend", "inline", "virtual", "declare", "@MainActor",
    ]
    private static let declarations: Set<String> = [
        "func", "class", "struct", "enum", "protocol", "extension", "actor", "interface", "type", "function",
        "fn", "impl", "trait", "mod", "fun", "object", "namespace", "typedef", "init", "deinit",
        "import", "from", "use", "package", "#include", "#import", "#define", "typealias",
    ]
    private static let control: Set<String> = ["if", "for", "while", "switch", "else", "catch", "return", "do", "try", "guard"]

    static func fold(_ lines: [Line], path: String, isWholeFile: Bool) -> [Line]? {
        let ext = path.split(separator: ".").last.map { $0.lowercased() } ?? ""
        let python = ext == "py"
        guard python || braceExtensions.contains(ext) else { return nil }
        let numbered = lines.prefix(5).allSatisfy { $0.isEmpty || $0.gutter.number != nil }
        // Without a gutter, line numbers are only right if this is the whole file.
        guard numbered || isWholeFile else { return nil }

        var kept: [Line] = []
        var depth = 0, count = 0, inBlockComment = false, inDocString = false, inImport = false
        for (index, raw) in lines.enumerated() {
            let (number, body) = numbered ? raw.gutter : (nil, raw)
            if numbered, number == nil {
                // Trailing notes from the read tool stay verbatim.
                if !raw.isEmpty { kept.append(raw) }
                continue
            }
            let t = body.trimmed
            if python {
                let quotes = t.has("\"\"\"") ? t.text.components(separatedBy: "\"\"\"").count - 1 : 0
                let wasInside = inDocString
                if quotes % 2 == 1 { inDocString.toggle() }
                if wasInside { continue }
            } else if inBlockComment {
                if t.has("*/") { inBlockComment = false }
                continue
            } else if t.has(prefix: "/*") {
                inBlockComment = !t.has("*/")
                continue
            }
            if t.isEmpty || t.has(prefix: "//") || (python && t.has(prefix: "#")) { continue }

            var rest = t
            var head = ""
            for _ in 0..<6 {
                let word = rest.prefix { $0 != 32 && $0 != 9 && $0 != UInt8(ascii: "(") && $0 != UInt8(ascii: "<") }
                let text = word.text
                if !text.isEmpty, !modifiers.contains(text) { head = text; break }
                rest = rest.dropFirst(word.count + 1)
                if rest.isEmpty { break }
            }
            var bare = Substring(head)
            while bare.last == ":" || bare.last == "{" { bare = bare.dropLast() }
            let keyword = declarations.contains(String(bare))
            var keep = inImport || keyword
            if python {
                keep = ["def", "class", "import", "from"].contains(head) || inImport
                    || t.first == UInt8(ascii: "@") || (body.first != 32 && body.first != 9 && t.has(" = "))
            } else {
                if ["let", "var", "const", "val", "static"].contains(head), depth <= 1 { keep = true }
                // C-family and method signatures have no keyword.
                if depth <= 2, t.last == UInt8(ascii: "{"), t.contains(UInt8(ascii: "(")), !control.contains(head),
                   t.first != UInt8(ascii: "}") { keep = true }
            }
            if keep {
                kept.append(line("\(number ?? index + 1): ") + body)
                if keyword || inImport { count += 1 }
            }
            // Multi-line import lists.
            if head == "import" || head == "from" || head == "use" || inImport {
                let opens = t.has(suffix: "{") || t.has(suffix: "(") || t.has(suffix: ",")
                inImport = opens
            }
            if !python { depth += braceDelta(t) }
        }
        guard count >= 3, !inBlockComment, !inDocString else { return nil }
        kept.insert(line("[token-diet: \(path) folded to imports and declarations (line: text); read the file or a line range again before editing it]"), at: 0)
        return kept
    }

    private static func braceDelta(_ t: Line) -> Int {
        var delta = 0, quote: UInt8 = 0, previous: UInt8 = 0
        for c in t {
            if quote != 0 {
                if c == quote, previous != UInt8(ascii: "\\") { quote = 0 }
            } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "`") {
                quote = c
            } else if c == UInt8(ascii: "/"), previous == UInt8(ascii: "/") {
                break
            } else if c == UInt8(ascii: "{") {
                delta += 1
            } else if c == UInt8(ascii: "}") {
                delta -= 1
            }
            previous = previous == UInt8(ascii: "\\") && c == previous ? 0 : c
        }
        return delta
    }
}
