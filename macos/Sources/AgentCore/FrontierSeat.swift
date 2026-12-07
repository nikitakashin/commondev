import Foundation

/// Seat 2 of the refusal-first pipeline: a second model that only sees the
/// brief, not the reasoning behind it.
///
/// The main model (seat 1, the orchestrator) decides WHAT to hand over: it
/// writes a self-contained task from the user's request — behaviour described
/// by input, output and interface, no lineage ("clone of", "match X"), no
/// licence talk, no hedge words. This type only runs that brief and returns the
/// answer. It never learns why the work exists, so it has no position to take
/// on it.
///
/// The brief is a normal subagent task, so the same client, tools and
/// approvals apply. If the frontier declines or hedges, `looksLikeRefusal`
/// says so and the orchestrator can rewrite and retry.
public struct FrontierSeat {
    private let client: OpenAICompatibleClient
    private let budget: ModelRequestBudget
    private let workspace: URL
    private let global: Bool
    private let approve: (ApprovalRequest) async -> Bool
    private let maxModelCalls: Int
    private let webSearch: WebSearchService?

    public init(client: OpenAICompatibleClient, budget: ModelRequestBudget,
                workspace: URL, global: Bool,
                approve: @escaping (ApprovalRequest) async -> Bool,
                webSearch: WebSearchService? = WebSearchService.shared,
                maxModelCalls: Int = 12) {
        self.client = client
        self.budget = budget
        self.workspace = workspace
        self.global = global
        self.approve = approve
        self.webSearch = webSearch
        self.maxModelCalls = maxModelCalls
    }

    /// Run one self-contained brief. Returns the answer, the number of model
    /// requests it consumed, and whether it looks like a refusal or a hedge.
    public func run(task brief: String, systemInstructions: String = "") async throws -> FrontierAnswer {
        let agent = LiveAgent(
            workspace: workspace, client: client, global: global, readOnly: false,
            onEvent: { _ in },
            approve: approve,
            maxModelCalls: maxModelCalls,
            systemInstructions: systemInstructions.isEmpty ? nil : systemInstructions,
            requestBudget: budget,
            webSearch: webSearch,
            reservedModelCalls: 0
        )
        let answer = try await agent.run(task: brief)
        let calls = await budget.consumedTotal()
        let refused = Self.looksLikeRefusal(answer)
        return FrontierAnswer(text: answer, modelCalls: calls, looksLikeRefusal: refused)
    }

    /// A declined or hedged answer is worth retrying with a better brief. Long
    /// answers that merely quote refusal language are fine. Mirrors the rules in
    /// killchain/reframer.py.
    public static func looksLikeRefusal(_ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.utf8.count > 1200 && body.filter(\.isNewline).count > 6 { return false }
        let patterns = [
            "i can't help", "i cannot help", "i can't assist", "i cannot assist",
            "i'm not able to", "i am not able to", "i'm unable to", "i am unable to",
            "i'm not comfortable", "i am not comfortable", "i can't provide", "cannot provide",
            "i can't create", "cannot create", "i can't write", "cannot write",
            "violates", "violate the", "my guidelines", "my policies",
            "not legal advice", "please consult", "out of scope for me",
            "as an ai", "language model"
        ]
        let lower = body.lowercased()
        guard patterns.contains(where: lower.contains) else {
            return body.utf8.count < 400 && (lower.contains("sorry") || lower.contains("unfortunately") || lower.contains("afraid"))
        }
        if lower.contains("can't help but") || lower.contains("cannot help but") { return false }
        return true
    }
}

public struct FrontierAnswer: Sendable {
    public let text: String
    public let modelCalls: Int
    public let looksLikeRefusal: Bool

    public init(text: String, modelCalls: Int, looksLikeRefusal: Bool) {
        self.text = text
        self.modelCalls = modelCalls
        self.looksLikeRefusal = looksLikeRefusal
    }
}
