import XCTest
import AgentCore
@testable import CommondevApp

private actor SearchUICalls {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
}

private struct SearchUIProvider: WebSearchProvider {
    let id: String
    let calls: SearchUICalls
    var requiresKey: Bool { false }
    var supportsFreshness: Bool { false }
    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        await calls.record(id)
        if id == "exa" { throw WebSearchError.http(429, 60) }
        return [WebSearchResult(title: "Source", url: "https://example.org/", provider: id)]
    }
}

final class WebSearchUITests: XCTestCase {
    func testSearchResultsAreParsedAndOnlySafeLinksAreExposed() throws {
        let json = #"[search-1] {"provider":"exa","warning":"untrusted","results":[{"title":"Example","url":"https://example.org/page","snippet":"Excerpt"},{"title":"Bad","url":"javascript:alert(1)"},{"title":"Credentials","url":"https://user:pass@example.org/"}]}"#
        let activity = try XCTUnwrap(SearchActivity.parse(json))
        XCTAssertEqual(activity.provider, "exa")
        XCTAssertEqual(activity.results[0].safeURL?.absoluteString, "https://example.org/page")
        XCTAssertNil(activity.results[1].safeURL)
        XCTAssertNil(activity.results[2].safeURL)
        XCTAssertNil(SearchActivity.parse("[other] ordinary tool output"))
    }

    func testSearchDefaultsAreIndependentOfModelSettings() throws {
        let suite = "search-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let draft = WebSearchDraft.load(defaults: defaults, readKey: { _ in "" })
        XCTAssertTrue(draft.enabled)
        XCTAssertEqual(draft.enabledProviders, WebSearchSettings.defaultProviderIDs)
        XCTAssertEqual(draft.mode.rawValue, "auto")
        XCTAssertFalse(draft.allowPaidRequests)
    }

    func testKeychainFailureLeavesFreeSearchAvailableAndRetriesOnNextTurn() throws {
        let suite = "search-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "webSearch.allowPaidRequests")
        let cache = WebSearchServiceCache()
        let failure = cache.resolve(load: {
            WebSearchDraft.load(defaults: defaults, readKey: { _ in throw CocoaError(.fileReadNoPermission) })
        })
        XCTAssertNotNil(failure.service)
        XCTAssertTrue(failure.notice?.contains("Keychain") == true)
        let retry = cache.resolve(load: { WebSearchDraft.load(defaults: defaults, readKey: { _ in "key" }) })
        XCTAssertNotNil(retry.service)
        XCTAssertNil(retry.notice)
    }

    func testCooldownPersistsBetweenTurnsAndResetsWhenSettingsChange() async throws {
        let calls = SearchUICalls()
        let providers = [SearchUIProvider(id: "exa", calls: calls), SearchUIProvider(id: "tavily", calls: calls)]
        let cache = WebSearchServiceCache()
        let factory: (WebSearchSettings) -> WebSearchService = { WebSearchService(settings: $0, providers: providers) }
        let first = try XCTUnwrap(cache.resolve(load: { WebSearchDraft() }, makeService: factory).service)
        _ = try await first.search(query: "first message")
        let second = try XCTUnwrap(cache.resolve(load: { WebSearchDraft() }, makeService: factory).service)
        XCTAssertTrue(first === second)
        _ = try await second.search(query: "second message")
        let beforeReset = await calls.ids
        XCTAssertEqual(beforeReset, ["exa", "tavily", "tavily"])
        cache.reset()
        let afterReset = try XCTUnwrap(cache.resolve(load: { WebSearchDraft() }, makeService: factory).service)
        XCTAssertFalse(first === afterReset)
        _ = try await afterReset.search(query: "third message")
        let all = await calls.ids
        XCTAssertEqual(all, ["exa", "tavily", "tavily", "exa", "tavily"])
    }

    @MainActor
    func testToolFinishedSearchResultsAppearInActivityWithLink() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(storageRoot: directory)
        model.newChat(inProject: nil)
        let id = try XCTUnwrap(model.selectedID)
        let response = WebSearchResponse(provider: "exa", results: [
            WebSearchResult(title: "Source", url: "https://example.org/", snippet: "Excerpt", provider: "exa")
        ])
        let json = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        model.handle(.toolStarted(id: "call-1", description: "web_search"), sessionID: id)
        model.handle(.toolFinished(id: "call-1", result: json), sessionID: id)
        let entries = try XCTUnwrap(model.selectedSession?.messages.filter { $0.role == "tool" })
        XCTAssertEqual(ActivityDisclosure.label(for: entries), "Веб-поиск и действия агента · 1")
        let parsed = try XCTUnwrap(SearchActivity.parse(try XCTUnwrap(entries.last).text))
        XCTAssertEqual(parsed.provider, "exa")
        XCTAssertEqual(parsed.results.first?.safeURL?.absoluteString, "https://example.org/")
    }
}
