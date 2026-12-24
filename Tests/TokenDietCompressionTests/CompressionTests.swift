import Foundation
import TokenDietCore
import XCTest
@testable import TokenDietCompression

private func json(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
}

private typealias Turn = (name: String, input: [String: Any], output: String)

private func anthropicMessages(_ turns: [Turn]) -> [[String: Any]] {
    var messages: [[String: Any]] = [["role": "user", "content": "go   \n\n\n\n\nplease"]]
    for (i, t) in turns.enumerated() {
        messages.append(["role": "assistant", "content": [["type": "tool_use", "id": "t\(i)", "name": t.name, "input": t.input]]])
        messages.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(i)", "content": t.output]]])
    }
    return messages
}

private func anthropic(_ turns: [Turn]) -> Data { json(["messages": anthropicMessages(turns)]) }

private func diet(_ body: Data, _ provider: APIProvider = .anthropic, _ preset: CompressionPreset = .safe) -> CompressionResult {
    CompressionEngine().compress(body: body, provider: provider, settings: CompressionSettings(preset: preset))
}

private func outputs(_ body: Data) -> [String] {
    let root = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
    return (root["messages"] as! [[String: Any]]).flatMap { $0["content"] as? [[String: Any]] ?? [] }
        .filter { $0["type"] as? String == "tool_result" }.map { $0["content"] as! String }
}

private func one(_ name: String, _ input: [String: Any], _ output: String) -> String {
    outputs(diet(anthropic([(name, input, output)])).body)[0]
}

private func shell(_ command: String, _ output: String) -> String { one("Bash", ["command": command], output) }
private func read(_ path: String, _ output: String) -> String { one("Read", ["file_path": path], output) }

private let source = (0..<40).map { "    let value\($0) = compute(\($0))   " }.joined(separator: "\n") + "\n\n\n\n\nend\n"

final class CompressionTests: XCTestCase {
    func testDedupeKeepsFirstAndNamesSource() {
        let turns: [Turn] = [("Read", ["file_path": "/a.swift"], source), ("Read", ["file_path": "/a.swift"], source)]
        let result = diet(anthropic(turns))
        let out = outputs(result.body)
        XCTAssertEqual(out[0], source)
        XCTAssertTrue(out[1].hasPrefix("[token-diet:") && out[1].contains("/a.swift") && out[1].contains("unchanged"))
        XCTAssertEqual(result.report.stagesApplied, [.dedupe])
        XCTAssertLessThan(result.report.dietTokens, result.report.rawTokens)
    }

    func testPointerIsTruthfulAboutCondensedFirstAndNeverHidesExactText() {
        let log = String(repeating: "building module   \n", count: 30)
        let both = outputs(diet(anthropic([("Bash", ["command": "make"], log), ("Bash", ["command": "make"], log)])).body)
        XCTAssertTrue(both[1].contains("condensed"))
        // The command copy lost whitespace, so a later file read of the same text must stay exact.
        let mixed = outputs(diet(anthropic([("Bash", ["command": "make"], log), ("Read", ["file_path": "/log"], log)])).body)
        XCTAssertEqual(mixed[1], log)
    }

    func testFileReadsKeepExactWhitespace() {
        XCTAssertEqual(read("/a.swift", source), source)
        XCTAssertEqual(shell("cat a.swift", source), source)
        XCTAssertEqual(shell("cd x && sed -n 1,90p a.swift", source), source)
        XCTAssertEqual(shell("python3 -c 'print(open(1).read())'", source), source)
        XCTAssertEqual(one("mystery_tool", [:], source), source)
        XCTAssertEqual(shell("find . -name a.swift | xargs cat", source), source)
        XCTAssertEqual(shell("./show.sh a.swift", source), source)
        XCTAssertEqual(shell("make && ./show.sh a.swift", source), source)
        XCTAssertEqual(shell("echo \"$(cat a.swift)\"", source), source)
        XCTAssertNotEqual(shell("cd x && FOO=1 swift build 2>&1", source), source)
    }

    func testWhitespaceOnCommandOutput() {
        let out = shell("make", "a  \n\n\n\n\n  indented\t\n```\nkeep   \n\n\n\n```\nz\n")
        XCTAssertEqual(out, "a\n\n  indented\n```\nkeep   \n\n\n\n```\nz\n")
    }

    func testAnsiAndProgress() {
        let out = shell("npm i", "\u{1b}[32mok\u{1b}[0m\n10%\r50%\r100% done\n\u{1b}]0;title\u{7}x\r\n")
        XCTAssertEqual(out, "ok\n100% done\nx\r\n")
    }

