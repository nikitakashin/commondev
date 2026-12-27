import Foundation

/// How much of a conversation may be sent to the model before older messages are summarized.
public struct ContextBudget: Equatable, Sendable {
    /// Input tokens, including instructions and tool descriptions.
    public let tokens: Int
    /// Measured on real answers where possible: the tokenizer is unknown, and text differs.
    public private(set) var bytesPerToken: Double

    public init(tokens: Int, bytesPerToken: Double? = nil) {
        self.tokens = max(1, tokens)
        self.bytesPerToken = Self.plausible(bytesPerToken ?? 3)
    }

    public func bytes(reserving other: Int = 0) -> Int { max(1024, Int(Double(tokens) * bytesPerToken) - other) }

    mutating func measure(bytes: Int, tokens: Int) {
        guard bytes > 0, tokens > 0 else { return }
        bytesPerToken = Self.plausible(Double(bytes) / Double(tokens) * 0.97)
    }

    private static func plausible(_ value: Double) -> Double { value.isFinite ? min(max(1.2, value), 6) : 3 }
}

/// A server's refusal to accept a conversation of this size.
struct ContextOverflow {
    /// The size the server named, if any.
    let limit: Int?

    init?(_ error: Error) {
        let text: String
        var tooLarge = false
        switch error {
        case let OpenAIClientError.http(status, body):
            // These answers can mention token limits too, but a shorter request does not help.
            guard ![401, 402, 403, 429].contains(status) else { return nil }
            text = body.lowercased()
            tooLarge = status == 413
        case let OpenAIClientError.provider(message): text = message.lowercased()
        default: return nil
        }
        let signs = ["context_length", "context length", "context window", "context_window", "context size", "context_size",
                     "maximum context", "prompt is too long", "input is too long", "too many tokens", "input token count",
                     "maximum number of tokens", "reduce the length", "request too large", "prompt too long"]
        guard tooLarge || signs.contains(where: text.contains) else { return nil }
        limit = Self.limit(in: text)
    }

    private static func limit(in text: String) -> Int? {
        for pattern in [#"> ?([0-9][0-9,_]*) maximum"#, #"(?:maximum|context (?:length|window|size))[^0-9]{0,40}([0-9][0-9,_]*)"#] {
            guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text),
                  let value = Int(text[range].filter(\.isNumber)), value >= 1_000 else { continue }
            return value
        }
        return nil
    }
}
