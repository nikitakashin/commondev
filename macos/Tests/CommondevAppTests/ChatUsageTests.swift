import AgentCore
import Foundation
import Gateway
import XCTest
@testable import CommondevApp

@MainActor
final class ChatUsageTests: XCTestCase {
    func testChargeWinsOverPriceAndGapsStayVisible() {
        let price = ModelPrice(input: 1, output: 10, cacheRead: 0.1)
        var usage = ChatUsage()
        usage.add(TokenUsage(promptTokens: 1_000_000, completionTokens: 0, cachedTokens: 500_000, cost: 0.2), price: price)
        XCTAssertEqual(usage.costTitle, "$0.200")
        XCTAssertEqual(usage.cacheShare, 0.5)

        usage.add(TokenUsage(promptTokens: 1_000_000, completionTokens: 100_000, cachedTokens: 500_000), price: price)
        XCTAssertEqual(usage.cost, 0.2 + 0.5 + 0.05 + 1, accuracy: 0.000001)
        XCTAssertEqual(usage.costTitle, "≈ $1.75")

        usage.add(TokenUsage(promptTokens: 10, completionTokens: 10), price: nil)
        usage.add(nil, price: price)
        XCTAssertEqual(usage.costTitle, "от $1.75")
        XCTAssertEqual(usage.requests, 4)
        XCTAssertEqual(usage.unreported, 1)
        XCTAssertEqual(usage.unpriced, 2)
        XCTAssertEqual(usage.cacheReportedTokens, 2_000_000, "A silent server must not lower the cache share")

        var unknown = ChatUsage()
        unknown.add(TokenUsage(promptTokens: 10, completionTokens: 10), price: nil)
        XCTAssertNil(unknown.costTitle)
        XCTAssertNil(unknown.cacheShare)
        var free = ChatUsage()
        free.add(nil, price: ModelPrice(input: 0, output: 0))
        XCTAssertEqual(free.costTitle, "$0")
    }

    func testModelNameWithoutTheListIsReadable() {
        let app = AppModel(storageRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        app.useFreeModel = false
        app.endpoint = "https://example.test/v1/chat/completions"
        app.modelName = "xiaomi/mimo-flash"
        XCTAssertEqual(app.modelTitle, "mimo-flash")
        app.customCatalog.models = [CatalogModel(id: "xiaomi/mimo-flash", name: "MiMo Flash", contextLength: 7)]
        XCTAssertEqual(app.modelTitle, "MiMo Flash")
        XCTAssertEqual(app.modelContextLength, 7)
    }

    func testContextLimitFollowsTheModelAndTheSetting() {
        let app = AppModel(storageRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let saved = app.contextLimit
        defer { app.contextLimit = saved }
        app.contextLimit = nil
        app.useFreeModel = false
        app.endpoint = "https://example.test/v1/chat/completions"
        app.customCatalog.models = [CatalogModel(id: "deepseek", name: "DeepSeek", contextLength: 1_000_000),
                                    CatalogModel(id: "qwen", name: "Qwen", contextLength: 262_144),
                                    CatalogModel(id: "gpt", name: "GPT", contextLength: 400_000, inputLimit: 272_000)]
        func limit(_ model: String) -> Int { app.modelName = model; return app.contextTokens }
        XCTAssertEqual(limit("deepseek"), 968_000)
        XCTAssertEqual(limit("qwen"), 230_144)
        XCTAssertEqual(limit("gpt"), 272_000)
        XCTAssertEqual(limit("unknown"), ContextLimit.unknown)
        app.contextLimit = 400_000
        XCTAssertEqual(limit("deepseek"), 400_000)
        XCTAssertEqual(limit("qwen"), 230_144, "A setting must not exceed the model's window")
        XCTAssertEqual(limit("unknown"), 400_000)
        XCTAssertEqual(UserDefaults.standard.object(forKey: "contextLimit") as? Int, 400_000)
        app.useFreeModel = true
        app.selectBuiltinModel(nil, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        XCTAssertEqual(app.contextTokens, ContextLimit.unknown)
    }

    /// Runs a task that asks for an edit, then a command, and changes the mode while each request waits.
    func testPermissionModeChangesDuringATask() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PermissionProtocol.self]
        let session = URLSession(configuration: configuration)
        let app = AppModel(storageRoot: root.appendingPathComponent("storage")) {
            OpenAICompatibleClient(endpoint: $0, model: $1, apiKey: $2, session: session)
        }
        let chat = ChatSession(name: "fixture", projectPath: project.path)
        app.sessions = [chat]
        app.selectSession(chat.id)
        app.useFreeModel = false
        app.endpoint = "https://permission.test/v1/chat/completions"
        app.modelName = "local-test"
        app.draft = "Create a file"
        app.send()
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<300 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(condition())
        }

        try await wait { app.approval?.isEdit == true }
        XCTAssertTrue(app.isRunning)
        app.setApprovalMode(.projectEdits)
        try await wait { app.approval?.isEdit == false }
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("new.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("done.txt").path))
        app.setApprovalMode(.ask)
        XCTAssertNotNil(app.approval, "A stricter mode must not answer a waiting request")
        app.setApprovalMode(.fullAccess)
        XCTAssertNil(app.approval)
        try await wait { !app.isRunning }
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("done.txt").path))
        let log = app.selectedSession?.messages.filter { $0.text.contains("Разрешено режимом") }.map(\.text) ?? []
        XCTAssertEqual(log.count, 2)
        XCTAssertTrue(log.first?.contains("Правки в проекте") == true)
        XCTAssertTrue(log.last?.contains("Полный доступ") == true)

        let saved = try XCTUnwrap(try SessionStore(root: root.appendingPathComponent("storage")).load().first)
        XCTAssertEqual(saved.usage?.requests, 3)
        XCTAssertEqual(saved.usage?.promptTokens, 300)
        XCTAssertEqual(saved.usage?.cachedTokens, 120)
        XCTAssertEqual(saved.usage?.costTitle, "$0.0030")
        XCTAssertNil(saved.usage?.startedLate)
        XCTAssertEqual(saved.context?.promptTokens, 100)
        XCTAssertGreaterThan(saved.context?.toolResults ?? 0, 0)
    }
}

private final class PermissionProtocol: URLProtocol {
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
        let messages = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        func call(_ id: String, _ name: String, _ arguments: String) -> String {
            #"{"index":0,"delta":{"tool_calls":[{"index":0,"id":"\#(id)","function":{"name":"\#(name)","arguments":"\#(arguments)"}}]},"finish_reason":"tool_calls"}"#
        }
        let choice: String
        switch messages.filter({ $0["role"] as? String == "tool" }).count {
        case 0: choice = call("1", "create_file", #"{\"path\":\"new.txt\",\"contents\":\"new\"}"#)
        case 1: choice = call("2", "run_command", #"{\"command\":\"touch done.txt\"}"#)
        default: choice = #"{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}"#
        }
        let usage = #"{"prompt_tokens":100,"completion_tokens":5,"prompt_tokens_details":{"cached_tokens":40},"cost":0.001}"#
        let answer = "data: {\"choices\":[\(choice)]}\n\ndata: {\"choices\":[],\"usage\":\(usage)}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
