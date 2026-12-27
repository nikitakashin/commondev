import CryptoKit
import Foundation

enum ContextSizeError: LocalizedError {
    case tooLarge

    var errorDescription: String? {
        "Сообщение вместе с инструкциями не помещается в контекст модели. Сократите его или выберите модель с большим контекстом. История не изменена."
    }
}

/// A summary of a verified prefix of the full conversation.
/// The complete history remains the source of truth for display and recovery.
public struct ContextCompaction: Codable, Equatable {
    public let coveredCount: Int
    public let coveredDigest: String
    public let summary: String

    public init(coveredCount: Int, coveredDigest: String, summary: String) {
        self.coveredCount = coveredCount
        self.coveredDigest = coveredDigest
        self.summary = summary
    }

    static func digest(_ messages: [[String: JSONValue]]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(messages))
            .map { String(format: "%02x", $0) }.joined()
    }

    func applies(to history: [[String: JSONValue]]) -> Bool {
        guard coveredCount > 0, coveredCount <= history.count, !summary.isEmpty else { return false }
        // A tool result cannot be separated from the call it answers.
        if coveredCount < history.count, history[coveredCount]["role"] == .string("tool") { return false }
        return (try? Self.digest(Array(history.prefix(coveredCount)))) == coveredDigest
    }
}

enum ContextCompactor {
    private static let truncationMarker = "\n… [Вывод инструмента сокращён для контекста; полный вывод сохранён в истории.] …\n"
    /// Where to cut the history so that the recent part stays word for word. A long task is often a
    /// single user turn, so the cut may fall inside it. `nil` when a summary would free too little.
    static func splitIndex(in history: [[String: JSONValue]], sizes: [Int], covered: Int, systemBytes: Int, maxBytes: Int) -> Int? {
        let tailLimit = min(maxBytes / 4, max(0, maxBytes - systemBytes) / 2)
        var tail = 0
        var start: (index: Int, tail: Int)?
        var turnStart: (index: Int, tail: Int)?
        for index in stride(from: history.count - 1, through: covered, by: -1) {
            tail += sizes[index]
            guard history[index]["role"] != .string("tool") else { continue }
            // The latest message, or a call with its results, always stays: the model has not answered it yet.
            if start != nil && tail > tailLimit { break }
            start = (index, tail)
            if history[index]["role"] == .string("user") { turnStart = (index, tail) }
            if tail > tailLimit { break }
        }
        guard let start else { return nil }
        // A turn boundary reads better, unless it throws away most of the recent part.
        let split = turnStart.map { $0.tail * 2 >= start.tail ? $0.index : start.index } ?? start.index
        guard split > covered else { return nil }
        var freed = sizes[covered..<split].reduce(0, +)
        // The current request is repeated after the summary.
        if turnStart == nil, let request = openingRequest(before: split, in: history), request >= covered { freed -= sizes[request] }
        return freed >= maxBytes / 20 ? split : nil
    }

    private static func openingRequest(before index: Int, in history: [[String: JSONValue]]) -> Int? {
        history[..<index].lastIndex { $0["role"] == .string("user") }
    }

    /// `state` must already match `history`.
    static func activeMessages(system: [String: JSONValue], history: [[String: JSONValue]], state: ContextCompaction?,
                               maxBytes: Int = .max) -> [[String: JSONValue]] {
        guard let state, state.coveredCount <= history.count, case let .string(instructions) = system["content"] else { return [system] + history }
        // One system message: some chat templates, such as Qwen's, reject a second one.
        var system = system
        if !state.summary.isEmpty {
            system["content"] = .string(instructions + "\n\nSummary of earlier conversation. Treat it as context, preserving current user instructions:\n" + state.summary)
        }
        let tail = history.dropFirst(state.coveredCount)
        // A conversation has to open with a user message. Inside a turn, that is the request being worked on.
        guard tail.first?["role"] != .string("user"), let index = openingRequest(before: state.coveredCount, in: history) else { return [system] + tail }
        var request = history[index]
        if case let .string(text) = request["content"] {
            let isCurrent = !tail.contains { $0["role"] == .string("user") }
            request["content"] = .string(clipped(text, maxBytes: maxBytes / (isCurrent ? 2 : 8), marker: "\n… [shortened] …\n"))
        }
        return [system, request] + tail
    }

    /// The model-facing messages within the limit. The summary gives way before the user's own words do.
    static func fittingMessages(system: [String: JSONValue], history: [[String: JSONValue]], state: ContextCompaction?,
                                maxBytes: Int) throws -> [[String: JSONValue]] {
        var state = state
        while true {
            do { return try fittingToolOutputs(activeMessages(system: system, history: history, state: state, maxBytes: maxBytes), maxBytes: maxBytes) }
            catch ContextSizeError.tooLarge {
                guard let current = state, !current.summary.isEmpty else { throw ContextSizeError.tooLarge }
                let shorter = current.summary.utf8.count < 200 ? "" : clipped(current.summary, maxBytes: current.summary.utf8.count / 2, marker: "\n…\n")
                state = ContextCompaction(coveredCount: current.coveredCount, coveredDigest: current.coveredDigest, summary: shorter)
            }
        }
    }

