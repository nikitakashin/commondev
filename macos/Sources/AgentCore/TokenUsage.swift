import Foundation

/// Token counts a server reported for one completed request.
public struct TokenUsage: Equatable, Sendable {
    /// All input tokens, including the cached ones.
    public let promptTokens: Int
    public let completionTokens: Int
    /// `nil` when the server does not say whether it used a cache.
    public let cachedTokens: Int?
    public let cacheWriteTokens: Int?
    /// The charge as reported. Its currency depends on the server.
    public let cost: Double?

    public init(promptTokens: Int, completionTokens: Int, cachedTokens: Int? = nil, cacheWriteTokens: Int? = nil, cost: Double? = nil) {
        self.promptTokens = max(0, promptTokens)
        self.completionTokens = max(0, completionTokens)
        self.cachedTokens = cachedTokens.map { min(max(0, $0), max(0, promptTokens)) }
        self.cacheWriteTokens = cacheWriteTokens.map { max(0, $0) }
        self.cost = cost.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    /// Unknown or malformed fields are ignored: statistics must never fail a finished answer.
    init?(json: JSONValue?) {
        guard case let .object(fields) = json, let prompt = Self.number(fields["prompt_tokens"]) else { return nil }
        var details: [String: JSONValue] = [:]
        if case let .object(value) = fields["prompt_tokens_details"] { details = value }
        let cached = details["cached_tokens"] ?? fields["cache_read_input_tokens"] ?? fields["prompt_cache_hit_tokens"]
        let written = details["cache_write_tokens"] ?? fields["cache_creation_input_tokens"]
        self.init(promptTokens: Self.count(prompt), completionTokens: Self.count(Self.number(fields["completion_tokens"]) ?? 0),
                  cachedTokens: Self.number(cached).map(Self.count), cacheWriteTokens: Self.number(written).map(Self.count),
                  cost: Self.number(fields["cost"]))
    }

    private static func count(_ value: Double) -> Int { Int(min(max(0, value), 1e15)) }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case let .number(number): return number.isFinite ? number : nil
        case let .string(text): return Double(text).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }
}

/// What filled the model's context in one request of the main agent.
public struct ContextBreakdown: Codable, Equatable, Sendable {
    /// Encoded size of each part, in bytes.
    public var instructions = 0
    public var tools = 0
    public var summary = 0
    public var user = 0
    public var assistant = 0
    public var toolResults = 0
    /// Input tokens the server counted. `nil` when it did not report them.
    public var promptTokens: Int?

    public init() {}

    init(messages: [[String: JSONValue]], tools: [[String: JSONValue]], instructionBytes: Int) throws {
        for message in messages {
            let size = try ContextCompactor.encoded([message]).count
            switch message["role"] {
            case .string("system"):
                // The summary is part of the system message.
                instructions += min(size, instructionBytes)
                summary += max(0, size - instructionBytes)
            case .string("user"): user += size
            case .string("tool"): toolResults += size
            default: assistant += size
            }
        }
        self.tools = tools.isEmpty ? 0 : try ContextCompactor.encoded(tools).count
    }

    public var totalBytes: Int { instructions + tools + summary + user + assistant + toolResults }
    /// Falls back to a rough size-based estimate.
    public var totalTokens: Int { promptTokens ?? Int(Double(totalBytes) / 3.5) }
    /// For a new request, before the server counts it.
    public var bytesPerToken: Double? { promptTokens.flatMap { $0 > 0 && totalBytes > 0 ? Double(totalBytes) / Double($0) : nil } }

    /// Servers count only the total, so each part gets a share proportional to its size.
    public func tokens(ofBytes bytes: Int) -> Int {
        totalBytes > 0 ? Int((Double(totalTokens) * Double(bytes) / Double(totalBytes)).rounded()) : 0
    }
}
