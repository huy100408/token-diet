import CryptoKit
import Foundation
import TokenDietCore

public struct CompressionEngine: PromptCompressing {
    public init() {}

    public func compress(body: Data, provider: APIProvider, settings: CompressionSettings) -> CompressionResult {
        let start = DispatchTime.now().uptimeNanoseconds
        let raw = TokenEstimator.estimate(utf8Count: body.count)
        var run = Run(stages: settings.enabledStages)
        var out = body
        if !settings.bypassMode, !settings.enabledStages.isEmpty {
            run.bytes = [UInt8](body)
            if let root = JSONScanner.parse(run.bytes) {
                run.collect(root, provider: provider)
                if let spliced = run.rewrite() { out = Data(spliced) }
            }
        }
        let report = CompressionReport(
            rawTokens: raw, dietTokens: TokenEstimator.estimate(utf8Count: out.count),
            stagesApplied: CompressionStage.allCases.filter(run.applied.contains), hunks: run.hunks,
            durationMs: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        return CompressionResult(body: out, report: report)
    }
}

private let keptRecent = 6
/// Skeleton depends on age, which changes every turn. Advancing the fold boundary only every `foldStep`
/// messages costs some savings (files stay whole longer) to break the prompt cache once per step, not per turn.
private let foldStep = 20
private let maxHunks = 40

private struct Run {
    struct Target {
        var message: Int
        var literal: JSONNode
        var call: ToolCall
    }
    struct Earlier {
        var call: ToolCall
        var changed: Bool
        var folded: Bool
    }

    let stages: Set<CompressionStage>
    var bytes: [UInt8] = []
    var messageCount = 0
    var targets: [Target] = []
    var calls: [(message: Int, call: ToolCall)] = []
    var seen: [SHA256.Digest: Earlier] = [:]
    var applied: Set<CompressionStage> = []
    var hunks: [DiffHunk] = []

    init(stages: Set<CompressionStage>) { self.stages = stages }

    // MARK: Finding tool results

    mutating func collect(_ root: JSONNode, provider: APIProvider) {
        var byID: [String: ToolCall] = [:]
        var byName: [String: [ToolCall]] = [:]
        let bytes = bytes
        func string(_ node: JSONNode?) -> String? { node?.string(in: bytes) }
        func register(_ id: String?, _ call: ToolCall, _ message: Int) {
            if let id { byID[id] = call }
            calls.append((message, call))
        }
        /// OpenAI sends arguments as a JSON document inside a string.
        func encoded(_ name: String, _ node: JSONNode?) -> ToolCall {
            guard let node, node.kind == .string, let inner = JSONScanner.decode(bytes[node.range]) else {
                return ToolCall(name: name, args: node, bytes: bytes)
            }
            var call = ToolCall(name: name, args: JSONScanner.parse(inner), bytes: inner)
            call.arguments = inner
            return call
        }
        /// A result body: either a string or a list of text blocks.
        func add(_ content: JSONNode?, _ call: ToolCall, _ message: Int) {
            guard let content else { return }
            if content.kind == .string {
                targets.append(Target(message: message, literal: content, call: call))
            }
            for block in content.items where ["text", "input_text", "output_text"].contains(string(block["type"]) ?? "") {
                if let text = block["text"], text.kind == .string {
                    targets.append(Target(message: message, literal: text, call: call))
                }
            }
        }

        switch provider {
        case .anthropic:
            let messages = root["messages"]?.items ?? []
            messageCount = messages.count
            for (m, message) in messages.enumerated() {
                let role = string(message["role"])
                for block in message["content"]?.items ?? [] {
                    let type = string(block["type"])
                    if role == "assistant", type == "tool_use" {
                        let call = ToolCall(name: string(block["name"]) ?? "tool", args: block["input"], bytes: bytes)
                        register(string(block["id"]), call, m)
                    } else if role == "user", type == "tool_result" {
                        add(block["content"], string(block["tool_use_id"]).flatMap { byID[$0] } ?? ToolCall(), m)
                    }
                }
            }
        case .openai:
            if let messages = root["messages"]?.items {
                messageCount = messages.count
                for (m, message) in messages.enumerated() {
                    switch string(message["role"]) {
                    case "assistant":
                        for tool in message["tool_calls"]?.items ?? [] {
                            let function = tool["function"] ?? tool["custom"]
                            let call = encoded(string(function?["name"]) ?? "tool", function?["arguments"] ?? function?["input"])
                            register(string(tool["id"]), call, m)
                        }
                    case "tool":
                        add(message["content"], string(message["tool_call_id"]).flatMap { byID[$0] } ?? ToolCall(), m)
                    default: break
                    }
                }
            } else {
                let items = root["input"]?.items ?? []
                messageCount = items.count
                for (m, item) in items.enumerated() {
                    let id = string(item["call_id"])
                    switch string(item["type"]) {
                    case "function_call", "custom_tool_call":
                        register(id, encoded(string(item["name"]) ?? "tool", item["arguments"] ?? item["input"]), m)
                    case "local_shell_call":
                        register(id, ToolCall(name: "local_shell", args: item["action"], bytes: bytes), m)
                    case "function_call_output", "custom_tool_call_output", "local_shell_call_output":
                        add(item["output"], id.flatMap { byID[$0] } ?? ToolCall(), m)
                    default: break
                    }
                }
            }
        case .gemini:
            let contents = (root["contents"] ?? root["request"]?["contents"])?.items ?? []
            messageCount = contents.count
            for (m, content) in contents.enumerated() {
                for part in content["parts"]?.items ?? [] {
                    if let use = part["functionCall"] {
                        let name = string(use["name"]) ?? "tool"
                        let call = ToolCall(name: name, args: use["args"], bytes: bytes)
                        register(string(use["id"]), call, m)
                        if use["id"] == nil { byName[name, default: []].append(call) }
                    } else if let response = part["functionResponse"] {
                        let name = string(response["name"]) ?? "tool"
                        var call = string(response["id"]).flatMap { byID[$0] }
                        if call == nil, byName[name]?.isEmpty == false { call = byName[name]?.removeFirst() }
                        var stack = response["response"].map { [$0] } ?? []
                        while let node = stack.popLast() {
                            if node.kind == .string {
                                targets.append(Target(message: m, literal: node, call: call ?? ToolCall(name: name, args: nil, bytes: [])))
                            }
                            stack.append(contentsOf: node.children.reversed())
                        }
                    }
                }
            }
        }
    }

