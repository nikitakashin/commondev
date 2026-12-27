import Foundation
import XCTest
@testable import AgentCore

final class TokenUsageTests: XCTestCase {
    private actor Reports {
        var all: [TokenUsage?] = []
        func add(_ usage: TokenUsage?) { all.append(usage) }
    }

    private func client(_ reports: Reports) -> OpenAICompatibleClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UsageProtocol.self]
        // Support is remembered per address, so every test needs its own.
        return OpenAICompatibleClient(endpoint: URL(string: "https://\(UUID().uuidString).test/v1/chat/completions")!,
                                      model: "m", session: URLSession(configuration: configuration))
            .reportingUsage { await reports.add($0) }
    }

    override func setUp() {
        UsageProtocol.rejectsOptions = false
        UsageProtocol.usage = "null"
        UsageProtocol.finishes = true
        UsageProtocol.sentOptions = []
    }

    func testReadsTokensCacheAndCharge() async throws {
        UsageProtocol.usage = #"{"prompt_tokens":1000,"completion_tokens":20,"prompt_tokens_details":{"cached_tokens":800},"cost":"0.0125","new_field":[1]}"#
        let reports = Reports()
        let response = try await client(reports).complete(messages: [], tools: [])
        XCTAssertEqual(response.text, "ok")
        XCTAssertEqual(response.usage, TokenUsage(promptTokens: 1000, completionTokens: 20, cachedTokens: 800, cost: 0.0125))
        let all = await reports.all
        XCTAssertEqual(all, [response.usage])
        XCTAssertEqual(UsageProtocol.sentOptions, [true])
    }

    func testServerWithoutStatisticsStillAnswers() async throws {
        UsageProtocol.rejectsOptions = true
        let reports = Reports()
        let client = client(reports)
        for _ in 0..<2 {
            let response = try await client.complete(messages: [], tools: [])
            XCTAssertEqual(response.text, "ok")
            XCTAssertNil(response.usage)
        }
        XCTAssertEqual(UsageProtocol.sentOptions, [true, false, false], "The refusal must be remembered")
        let all = await reports.all
        XCTAssertEqual(all, [nil, nil])
    }

    func testInterruptedAnswerIsCounted() async throws {
        UsageProtocol.finishes = false
        let reports = Reports()
        do {
            _ = try await client(reports).complete(messages: [], tools: [])
            XCTFail("An unfinished stream must fail")
        } catch {}
        let all = await reports.all
        XCTAssertEqual(all, [nil])
    }

    func testUnexpectedStatisticsAreIgnored() {
        func parse(_ json: String) throws -> TokenUsage? { TokenUsage(json: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }
        XCTAssertNil(try parse("[]"))
        XCTAssertNil(try parse(#"{"prompt_tokens":null}"#))
        XCTAssertEqual(try parse(#"{"prompt_tokens":10,"completion_tokens":1,"prompt_cache_hit_tokens":50,"cost":-1}"#),
                       TokenUsage(promptTokens: 10, completionTokens: 1, cachedTokens: 10))
        XCTAssertEqual(try parse(#"{"prompt_tokens":10,"completion_tokens":1}"#)?.cachedTokens, nil)
    }

    func testBreakdownCoversTheWholeRequest() throws {
        let messages: [[String: JSONValue]] = [
            ["role": .string("system"), "content": .string("rules and a summary")],
            ["role": .string("user"), "content": .string("question")],
            ["role": .string("assistant"), "content": .string("answer")],
            ["role": .string("tool"), "content": .string(String(repeating: "x", count: 900))]
        ]
        var context = try ContextBreakdown(messages: messages, tools: [["type": .string("function")]],
                                            instructionBytes: ContextCompactor.encoded([["role": .string("system"), "content": .string("rules")]]).count)
        for part in [context.instructions, context.tools, context.summary, context.user, context.assistant] { XCTAssertGreaterThan(part, 0) }
        XCTAssertGreaterThan(context.toolResults, 900)
        XCTAssertNil(context.bytesPerToken)
        context.promptTokens = 500
        XCTAssertEqual(context.totalTokens, 500)
        XCTAssertEqual(context.tokens(ofBytes: context.totalBytes), 500)
    }
}

private final class UsageProtocol: URLProtocol {
    static var rejectsOptions = false
    static var usage = "null"
    static var finishes = true
    static var sentOptions: [Bool] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer.prefix(count)) }
            stream.close()
        }
        let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let options = (payload?["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true
        Self.sentOptions.append(options)
        let rejected = options && Self.rejectsOptions
        var answer = #"data: {"choices":[{"index":0,"delta":{"content":"ok"}\#(Self.finishes ? #","finish_reason":"stop""# : "")}],"usage":null}"# + "\n\n"
        if options { answer += #"data: {"choices":[],"usage":\#(Self.usage)}"# + "\n\n" }
        if Self.finishes { answer += "data: [DONE]\n\n" }
        let response = HTTPURLResponse(url: request.url!, statusCode: rejected ? 400 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((rejected ? "unknown field stream_options" : answer).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
