import Foundation
import XCTest
import AgentCore
import Gateway
@testable import CommondevApp

@MainActor
final class ModelSettingsTests: XCTestCase {
    private func makeModel(_ body: (AppModel, UserDefaults) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "commondev-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(AppModel(storageRoot: root), defaults)
    }

    func testProvidersKeepTheirOwnModelAndKey() throws {
        try makeModel { app, defaults in
            var keys: [String: String] = [:]
            let save: (String, String) throws -> Void = { keys[$1] = $0 }
            let read: (String) -> String = { keys[$0] ?? "" }

            var draft = ProviderDraft()
            draft.address = "not-a-url"
            XCTAssertThrowsError(try app.saveProvider(draft, defaults: defaults, saveKey: save))
            XCTAssertTrue(app.providers.isEmpty)

            draft.name = "Работа"
            draft.address = "https://one.example/v1/"
            draft.apiKey = "key-1"
            XCTAssertThrowsError(try app.saveProvider(draft, defaults: defaults) { _, _ in throw CocoaError(.fileWriteNoPermission) })
            XCTAssertTrue(app.providers.isEmpty)
            let first = try app.saveProvider(draft, defaults: defaults, saveKey: save)
            XCTAssertEqual(app.endpoint, "https://one.example/v1/chat/completions")
            app.selectCustomModel(CatalogModel(id: "m1", name: "M1"), defaults: defaults)

            // Two accounts on one server must not share a key.
            var other = ProviderDraft()
            other.address = "https://one.example/v1"
            other.apiKey = "key-2"
            let second = try app.saveProvider(other, defaults: defaults, saveKey: save)
            XCTAssertEqual(second.name, "one.example")
            XCTAssertEqual(app.apiKey, "key-2")
            XCTAssertFalse(app.hasCustomModel)

            app.selectProvider(first.id, defaults: defaults, readKey: read)
            XCTAssertEqual(app.apiKey, "key-1")
            XCTAssertEqual(app.modelName, "m1")
            app.selectProvider(nil, defaults: defaults, readKey: read)
            XCTAssertTrue(app.useFreeModel)
            XCTAssertNil(app.activeProvider)
            app.selectProvider(first.id, defaults: defaults, readKey: read)

            let stored = try XCTUnwrap(defaults.data(forKey: "modelProviders"))
            XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("key-1"))

            try app.deleteProvider(first.id, defaults: defaults, saveKey: save)
            XCTAssertEqual(app.providers.map(\.id), [second.id])
            XCTAssertEqual(keys[first.keyAccount], "")
            XCTAssertNil(keys["https://one.example:443"])
            XCTAssertTrue(app.useFreeModel)
            XCTAssertEqual(app.apiKey, "")
        }
    }

    func testSingleEndpointFromEarlierVersionBecomesAProvider() throws {
        try makeModel { app, defaults in
            var keys = ["https://old.example:443": "old-key"]
            app.endpoint = "https://old.example/v1/chat/completions"
            app.modelName = "old-model"
            app.loadProviders(defaults: defaults, readKey: { keys[$0] ?? "" }) { _, _ in throw CocoaError(.fileWriteNoPermission) }
            XCTAssertTrue(app.providers.isEmpty)
            XCTAssertEqual(app.apiKey, "old-key")

            app.loadProviders(defaults: defaults, readKey: { keys[$0] ?? "" }) { keys[$1] = $0 }
            let provider = try XCTUnwrap(app.providers.first)
            XCTAssertEqual(provider.modelName, "old-model")
            XCTAssertEqual(keys[provider.keyAccount], "old-key")

            app.providers = []
            app.loadProviders(defaults: defaults, readKey: { keys[$0] ?? "" }) { _, _ in XCTFail("Already migrated") }
            XCTAssertEqual(app.providers, [provider])
            XCTAssertEqual(app.activeProviderID, provider.id)
            XCTAssertEqual(app.apiKey, "old-key")
        }
    }

    func testDraftNeverSendsASavedKeyToAnotherServer() {
        let provider = ModelProvider(name: "A", endpoint: "https://a.example/api/chat", modelName: "m")
        var draft = ProviderDraft(provider, apiKey: "saved")
        XCTAssertEqual(draft.endpoint, provider.endpoint)
        XCTAssertFalse(draft.hasChanges)
        for address in ["https://b.example/v1", "http://a.example/v1", "https://a.example:444/v1", "https://"] {
            draft.address = address
            XCTAssertEqual(draft.apiKey, "")
            draft.address = "https://A.example:443/v2"
            XCTAssertEqual(draft.apiKey, "saved")
        }
        draft.address = provider.endpoint
        var renamed = provider
        renamed.modelName = "picked-in-chat"
        draft.follow(renamed)
        XCTAssertEqual(draft.modelName, "picked-in-chat")
        XCTAssertFalse(draft.hasChanges)
    }

    func testAddressBecomesChatEndpoint() {
        for (address, endpoint) in ["https://h.example": "https://h.example/v1/chat/completions",
                                    " https://h.example/api/v1/ ": "https://h.example/api/v1/chat/completions",
                                    "https://h.example/v1/chat/completions": "https://h.example/v1/chat/completions"] {
            XCTAssertEqual(ModelProvider.chatEndpoint(from: address), endpoint)
        }
        XCTAssertNil(ModelProvider.chatEndpoint(from: "h.example/v1"))
        XCTAssertNil(ModelProvider.chatEndpoint(from: "ftp://h.example"))
    }

    func testRequestUsesConnectionSelectedWhenSent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsTestProtocol.self]
        let session = URLSession(configuration: config)
        var selectedURL: URL?
        var selectedModel: String?
        var selectedKey: String?
        let app = AppModel(storageRoot: root.appendingPathComponent("storage")) { url, model, key in
            selectedURL = url
            selectedModel = model
            selectedKey = key
            return OpenAICompatibleClient(endpoint: url, model: model, apiKey: key, session: session)
        }
        let chat = ChatSession(name: "fixture", projectPath: root.path)
        app.sessions = [chat]
        app.selectSession(chat.id)
        app.useFreeModel = false
        app.endpoint = "https://old.example/v1/chat/completions"
        app.modelName = "old-model"
        app.apiKey = "old-key"
        app.draft = "hello"
        app.send()
        app.endpoint = "https://new.example/v1/chat/completions"
        app.modelName = "new-model"
        app.apiKey = "new-key"
        for _ in 0..<100 {
            if !app.isRunning { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(app.isRunning)
        XCTAssertEqual(selectedURL?.absoluteString, "https://old.example/v1/chat/completions")
        XCTAssertEqual(selectedModel, "old-model")
        XCTAssertEqual(selectedKey, "old-key")
    }
}

private final class SettingsTestProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = #"data: {"choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
