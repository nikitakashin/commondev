import XCTest
@testable import AgentCore

final class WebSearchProviderParsingTests: XCTestCase {
    func testYouSearchReadsResultAfterSSELoggingNotification() throws {
        let reply = [
            ": stream started", "event: message",
            #"data: {"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info","data":"Search complete"}}"#,
            "", "event: message",
            #"data: {"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"{\"results\":{\"web\":[{\"title\":\"Example\",\"url\":\"https://example.org/\",\"description\":\"A snippet\"}]}}"}]}}"#,
            "", ""
        ].joined(separator: "\r\n")
        let results = try YouSearchProvider().parse(searchMCPResult(Data(reply.utf8)))
        XCTAssertEqual(results.first?.title, "Example")
        XCTAssertEqual(results.first?.snippet, "A snippet")
    }

    func testParallelReadsStructuredExcerpts() throws {
        let reply = #"{"jsonrpc":"2.0","id":1,"result":{"structuredContent":{"results":[{"title":"Example","url":"https://example.org/","publish_date":"2026-12-04","excerpts":["First","Second"]}]}}}"#
        let results = try ParallelSearchProvider().parse(searchMCPResult(Data(reply.utf8)))
        XCTAssertEqual(results.first?.content, "First\n\nSecond")
        XCTAssertEqual(results.first?.publishedDate, "2026-12-04")
    }

    func testExaAdvancedRejectsUnpublishedAndOutOfWindowResultsWhenFiltering() throws {
        let reply = #"{"jsonrpc":"2.0","id":1,"result":{"structuredContent":{"results":[{"title":"Inside","url":"https://example.org/inside","publishedDate":"2026-12-04T00:00:00.000Z"},{"title":"Old","url":"https://example.org/old","publishedDate":"2026-11-30"},{"title":"Unknown","url":"https://example.org/unknown"}]}}}"#
        let dates = ISO8601DateFormatter()
        let start = try XCTUnwrap(dates.date(from: "2026-12-01T00:00:00Z"))
        let end = try XCTUnwrap(dates.date(from: "2026-12-06T00:00:00Z"))
        let envelope = try searchMCPResult(Data(reply.utf8))
        XCTAssertEqual(try parseExaAdvanced(envelope).count, 3)
        XCTAssertEqual(try parseExaAdvanced(envelope, dates: start...end).map(\.title), ["Inside"])
    }
}