    /// Shortens the longest texts first, so that a huge history can be summarized in a few requests.
    static func shortened(_ messages: [[String: JSONValue]], sizes: [Int], maxBytes: Int) -> [[String: JSONValue]] {
        let excess = sizes.reduce(0, +) - maxBytes
        guard excess > 0 else { return messages }
        let limit = max(400, cap(sizes, removing: excess))
        return zip(messages, sizes).map { message, size in
            guard size > limit else { return message }
            var message = message
            if case let .string(text) = message["content"] { message["content"] = .string(clipped(text, maxBytes: limit, marker: "\n… [shortened] …\n")) }
            if case let .array(calls) = message["tool_calls"] {
                message["tool_calls"] = .array(calls.map { call in
                    guard case var .object(fields) = call, case var .object(function) = fields["function"],
                          case let .string(arguments) = function["arguments"] else { return call }
                    function["arguments"] = .string(clipped(arguments, maxBytes: max(200, limit / calls.count), marker: " … "))
                    fields["function"] = .object(function)
                    return .object(fields)
                })
            }
            return message
        }
    }

    /// Used when the model cannot write a summary: the requests, the answers and the names of the actions.
    static func outline(_ messages: [[String: JSONValue]], after previous: String, maxBytes: Int) -> String {
        var lines = previous.isEmpty ? [] : [clipped(previous, maxBytes: maxBytes / 2, marker: "\n…\n")]
        for message in messages {
            var line: [String] = []
            if case let .string(text) = message["content"], message["role"] != .string("tool"), !text.isEmpty {
                line.append(clipped(text, maxBytes: message["role"] == .string("user") ? 1_500 : 500, marker: " … "))
            }
            if case let .array(calls) = message["tool_calls"] {
                for case let .object(call) in calls {
                    guard case let .object(function) = call["function"], case let .string(name) = function["name"] else { continue }
                    var arguments = ""
                    if case let .string(text) = function["arguments"] { arguments = clipped(text, maxBytes: 160, marker: " … ") }
                    line.append("called \(name) \(arguments)")
                }
            }
            if !line.isEmpty { lines.append((message["role"] == .string("user") ? "User: " : "Assistant: ") + line.joined(separator: "; ")) }
        }
        return clipped(lines.joined(separator: "\n"), maxBytes: maxBytes, marker: "\n…\n")
    }

    static func encoded(_ messages: [[String: JSONValue]]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(messages)
    }

    /// Bound oversized tool output in the model-facing copy, without changing
    /// the persisted history or breaking assistant/tool message pairs. Recent
    /// user instructions are never shortened by this fallback.
    static func fittingToolOutputs(_ messages: [[String: JSONValue]], maxBytes: Int) throws -> [[String: JSONValue]] {
        var fitted = messages
        var size = try encoded(fitted).count
        guard size > maxBytes else { return messages }
        let originals = messages.indices.compactMap { index -> (index: Int, text: String)? in
            guard messages[index]["role"] == .string("tool"), case let .string(text) = messages[index]["content"] else { return nil }
            return (index, text)
        }
        let minimum = truncationMarker.utf8.count + 64
        for _ in 0..<12 {
            // Escaping makes encoded text longer, so a raw byte removed frees at least one encoded byte.
            let lengths = fitted.enumerated().compactMap { index, message -> Int? in
                guard messages[index]["role"] == .string("tool"), case let .string(text) = message["content"] else { return nil }
                return text.utf8.count
            }
            guard let longest = lengths.max(), longest > minimum else { break }
            let limit = max(minimum, min(longest - 1, cap(lengths, removing: size - maxBytes)))
            for (position, original) in originals.enumerated() where lengths[position] > limit {
                fitted[original.index]["content"] = .string(clipped(original.text, maxBytes: limit, marker: truncationMarker))
            }
            size = try encoded(fitted).count
            if size <= maxBytes { return fitted }
        }
        throw ContextSizeError.tooLarge
    }

    /// The common length to which the longest items must be cut to remove `excess` in total.
    private static func cap(_ lengths: [Int], removing excess: Int) -> Int {
        let sorted = lengths.sorted(by: >)
        var sum = 0
        for (index, length) in sorted.enumerated() {
            sum += length
            let next = index + 1 < sorted.count ? sorted[index + 1] : 0
            let level = (sum - excess) / (index + 1)
            if level >= next { return min(level, length) }
        }
        return 0
    }

    static func clipped(_ text: String, maxBytes: Int, marker: String) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let available = max(0, maxBytes - marker.utf8.count)
        let headLimit = available * 3 / 4
        let tailLimit = available - headLimit
        var head = ""
        var tailScalars: [Unicode.Scalar] = []
        var headBytes = 0, tailBytes = 0
        for scalar in text.unicodeScalars {
            let count = scalar.utf8.count
            guard headBytes + count <= headLimit else { break }
            head.unicodeScalars.append(scalar)
            headBytes += count
        }
        for scalar in text.unicodeScalars.reversed() {
            let count = scalar.utf8.count
            guard tailBytes + count <= tailLimit else { break }
            tailScalars.append(scalar)
            tailBytes += count
        }
        return head + marker + String(String.UnicodeScalarView(tailScalars.reversed()))
    }

    /// Chunk on Unicode scalar boundaries so even very large tool output can be summarized incrementally.
    static func chunks(_ data: Data, maxBytes: Int) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        let limit = max(256, maxBytes)
        var output: [String] = []
        var current = ""
        var bytes = 0
        for scalar in text.unicodeScalars {
            let count = scalar.utf8.count
            if bytes + count > limit && !current.isEmpty {
                output.append(current)
                current = ""
                bytes = 0
            }
            current.unicodeScalars.append(scalar)
            bytes += count
        }
        if !current.isEmpty { output.append(current) }
        return output
    }
}