    func testNeighbouringEditsShareAHunkWithoutStaleContext() {
        let body = anthropic([("Bash", ["command": "npm test"], "head\n\u{1b}[31ma\u{1b}[0m\n\u{1b}[32mb\u{1b}[0m\nkeep\n\u{1b}[33mc\u{1b}[0m\ntail")])
        let hunks = diet(body).report.hunks
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[0].lines.filter { $0.kind == .added }.map(\.text), ["a", "b"])
        XCTAssertFalse(hunks.flatMap(\.lines).contains { $0.kind == .context && $0.text.contains("\u{1b}") })
    }

    func testGiantLines() {
        let b64 = String(repeating: "aGVsbG8gd29ybGQ1", count: 60)
        let minified = String(repeating: "function a(b){return b;};", count: 40)
        let prose = String(repeating: "This is a long sentence; it has words {and braces}. ", count: 20)
        let data = "{\"items\":[" + String(repeating: "{\"a\":1},", count: 100) + "{}]}"
        let out = read("/x.txt", "head\n     7\t\(b64)\n\(minified)\n\(prose)\n\(data)").components(separatedBy: "\n")
        XCTAssertTrue(out[1].hasPrefix("     7\t[token-diet: base64-like"))
        XCTAssertTrue(out[2].hasPrefix("[token-diet: minified line of 1000"))
        XCTAssertEqual(out[3], prose)
        XCTAssertEqual(out[4], data)
    }

    func testLockfiles() {
        let lock = "{\n  \"name\": \"x\",\n  \"lockfileVersion\": 3,\n" + String(repeating: "  \"node_modules/a\": {},\n", count: 200) + "}"
        for out in [read("/p/package-lock.json", lock), shell("cat package-lock.json", lock), one("mystery", [:], lock)] {
            XCTAssertTrue(out.hasPrefix("[token-diet: lockfile package-lock.json") && out.contains("204 lines") && out.contains("grep"), out)
        }
        XCTAssertEqual(shell("grep -A3 lodash package-lock.json", lock), lock)
        XCTAssertEqual(one("Grep", ["path": "/p/package-lock.json"], lock), lock)
        let other = String(repeating: "lockfileVersion is discussed here\n", count: 100)
        XCTAssertEqual(read("/README.md", other), other)
    }

    func testBinaryDump() {
        let out = shell("git cat-file blob abc > /dev/stdout", String(repeating: "\u{1}\u{2}\u{fffd}ab", count: 200))
        XCTAssertTrue(out.hasPrefix("[token-diet: binary"))
    }

    func testStackTracesKeepRootFirstAndLast() {
        let cases: [(String, String)] = [
            ("    at handler (/app/src/a.js:1:2)", "    at next (/app/node_modules/express/r.js:3:4)"),
            ("\tat com.acme.App.run(App.java:5)", "\tat org.springframework.Web.call(Web.java:9)"),
            ("  File \"/app/main.py\", line 3, in go\n    go()", "  File \"/x/site-packages/f.py\", line 9, in call\n    f()"),
            ("0   MyApp    0x0000000100003f00 main + 1", "1   libswiftCore.dylib    0x00007ff810000000 swift_run + 2"),
            ("   0: myapp::run\n             at ./src/main.rs:2", "   1: std::rt::start\n             at /rustc/abc/rt.rs:9"),
            ("main.run()\n\t/app/main.go:4 +0x1", "runtime.main()\n\t/usr/go/src/runtime/proc.go:9 +0x2"),
        ]
        for (app, framework) in cases {
            let last = app.replacingOccurrences(of: "a.js:1", with: "z.js:8").replacingOccurrences(of: "main", with: "boot")
            let trace = (["Error: boom root cause", app] + Array(repeating: framework, count: 8) + [last, "exit code 1"]).joined(separator: "\n")
            let out = shell("npm start", trace)
            XCTAssertTrue(out.contains("[token-diet: 8 framework"), out)
            XCTAssertTrue(out.hasPrefix("Error: boom root cause\n\(app)\n") && out.hasSuffix("\(last)\nexit code 1"), out)
        }
    }

    func testPassingTestsCollapseFailuresStay() {
        let pass = (0..<20).map { "test mod::case_\($0) ... ok" }.joined(separator: "\n")
        let tail = "test mod::bad ... FAILED\nwarning: unused\nassert_eq!(left, right)\n  left: 1\ntest result: FAILED. 20 passed; 1 failed"
        let out = shell("cargo test", pass + "\n" + tail)
        XCTAssertTrue(out.hasPrefix("[token-diet: 20 passing-test lines"))
        XCTAssertTrue(out.hasSuffix(tail))
        // Application output that merely looks similar is left alone.
        let similar = "ok\nok\nPASS phrase set\ntest of time ok\nat noon\nat 10:30\n"
        XCTAssertEqual(shell("npm start", similar), similar)
    }

    private let swift = "import Foundation\n\nstruct Box {\n" + (0..<40).map {
        "    func f\($0)(_ x: Int) -> Int {\n        let y = x + \($0)\n        return y\n    }\n"
    }.joined() + "}\n"

    private func aged(_ extra: Int, later: [Turn] = []) -> [Turn] {
        [("Read", ["file_path": "/s/Box.swift"], swift)] + later
            + (0..<extra).map { ("Bash", ["command": "echo \($0)"], "\($0)") }
    }

    func testSkeletonOnlyWhenOldUntouchedAndAggressive() {
        let folded = outputs(diet(anthropic(aged(15)), .anthropic, .aggressive).body)[0]
        XCTAssertTrue(folded.hasPrefix("[token-diet: /s/Box.swift folded"), folded)
        XCTAssertTrue(folded.contains("4:     func f0(_ x: Int) -> Int {") && folded.contains("1: import Foundation"))
        XCTAssertFalse(folded.contains("return y"))
        XCTAssertEqual(outputs(diet(anthropic(aged(15))).body)[0], swift)
        XCTAssertEqual(outputs(diet(anthropic(aged(5)), .anthropic, .aggressive).body)[0], swift)
        let edit: Turn = ("Edit", ["file_path": "/s/Box.swift"], "done")
        XCTAssertEqual(outputs(diet(anthropic(aged(15, later: [edit])), .anthropic, .aggressive).body)[0], swift)
        // A later identical read must not point at a folded copy.
        let reread = aged(15) + [("Read", ["file_path": "/s/Box.swift"], swift)]
        XCTAssertEqual(outputs(diet(anthropic(reread), .anthropic, .aggressive).body).last, swift)
    }

    func testCompressedPrefixIsStableAsConversationGrows() {
        let log = String(repeating: "line   \n\n\n\n", count: 30)
        var turns: [Turn] = []
        var previous = Data()
        for k in 0..<30 {
            turns.append(k % 3 == 0 ? ("Read", ["file_path": "/s/Box.swift"], swift) : ("Bash", ["command": "make"], log + "\(k % 5)"))
            let body = diet(anthropic(turns)).body
            if k > 0 { XCTAssertTrue(body.starts(with: previous.dropLast(2)), "turn \(k)") }
            previous = body
        }
    }

    func testSkeletonBoundaryBreaksPrefixOnlyOncePerStep() {
        var turns: [Turn] = [("Read", ["file_path": "/s/Box.swift"], swift)]
        var previous = Data()
        var breaks = 0
        for k in 0..<45 {
            turns.append(("Bash", ["command": "echo \(k)"], "\(k)"))
            let body = diet(anthropic(turns), .anthropic, .aggressive).body
            if k > 0, !body.starts(with: previous.dropLast(2)) { breaks += 1 }
            previous = body
        }
        XCTAssertEqual(breaks, 1)
    }

    func testRangedLockfileReadStaysIntact() {
        let lock = "lockfileVersion: '9.0'\n" + String(repeating: "  /a@1.0.0: {}\n", count: 300)
        XCTAssertEqual(one("Read", ["file_path": "/p/pnpm-lock.yaml", "offset": 1, "limit": 301], lock), lock)
        XCTAssertTrue(read("/p/pnpm-lock.yaml", lock).hasPrefix("[token-diet: lockfile"))
    }

    func testOpenAIChatResponsesAndGemini() {
        let log = "a   \nb\n\n\n\n\nc"
        let clean = "a\\nb\\n\\nc"
        let system = "\"system   \\n\\n\\n\\n\""
        let bodies: [(APIProvider, String)] = [
            (.openai, #"{"messages":[{"role":"system","content":S},{"role":"assistant","content":"x  ","tool_calls":[{"id":"c","type":"function","function":{"name":"bash","arguments":"{\"command\":\"make   \"}"}}]},{"role":"tool","tool_call_id":"c","content":R}]}"#),
            (.openai, #"{"instructions":S,"input":[{"type":"function_call","call_id":"c","name":"shell","arguments":"{\"command\":[\"bash\",\"-lc\",\"make\"]}"},{"type":"function_call_output","call_id":"c","output":R}]}"#),
            (.openai, #"{"input":[{"type":"local_shell_call","call_id":"c","action":{"type":"exec","command":["make"]}},{"type":"local_shell_call_output","call_id":"c","output":R}]}"#),
            (.openai, #"{"input":[{"type":"custom_tool_call","call_id":"c","name":"exec_command","input":"{\"cmd\":\"make\"}"},{"type":"custom_tool_call_output","call_id":"c","output":[{"type":"input_text","text":R}]}]}"#),
            (.gemini, #"{"systemInstruction":{"parts":[{"text":S}]},"contents":[{"role":"model","parts":[{"functionCall":{"name":"run_shell_command","args":{"command":"make"}}}]},{"role":"user","parts":[{"functionResponse":{"name":"run_shell_command","response":{"output":R,"code":0}}}]}]}"#),
        ]
        for (provider, template) in bodies {
            let body = template.replacingOccurrences(of: "S", with: system).replacingOccurrences(of: ":R", with: ":\"a   \\nb\\n\\n\\n\\n\\nc\"")
            let out = String(decoding: diet(Data(body.utf8), provider).body, as: UTF8.self)
            XCTAssertEqual(out, body.replacingOccurrences(of: "\"a   \\nb\\n\\n\\n\\n\\nc\"", with: "\"\(clean)\""), log)
        }
    }

    func testEverythingOutsideTheStringIsByteIdenticalAndEscapesSurvive() {
        let body = #"""
        {  "temperature": 1.50e0, "z":1,"a":[ ], "messages" : [{"role":"assistant","content":[{"type":"thinking","thinking":"t   ","signature":"s=="},{"type":"tool_use","name":"Bash","id":"1","input":{"command":"ls"}}]},
          {"role":"user","content":[{"type":"tool_result","tool_use_id":"1","content":[{"type":"text","text":"caf\u00e9 \ud83d\ude00 \"q\" \\ \u0001 日本   "},{"type":"image","source":{"data":"x   "}}]}]}] }
        """#
        let out = String(decoding: diet(Data(body.utf8)).body, as: UTF8.self)
        XCTAssertEqual(out, body.replacingOccurrences(of: #"caf\u00e9 \ud83d\ude00 \"q\" \\ \u0001 日本   "#,
                                                      with: #"café 😀 \"q\" \\ \u0001 日本"#))
    }

    func testMalformedInputIsReturnedUntouched() {
        let bad = ["", "{", "[1,]", #"{"a":1}x"#, #"{"a":"\q"}"#, #"{"a":01e}"#, String(repeating: "[", count: 100_000),
                   #"{"messages":"no"}"#, #"{"messages":[{"role":"user","content":[{"type":"tool_result","content":"\ud800   "}]}]}"#]
        for body in bad {
            for provider in APIProvider.allCases {
                XCTAssertEqual(diet(Data(body.utf8), provider, .aggressive).body, Data(body.utf8), String(body.prefix(50)))
            }
        }
        var invalid = anthropic([("Bash", ["command": "make"], "a   ")])
        invalid[invalid.lastIndex(of: UInt8(ascii: "a"))!] = 0xFF
        _ = diet(invalid)
    }

    func testIdempotentDeterministicBypassAndHunkLimits() {
        let big = String(repeating: "\u{1b}[1mrow\u{1b}[0m   \n", count: 3000)
        let body = anthropic((0..<60).map { ("Bash", ["command": "make \($0)"], big + "\($0)") })
        let first = diet(body, .anthropic, .aggressive)
        XCTAssertEqual(diet(body, .anthropic, .aggressive).body, first.body)
        XCTAssertEqual(diet(first.body, .anthropic, .aggressive).body, first.body)
        XCTAssertEqual(first.report.hunks.count, 40)
        for hunk in first.report.hunks {
            XCTAssertLessThanOrEqual(hunk.lines.count, 80)
            XCTAssertLessThanOrEqual(hunk.lines.reduce(0) { $0 + $1.text.utf8.count }, 8 * 1024)
        }
        let bypass = CompressionEngine().compress(body: body, provider: .anthropic, settings: .init(bypassMode: true))
        XCTAssertEqual(bypass.body, body)
        XCTAssertEqual(bypass.report.savedTokens, 0)
    }

    func testOneMegabyteUnder50ms() {
        var turns: [Turn] = []
        for i in 0..<28 {
            turns.append(("Read", ["file_path": "/s/F\(i).swift"], String(repeating: swift, count: 6) + "\(i)"))
            turns.append(("Bash", ["command": "cargo test"], String(repeating: "test a::b ... ok\ncompiling thing   \n    at x (/node_modules/y.js:1:2)\n", count: 260) + "\(i)"))
        }
        let body = anthropic(turns)
        XCTAssertGreaterThan(body.count, 1_000_000)
        let times = (0..<15).map { _ in diet(body, .anthropic, .aggressive).report.durationMs }.sorted()
        print("PERF bytes=\(body.count) minMs=\(times[0]) medianMs=\(times[7])")
        #if !DEBUG
        // Fastest run: the budget is about the code, not about what else the machine is doing.
        XCTAssertLessThan(times[0], 50)
        #endif
    }
}
