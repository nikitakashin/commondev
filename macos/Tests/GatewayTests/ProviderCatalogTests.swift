import Foundation
import XCTest
@testable import Gateway

final class ProviderCatalogTests: XCTestCase {
    static let sample = Data(#"""
    {
      "nano-gpt": {"npm":"@ai-sdk/openai-compatible","api":"https://nano-gpt.com/api/v1/","name":"NanoGPT","doc":"https://docs.nano-gpt.com","models":{
        "deep":{"id":"deep","name":"Deep","tool_call":true,"cost":{"input":2,"output":4,"cache_read":0.5},"limit":{"context":1000,"input":900},"reasoning_options":[{"type":"toggle"},{"type":"effort","values":["high",null,"low"]}]},
        "old":{"id":"old","name":"Old","tool_call":true,"status":"deprecated"},
        "image":{"id":"image","name":"Image","tool_call":false},
        "claude":{"id":"claude","name":"Claude","tool_call":true,"provider":{"npm":"@ai-sdk/anthropic"}}}},
      "openai": {"npm":"@ai-sdk/openai","name":"OpenAI","models":{}},
      "anthropic": {"npm":"@ai-sdk/anthropic","name":"Anthropic","models":{}},
      "github-copilot": {"npm":"@ai-sdk/openai-compatible","api":"https://api.githubcopilot.com","name":"Copilot","models":{}},
      "account": {"npm":"@ai-sdk/openai-compatible","api":"https://x.test/${ACCOUNT}/v1","name":"Account","models":{}},
      "plain": {"npm":"@ai-sdk/openai-compatible","api":"http://remote.test/v1","name":"Plain","models":{}},
      "lmstudio": {"npm":"@ai-sdk/openai-compatible","api":"http://127.0.0.1:1234/v1","name":"LMStudio","doc":"javascript:alert(1)","models":{
        "m":{"id":"m","name":"M","tool_call":true}}}
    }
    """#.utf8)

    func testKeepsOnlyProvidersThatWorkWithAKeyAlone() throws {
        let providers = try ProviderCatalog.parse(Self.sample)
        XCTAssertEqual(providers.map(\.id), ["openai", "nano-gpt", "ollama", "lmstudio"])
        XCTAssertEqual(providers[0].endpoint, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(providers[1].endpoint, "https://nano-gpt.com/api/v1/chat/completions")
        XCTAssertNil(providers[3].doc)
        XCTAssertTrue(providers[3].fallbackModels.isEmpty, "Only a local server knows what is installed")
        XCTAssertEqual(ProviderCatalog.search("nano gpt", in: providers).map(\.id), ["nano-gpt"])
        XCTAssertEqual(ProviderCatalog.search("127.0", in: providers).map(\.id), ["lmstudio"])
        XCTAssertTrue(ProviderCatalog.search("--", in: providers).allSatisfy { $0.host.contains("--") })
        XCTAssertThrowsError(try ProviderCatalog.parse(Data("<html>".utf8)))
    }

    func testServerListWinsAndCatalogFillsGaps() throws {
        let nano = try XCTUnwrap(ProviderCatalog.parse(Self.sample).first { $0.id == "nano-gpt" })
        XCTAssertEqual(nano.fallbackModels.map(\.id), ["deep"])
        XCTAssertEqual(nano.modelCount, 1)
        XCTAssertEqual(nano.fallbackModels[0].efforts, ["low", "high"])

        let merged = nano.merge([
            CatalogModel(id: "deep", name: "deep"), CatalogModel(id: "old", name: "Old, server name"),
            CatalogModel(id: "fresh", name: "fresh"), CatalogModel(id: "image", name: "image"), CatalogModel(id: "claude", name: "claude")
        ])
        XCTAssertEqual(merged.map(\.id), ["deep", "fresh", "old"])
        XCTAssertEqual(merged[0].name, "Deep")
        XCTAssertEqual(merged[0].contextLength, 1000)
        XCTAssertEqual(merged[0].efforts, ["low", "high"])
        XCTAssertEqual(merged[1].efforts, [])

        let own = nano.merge([CatalogModel(id: "models/deep", name: "Mine", contextLength: 5, efforts: ["max"], defaultEffort: "max")])
        XCTAssertEqual(own, [CatalogModel(id: "models/deep", name: "Mine", contextLength: 5, efforts: ["max"], defaultEffort: "max",
                                         price: ModelPrice(input: 2, output: 4, cacheRead: 0.5), inputLimit: 900)])
    }

    func testPricesAndSharedNames() async throws {
        let providers = try ProviderCatalog.parse(Self.sample)
        let nano = try XCTUnwrap(providers.first { $0.id == "nano-gpt" })
        let price = try XCTUnwrap(nano.price(of: "deep"))
        XCTAssertEqual(price, ModelPrice(input: 2, output: 4, cacheRead: 0.5))
        XCTAssertEqual(price.cost(prompt: 1_000_000, completion: 500_000, cached: 500_000, cacheWrite: 0), 3.25, accuracy: 0.0001)
        XCTAssertNil(nano.price(of: "old"))

        let listed = try CatalogModel.parse(Data(#"{"data":[{"id":"a","pricing":{"prompt":"0.000001","completion":"0.000002","input_cache_read":"0.0000001"}},{"id":"b","pricing":{"prompt":null,"completion":null}},{"id":"deep"}]}"#.utf8))
        XCTAssertEqual(try XCTUnwrap(listed[0].price).input, 1, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(listed[0].price?.cacheRead), 0.1, accuracy: 0.0001)
        XCTAssertNil(listed[1].price)

        // A server outside the catalog gets the name, but never another provider's efforts or price.
        let known = await ProviderCatalog.models(in: providers)
        let deep = try XCTUnwrap(ProviderCatalog.describe(listed, using: known).first { $0.id == "deep" })
        XCTAssertEqual(deep, CatalogModel(id: "deep", name: "Deep", contextLength: 1000, inputLimit: 900))
    }

    func testSavedCopyBecomesStaleAfterADay() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let missing = await ProviderCatalog.cached(at: file)
        XCTAssertNil(missing)
        let providers = try ProviderCatalog.parse(Self.sample)
        try JSONEncoder().encode(providers).write(to: file)
        let fresh = await ProviderCatalog.cached(at: file)
        XCTAssertEqual(fresh?.providers, providers)
        XCTAssertEqual(fresh?.stale, false)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: file.path)
        let old = await ProviderCatalog.cached(at: file)
        XCTAssertEqual(old?.stale, true)
    }
}
