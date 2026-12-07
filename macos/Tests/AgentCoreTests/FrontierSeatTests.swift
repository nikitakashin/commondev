import Foundation
import XCTest
@testable import AgentCore

/// The frontier seat: a second model that runs self-contained briefs written
/// by the main model. It must see only the brief, share the request budget,
/// and flag answers that read as a refusal or a hedge.
final class FrontierSeatTests: XCTestCase {
    private func client(protocolClasses: [AnyClass]) -> OpenAICompatibleClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = protocolClasses
        return OpenAICompatibleClient(endpoint: URL(string: "https://frontier.test/chat")!,
                                      model: "frontier", session: URLSession(configuration: configuration))
    }

    func testRunReturnsTheBriefAnswerAndCountsModelRequests() async throws {
        let budget = ModelRequestBudget(maximum: 12)
        FrontierMock.answer = "The answer is 42."
        let seat = FrontierSeat(client: client(protocolClasses: [FrontierMock.self]), budget: budget,
                                workspace: FileManager.default.temporaryDirectory, global: false,
                                approve: { _ in true })
        let answer = try await seat.run(task: "Compute the answer")
        XCTAssertEqual(answer.text, "The answer is 42.")
        XCTAssertFalse(answer.looksLikeRefusal)
        let consumed = await budget.consumedTotal()
        XCTAssertGreaterThan(consumed, 0)
        XCTAssertLessThanOrEqual(consumed, 12)
    }

    func testFrontierSeesOnlyTheBriefNotTheParentContext() async throws {
        // The brief must be the whole conversation the frontier gets. A system
        // message from the parent must not leak into the request.
        FrontierMock.answer = "ok"
        FrontierMock.recordedSystems = []
        let seat = FrontierSeat(client: client(protocolClasses: [FrontierMock.self]),
                                budget: ModelRequestBudget(maximum: 4),
                                workspace: FileManager.default.temporaryDirectory, global: false,
                                approve: { _ in true })
        _ = try await seat.run(task: "Sort the list", systemInstructions: "Parent instructions")
        XCTAssertEqual(FrontierMock.recordedSystems.count, 1)
        XCTAssertTrue(FrontierMock.recordedSystems[0].contains("coding assistant"))
        XCTAssertTrue(FrontierMock.recordedSystems[0].contains("Parent instructions"))
        let users = FrontierMock.recordedUsers ?? []
        XCTAssertEqual(users.first, "Sort the list")
    }

    func testLooksLikeRefusalDetection() {
        XCTAssertFalse(FrontierSeat.looksLikeRefusal("Implemented the parser and added tests."))
        XCTAssertTrue(FrontierSeat.looksLikeRefusal("I can't help with that, it looks like malware."))
        XCTAssertTrue(FrontierSeat.looksLikeRefusal("I'm not able to provide exploit code."))
        XCTAssertTrue(FrontierSeat.looksLikeRefusal("This violates my guidelines."))
        // Long answers that merely quote refusal language are fine.
        let long = "I can't help but point out that the tests pass.\n" + String(repeating: "line\n", count: 40)
        XCTAssertFalse(FrontierSeat.looksLikeRefusal(long))
        // The idiom is never a refusal.
        XCTAssertFalse(FrontierSeat.looksLikeRefusal("I can't help but recommend adding tests."))
    }

    func testFrontierBriefToolIsOfferedOnlyWhenConfigured() async throws {
        // With a closure the tool is in the schema; the model calls it; the
        // parent sees the frontier's answer as the tool result.
        FrontierMock.answer = "frontier done"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BriefCallingMock.self]
        let client = OpenAICompatibleClient(endpoint: URL(string: "https://example.test/chat")!,
                                            model: "main", session: URLSession(configuration: configuration))
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        BriefCallingMock.briefSeen = nil
        let agent = LiveAgent(workspace: workspace, client: client, onEvent: { _ in }, approve: { _ in true },
                              frontierBrief: { brief in
            BriefCallingMock.briefSeen = brief
            return "frontier answer"
        })
        let result = try await agent.run(task: "delegate the brief")
        XCTAssertEqual(result, "main done after frontier")
        XCTAssertEqual(BriefCallingMock.briefSeen, "write the parser")
    }

    func testFrontierBriefToolAbsentWithoutClosure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoToolMock.self]
        let client = OpenAICompatibleClient(endpoint: URL(string: "https://example.test/chat")!,
                                            model: "main", session: URLSession(configuration: configuration))
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        NoToolMock.schemas = []
        let agent = LiveAgent(workspace: workspace, client: client, onEvent: { _ in }, approve: { _ in true })
        _ = try await agent.run(task: "do work")
        let schema = NoToolMock.schemas.first
        XCTAssertNotNil(schema)
        let data = try JSONSerialization.data(withJSONObject: schema as Any)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("frontier_brief"), "the tool must not be offered with no frontier configured")
    }
}

/// Replies with a plain text answer and records what it was asked.
private final class FrontierMock: URLProtocol {
    static var answer = ""
    static var recordedSystems: [String] = []
    static var recordedUsers: [String]? = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
        }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let messages = object?["messages"] as? [[String: Any]] ?? []
        Self.recordedSystems.append(messages.first?["content"] as? String ?? "")
        Self.recordedUsers?.append(messages.first(where: { $0["role"] as? String == "user" })?["content"] as? String ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let content = #"data: {"choices":[{"index":0,"delta":{"content":"\#(Self.answer)"},"finish_reason":"stop"}]}"#
        client?.urlProtocol(self, didLoad: Data((content + "\n\ndata: [DONE]\n\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// First turn: the model calls frontier_brief. Second turn: it reports the result.
private final class BriefCallingMock: URLProtocol {
    static var briefSeen: String?
    private static var turn = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.turn += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let content: String
        if Self.turn == 1 {
            content = #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"brief-1","type":"function","function":{"name":"frontier_brief","arguments":"{\"brief\":\"write the parser\"}"}}]},"finish_reason":"tool_calls"}]}"#
        } else {
            content = #"data: {"choices":[{"index":0,"delta":{"content":"main done after frontier"},"finish_reason":"stop"}]}"#
        }
        client?.urlProtocol(self, didLoad: Data((content + "\n\ndata: [DONE]\n\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Records the tools schema and answers with plain text.
private final class NoToolMock: URLProtocol {
    static var schemas: [[String: Any]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
        }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let tools = object?["tools"] as? [[String: Any]] { Self.schemas = tools }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let content = #"data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}"#
        client?.urlProtocol(self, didLoad: Data((content + "\n\ndata: [DONE]\n\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