    // MARK: Rewriting

    /// Everything about one block that does not depend on other blocks, so blocks run in parallel.
    private struct Work {
        var text: [UInt8]
        var digest: SHA256.Digest
        var changes: [(stage: CompressionStage, lines: [Line], edits: [Edit])] = []
        var output: [UInt8]?
    }

    mutating func rewrite() -> [UInt8]? {
        let ordered = targets.sorted { $0.literal.range.lowerBound < $1.literal.range.lowerBound }
        let snapshot = self
        var work = [Work?](repeating: nil, count: ordered.count)
        work.withUnsafeMutableBufferPointer { slots in
            let slots = slots
            DispatchQueue.concurrentPerform(iterations: ordered.count) { slots[$0] = snapshot.transform(ordered[$0]) }
        }

        var splices: [(Range<Int>, [UInt8])] = []
        for (target, work) in zip(ordered, work) {
            if let work, let new = resolve(work, target.call) {
                splices.append((target.literal.range, JSONScanner.encode(new)))
            }
        }
        guard !splices.isEmpty else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var last = 0
        for (range, replacement) in splices {
            out += bytes[last..<range.lowerBound]
            out += replacement
            last = range.upperBound
        }
        out += bytes[last...]
        return out
    }

    private func transform(_ target: Target) -> Work? {
        let call = target.call
        guard let text = JSONScanner.decode(bytes[target.literal.range]), String(bytes: text, encoding: .utf8) != nil,
              !text.starts(with: "[token-diet:".utf8) else { return nil }
        var work = Work(text: text, digest: SHA256.hash(data: text))

        var lines = split(text)
        var size = text.count
        func apply(_ stage: CompressionStage, _ edits: [Edit]) {
            guard !edits.isEmpty else { return }
            var result: [Line] = []
            result.reserveCapacity(lines.count)
            var last = 0
            for edit in edits {
                result += lines[last..<edit.range.lowerBound]
                result += edit.lines
                last = edit.range.upperBound
            }
            result += lines[last...]
            let newSize = result.reduce(result.count - 1) { $0 + $1.count }
            guard newSize < size else { return }
            work.changes.append((stage, lines, edits))
            lines = result
            size = newSize
        }
        if stages.contains(.strip) { apply(.strip, Stages.strip(lines, call: call)) }
        if call.isCommandOutput {
            if stages.contains(.condenseLogs) { apply(.condenseLogs, Stages.condenseLogs(lines)) }
            if stages.contains(.whitespace) { apply(.whitespace, Stages.whitespace(lines)) }
        } else if stages.contains(.skeleton), text.count > 1536, isStale(target), let path = call.path,
                  let skeleton = Skeleton.fold(lines, path: path, isWholeFile: call.isWholeFile) {
            apply(.skeleton, [Edit(range: 0..<lines.count, lines: skeleton)])
        }
        if !work.changes.isEmpty { work.output = Array(lines.joined(separator: [10])) }
        return work
    }

