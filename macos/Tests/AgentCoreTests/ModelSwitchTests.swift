import Foundation
import XCTest
@testable import AgentCore

/// A chat grown on a large model continues on a server that really enforces a smaller window.
final class ModelSwitchTests: XCTestCase {
    private func agent(_ budget: ContextBudget, calls: Int = 15, capture: SwitchCapture) -> LiveAgent {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WindowProtocol.self]
        let client = OpenAICompatibleClient(endpoint: URL(string: "https://window.test/chat")!, model: "small",
                                            session: URLSession(configuration: configuration))
        return LiveAgent(workspace: FileManager.default.temporaryDirectory, client: client,
                         onEvent: { event in
            switch event {
            case .conversation(let messages): await capture.set(history: messages)
            case .context(let context): await capture.set(context: context)
            default: break
            }
        }, approve: { _ in false }, maxModelCalls: calls, contextBudget: budget, onCompaction: { await capture.set(state: $0) })
    }

    /// One request followed by many tool calls, as in a real long task.
    private func longTask(calls: Int, output: Int) -> [[String: JSONValue]] {
        var history: [[String: JSONValue]] = [["role": .string("user"), "content": .string("ORIGINAL REQUEST")]]
        for index in 0..<calls {
            history.append(["role": .string("assistant"), "content": .null, "tool_calls": .array([.object([
                "id": .string("call-\(index)"), "type": .string("function"),
                "function": .object(["name": .string("read_file"), "arguments": .string(#"{"path":"\#(index).txt"}"#)])
            ])])])
            history.append(["role": .string("tool"), "tool_call_id": .string("call-\(index)"),
                            "content": .string(String(repeating: "строка \"кода\"\n", count: output / 24))])
        }
        history.append(["role": .string("assistant"), "content": .string("LAST ANSWER")])
        return history
    }

    private func checkRequests(file: StaticString = #filePath, line: UInt = #line) throws {
        for body in WindowProtocol.accepted {
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try XCTUnwrap(root["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.filter { $0["role"] as? String == "system" }.count, 1, file: file, line: line)
            XCTAssertEqual(messages[1]["role"] as? String, "user", file: file, line: line)
            var open = Set<String>()
            for message in messages {
                if message["role"] as? String == "tool" {
                    XCTAssertNotNil(open.remove(message["tool_call_id"] as? String ?? ""), "A result lost its call", file: file, line: line)
                } else {
                    XCTAssertTrue(open.isEmpty, "A call lost its result", file: file, line: line)
                    open = Set((message["tool_calls"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
                }
            }
            XCTAssertTrue(open.isEmpty, file: file, line: line)
        }
    }

    func testHugeSingleTaskContinuesOnASmallerModel() async throws {
        WindowProtocol.reset(window: 60_000)
        let history = longTask(calls: 300, output: 9_000)
        let capture = SwitchCapture()
        let answer = try await agent(ContextBudget(tokens: 48_000), capture: capture).run(task: "CONTINUE", history: history)
        XCTAssertEqual(answer, "Done")
        XCTAssertEqual(WindowProtocol.refused, 0, "The known limit must be respected in advance")
        XCTAssertLessThanOrEqual(WindowProtocol.accepted.count, 9)
        try checkRequests()
        let last = String(decoding: try XCTUnwrap(WindowProtocol.accepted.last), as: UTF8.self)
        for text in ["SUMMARY", "LAST ANSWER", "CONTINUE"] { XCTAssertTrue(last.contains(text), text) }
        let saved = await capture.history
        XCTAssertEqual(Array(saved.prefix(history.count)), history, "The chat itself must stay complete")

        // The next message reuses the summary. A larger model gets the original messages back.
        let state = await capture.state
        WindowProtocol.reset(window: 60_000)
        _ = try await agent(ContextBudget(tokens: 48_000), capture: capture).run(task: "MORE", history: saved, resumeCompaction: state)
        XCTAssertEqual(WindowProtocol.accepted.count, 1)
        try checkRequests()
        WindowProtocol.reset(window: 3_000_000)
        _ = try await agent(ContextBudget(tokens: 2_900_000), capture: capture).run(task: "MORE", history: saved, resumeCompaction: state)
        let full = String(decoding: try XCTUnwrap(WindowProtocol.accepted.last), as: UTF8.self)
        XCTAssertTrue(full.contains("ORIGINAL REQUEST"))
        XCTAssertFalse(full.contains("SUMMARY"))
    }

    func testRefusalWithAWrongPublishedLimitIsRecovered() async throws {
        for named in [true, false] {
            WindowProtocol.reset(window: 30_000, namesLimit: named)
            let capture = SwitchCapture()
            let answer = try await agent(ContextBudget(tokens: 200_000), capture: capture)
                .run(task: "CONTINUE", history: longTask(calls: 60, output: 6_000))
            XCTAssertEqual(answer, "Done")
            XCTAssertGreaterThan(WindowProtocol.refused, 0)
            try checkRequests()
        }
    }

    func testChatContinuesWhenTheModelCannotSummarize() async throws {
        WindowProtocol.reset(window: 60_000, refusesSummary: true)
        let capture = SwitchCapture()
        let answer = try await agent(ContextBudget(tokens: 48_000), capture: capture)
            .run(task: "CONTINUE", history: longTask(calls: 100, output: 9_000))
        XCTAssertEqual(answer, "Done")
        try checkRequests()
        let state = await capture.state
        XCTAssertTrue(state?.summary.contains("ORIGINAL REQUEST") == true)
        XCTAssertTrue(state?.summary.contains("read_file") == true)
    }

    func testOtherErrorsAreNotMistakenForOverflow() {
        XCTAssertNil(ContextOverflow(OpenAIClientError.http(429, "Rate limit: maximum number of tokens per minute")))
        XCTAssertNil(ContextOverflow(OpenAIClientError.http(400, "Unknown model")))
        XCTAssertNil(ContextOverflow(OpenAIClientError.incompleteStream))
        let openAI = "This model's maximum context length is 262,144 tokens. However, your messages resulted in 1000000 tokens."
        XCTAssertEqual(ContextOverflow(OpenAIClientError.http(400, openAI))?.limit, 262_144)
        XCTAssertEqual(ContextOverflow(OpenAIClientError.provider("prompt is too long: 210000 tokens > 200000 maximum"))?.limit, 200_000)
        XCTAssertNotNil(ContextOverflow(OpenAIClientError.http(413, "")))
    }
}

private actor SwitchCapture {
    var history: [[String: JSONValue]] = []
    var state: ContextCompaction?
    var context: ContextBreakdown?
    func set(history: [[String: JSONValue]]) { self.history = history }
    func set(state: ContextCompaction) { self.state = state }
    func set(context: ContextBreakdown) { self.context = context }
}

/// Counts three bytes as a token and refuses what exceeds the window.
private final class WindowProtocol: URLProtocol {
    static var window = 0
    static var namesLimit = true
    static var refusesSummary = false
    static var accepted: [Data] = []
    static var refused = 0

    static func reset(window: Int, namesLimit: Bool = true, refusesSummary: Bool = false) {
        self.window = window
        self.namesLimit = namesLimit
        self.refusesSummary = refusesSummary
        accepted = []
        refused = 0
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer.prefix(count)) }
            stream.close()
        }
        let tokens = body.count / 3
        let summary = String(decoding: body.prefix(200_000), as: UTF8.self).contains("Summarize earlier coding-agent history")
        let status: Int
        let answer: String
        if tokens > Self.window {
            Self.refused += 1
            status = 400
            let text = Self.namesLimit ? "This model's maximum context length is \(Self.window) tokens. However, you requested \(tokens) tokens." : "context_length_exceeded"
            answer = #"{"error":{"message":"\#(text)"}}"#
        } else if summary && Self.refusesSummary {
            status = 400
            answer = #"{"error":{"message":"Content rejected"}}"#
        } else {
            Self.accepted.append(body)
            status = 200
            answer = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\(summary ? "SUMMARY" : "Done")\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":\(tokens),\"completion_tokens\":1}}\n\ndata: [DONE]\n\n"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
