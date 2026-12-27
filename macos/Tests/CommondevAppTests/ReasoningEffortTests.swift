import Foundation
import XCTest
import AgentCore
@testable import CommondevApp

@MainActor
final class ReasoningEffortTests: XCTestCase {
    func testSendsOnlyLevelsPublishedForTheSelectedModel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "commondev-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReasoningProtocol.self]
        let session = URLSession(configuration: config)
        let model = AppModel(storageRoot: root.appendingPathComponent("storage")) {
            OpenAICompatibleClient(endpoint: $0, model: $1, apiKey: $2, session: session)
        }
        let chat = ChatSession(name: "test", projectPath: root.path)
        model.sessions = [chat]
        model.selectSession(chat.id)
        model.endpoint = "https://example.test/v1/chat/completions"
        model.apiKey = "key"
        ReasoningProtocol.catalog = #"""
        {"data":[
          {"id":"plain","supported_parameters":["tools","reasoning_effort"]},
          {"id":"deep","name":"Deep","context_length":200000,"supported_parameters":["tools"],
           "reasoning":{"supported_efforts":["max","high","low"],"default_effort":"high"}},
          {"id":"chat","supported_parameters":["temperature"]}
        ]}
        """#
        await model.loadCustomModels(session: session, defaults: defaults)
        XCTAssertEqual(ReasoningProtocol.catalogURL?.absoluteString, "https://example.test/v1/models")
        XCTAssertEqual(model.customCatalog.models.map(\.id), ["deep", "plain"])
        let deep = model.customCatalog.models[0], plain = model.customCatalog.models[1]

        model.selectCustomModel(deep, defaults: defaults)
        XCTAssertEqual(model.availableEfforts, ["low", "high", "max"])
        XCTAssertEqual(model.defaultEffort, "high")
        try await send(model)
        XCTAssertNil(ReasoningProtocol.payload?["reasoning_effort"], "The default must leave the choice to the API")

        model.setWorkMode(.level("max"))
        try await send(model)
        XCTAssertEqual(ReasoningProtocol.payload?["reasoning_effort"] as? String, "max")

        // Supporting the parameter is not the same as publishing its values.
        model.selectCustomModel(plain, defaults: defaults)
        XCTAssertEqual(model.availableEfforts, [])
        XCTAssertEqual(model.selectedWorkMode, .standard)
        try await send(model)
        XCTAssertNil(ReasoningProtocol.payload?["reasoning_effort"])

        model.selectCustomModel(deep, defaults: defaults)
        XCTAssertEqual(model.selectedWorkMode, .level("max"))
        model.endpoint = "https://other.test/v1/chat/completions"
        XCTAssertEqual(model.availableEfforts, [])
        XCTAssertTrue(model.customCatalog.models.isEmpty)
    }

    private func send(_ model: AppModel) async throws {
        ReasoningProtocol.payload = nil
        model.draft = "request"
        model.send()
        try await waitForReply(model)
    }

    private func waitForReply(_ model: AppModel) async throws {
        for _ in 0..<100 {
            if !model.isRunning { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Model request did not finish")
    }
}

private final class ReasoningProtocol: URLProtocol {
    static var payload: [String: Any]?
    static var catalog = ""
    static var catalogURL: URL?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.httpMethod == "GET" {
            Self.catalogURL = request.url
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.catalog.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                result.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
            data = result
        }
        Self.payload = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = #"data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