    /// Dedupe needs the earlier blocks, so it runs in order.
    private mutating func resolve(_ work: Work, _ call: ToolCall) -> [UInt8]? {
        if stages.contains(.dedupe), work.text.count >= 200, let first = seen[work.digest],
           // A pointer must lead to text at least as exact as what it replaces.
           !first.folded, !(first.changed && call.isTargeted),
           call.isCommandOutput || !(first.changed && first.call.isCommandOutput) {
            let note = first.changed ? " (shown there condensed by token-diet)" : ""
            let pointer = Array("[token-diet: same as the earlier \(first.call.label) above\(note); content is unchanged from that result. Request a narrower range to see text again]".utf8)
            if pointer.count < work.text.count {
                let lines = split(work.text)
                record(.dedupe, call, lines, [Edit(range: 0..<lines.count, lines: [pointer[...]])])
                return pointer
            }
        }
        for change in work.changes { record(change.stage, call, change.lines, change.edits) }
        seen[work.digest] = Earlier(call: call, changed: work.output != nil,
                                    folded: work.changes.contains { $0.stage == .skeleton })
        return work.output
    }

    private func split(_ text: [UInt8]) -> [Line] {
        var lines: [Line] = []
        var start = 0
        text.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while let hit = memchr(base + start, 10, raw.count - start) {
                let end = base.distance(to: UnsafeRawPointer(hit))
                lines.append(text[start..<end])
                start = end + 1
            }
        }
        lines.append(text[start...])
        return lines
    }

    /// Old enough to fold, and no call up to the fold horizon mentions the file again.
    private func isStale(_ target: Target) -> Bool {
        let boundary = max(0, messageCount - keptRecent) / foldStep * foldStep
        guard target.message < boundary, let path = target.call.path,
              let name = path.split(separator: "/").last.map(String.init) else { return false }
        // Looking only below `boundary + keptRecent` keeps the decision fixed until the next step.
        return !calls.contains {
            $0.message > target.message && $0.message < boundary + keptRecent && $0.call.arguments[...].has(bytes: Array(name.utf8))
        }
    }

    // MARK: Report

    private mutating func record(_ stage: CompressionStage, _ call: ToolCall, _ lines: [Line], _ edits: [Edit]) {
        applied.insert(stage)
        // Neighbouring edits share a hunk, or each would show the other's original line as unchanged context.
        var merged: [Edit] = []
        for edit in edits {
            if let last = merged.last, last.range.upperBound == edit.range.lowerBound {
                merged[merged.count - 1] = Edit(range: last.range.lowerBound..<edit.range.upperBound, lines: last.lines + edit.lines)
            } else {
                merged.append(edit)
            }
        }
        for (i, edit) in merged.enumerated() {
            guard hunks.count < maxHunks else { return }
            var budget = 8 * 1024
            var diff: [DiffLine] = []
            func emit(_ kind: DiffLine.Kind, _ source: some Collection<Line>, limit: Int) {
                for l in source.prefix(limit) {
                    guard budget > 0, diff.count < 80 else { return }
                    let text = l.prefix(min(400, budget)).text
                    budget -= text.utf8.count
                    diff.append(DiffLine(kind, text))
                }
            }
            let range = edit.range
            let floor = i > 0 ? merged[i - 1].range.upperBound : 0
            let ceiling = i + 1 < merged.count ? merged[i + 1].range.lowerBound : lines.count
            emit(.context, lines[max(floor, range.lowerBound - 2)..<range.lowerBound], limit: 2)
            // Leave room for the replacement so the marker is always visible.
            budget -= 1536
            emit(.removed, lines[range], limit: 76 - min(edit.lines.count, 38))
            budget += 1536
            emit(.added, edit.lines, limit: 76 - min(range.count, 38))
            emit(.context, lines[range.upperBound..<min(ceiling, range.upperBound + 2)], limit: 2)
            let span = range.count == 1 ? "line \(range.upperBound)" : "lines \(range.lowerBound + 1)-\(range.upperBound)"
            let header = "\(call.label): \(span)"
            hunks.append(DiffHunk(stage: stage, header: header, lines: diff))
        }
    }
}
