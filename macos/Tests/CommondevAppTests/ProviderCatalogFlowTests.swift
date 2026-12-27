import Foundation
import Gateway
import XCTest
@testable import CommondevApp

@MainActor
final class ProviderCatalogFlowTests: XCTestCase {
    func testKeyIsTheOnlyInputAndCatalogCoversAMissingModelList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "commondev-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogProtocol.self]
        let session = URLSession(configuration: config)
        CatalogProtocol.requests = []
        CatalogProtocol.modelsStatus = 404
        let app = AppModel(storageRoot: root)

        await app.loadProviderCatalog(session: session)
        await app.loadProviderCatalog(session: session)
        XCTAssertEqual(CatalogProtocol.requests.map { $0.url?.host }, ["models.dev"])
        let entry = try XCTUnwrap(app.knownProviders.first { $0.id == "nano-gpt" })

        var draft = ProviderDraft(adding: entry)
        XCTAssertFalse(draft.canSave)
        XCTAssertFalse(draft.hasChanges)
        draft.apiKey = "secret"
        XCTAssertTrue(draft.canSave)
        let saved = try app.saveProvider(draft, defaults: defaults) { _, _ in }
        XCTAssertEqual(saved.endpoint, "https://nano-gpt.com/api/v1/chat/completions")
        XCTAssertEqual(saved.catalogID, "nano-gpt")

        await app.loadCustomModels(session: session, defaults: defaults)
        XCTAssertEqual(app.customCatalog.models.map(\.id), ["deep"])
        XCTAssertNil(app.customCatalog.error)
        XCTAssertFalse(app.customCatalog.loading)
        app.selectCustomModel(app.customCatalog.models[0], defaults: defaults)
        XCTAssertEqual(app.availableEfforts, ["low", "high"])

        CatalogProtocol.modelsStatus = 200
        await app.loadCustomModels(session: session, defaults: defaults)
        XCTAssertEqual(app.customCatalog.models.map(\.name), ["Deep", "fresh"])

        CatalogProtocol.modelsStatus = 401
        app.customCatalog = ModelCatalogState()
        await app.loadCustomModels(session: session, defaults: defaults)
        XCTAssertTrue(app.customCatalog.models.isEmpty, "A rejected key must not look like a working provider")
        XCTAssertNotNil(app.customCatalog.error)

        for request in CatalogProtocol.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), request.url?.host == "nano-gpt.com" ? "Bearer secret" : nil)
        }
    }

    func testChangingTheAddressDetachesTheCatalogEntry() {
        var draft = ProviderDraft(adding: CatalogProvider(id: "a", name: "A", address: "https://a.example"))
        draft.apiKey = "key"
        XCTAssertEqual(draft.provider?.endpoint, "https://a.example/chat/completions")
        draft.address = "https://b.example/v1"
        XCTAssertNil(draft.provider?.catalogID)
        XCTAssertEqual(draft.provider?.endpoint, "https://b.example/v1/chat/completions")
        XCTAssertTrue(ProviderDraft(adding: CatalogProvider(id: "l", name: "L", address: "http://localhost:1/v1")).canSave)
    }
}

private final class CatalogProtocol: URLProtocol {
    static var requests: [URLRequest] = []
    static var modelsStatus = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requests.append(request)
        let isCatalog = request.url?.host == "models.dev"
        let body = isCatalog ? #"""
        {"nano-gpt":{"npm":"@ai-sdk/openai-compatible","api":"https://nano-gpt.com/api/v1","name":"NanoGPT","models":{
          "deep":{"id":"deep","name":"Deep","tool_call":true,"reasoning_options":[{"type":"effort","values":["low","high"]}]}}}}
        """# : #"{"data":[{"id":"deep"},{"id":"fresh"}]}"#
        let response = HTTPURLResponse(url: request.url!, statusCode: isCatalog ? 200 : Self.modelsStatus, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
