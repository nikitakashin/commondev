import XCTest
@testable import AgentCore

final class WebFetchTests: XCTestCase {
    func testUnsafeLinksAreRejectedBeforeAnyNetworkLookup() throws {
        let unsafe = [
            "file:///tmp/page.html",
            "ftp://www.swift.org/about/",
            "http://localhost/",
            "https://team.internal/",
            "https://127.0.0.1/",
            "https://0x7f.0.0.1/",
            "https://[::1]/",
            "https://www.swift.org:444/about/",
            "https://user:password@www.swift.org/about/",
            "https://www.swift.org/about/?%61ccess_token=example",
            "https://www.swift.org/about/?X-Amz-Signature=example",
            "https://www.swift.org\\@another.example.net/"
        ]
        for value in unsafe {
            XCTAssertThrowsError(try PublicPageAddress.parse(value), value)
        }
        XCTAssertEqual(try PublicPageAddress.parse("https://www.swift.org/about/?lang=en#top").absoluteString,
                       "https://www.swift.org/about/?lang=en")
    }

    func testResolvedIPsMustBeGloballyRoutable() {
        XCTAssertTrue(PublicPageAddress.isPublicIPv4([1, 1, 1, 1]))
        for address: [UInt8] in [[127, 0, 0, 1], [169, 254, 169, 254], [100, 64, 0, 1],
                                 [172, 16, 0, 1], [192, 168, 1, 1], [192, 0, 2, 1]] {
            XCTAssertFalse(PublicPageAddress.isPublicIPv4(address), "\(address)")
        }
        XCTAssertTrue(PublicPageAddress.isPublicIPv6([0x26, 0x06, 0x47, 0x00] + Array(repeating: 0, count: 12)))
        XCTAssertFalse(PublicPageAddress.isPublicIPv6([0xfe, 0x80] + Array(repeating: 0, count: 14)))
        XCTAssertFalse(PublicPageAddress.isPublicIPv6([0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 12)))
        XCTAssertFalse(PublicPageAddress.isPublicIPv6(Array(repeating: 0, count: 10) + [255, 255, 127, 0, 0, 1]))
    }

    func testDisabledReadersAndInvalidLimits() async throws {
        let service = WebSearchService(settings: .init(enabledProviders: ["github", "you"], jinaReaderEnabled: false))
        do {
            _ = try await service.fetch(url: "https://www.swift.org/about/")
            XCTFail("Search-only providers cannot be used to read pages")
        } catch WebFetchError.noReaders {}
        do {
            _ = try await service.fetch(url: "https://www.swift.org/about/", maxCharacters: 999)
            XCTFail("Invalid limits must be rejected")
        } catch WebFetchError.invalidLimit {}
    }

    func testBoundRespectsUnicodeCharacters() {
        let body = "a🍎б"
        XCTAssertEqual(WebSearchService.boundedPageContent(body, maxCharacters: 4), "a")
        XCTAssertEqual(WebSearchService.boundedPageContent(body, maxCharacters: 5), "a🍎")
        XCTAssertEqual(WebSearchService.boundedPageContent(body, maxCharacters: 7), body)
    }

    func testReaderReportedRedirectDestinationMustAlsoBeSafe() async throws {
        let original = try PublicPageAddress.parse("https://www.swift.org/about/")
        for redirected in ["http://127.0.0.1/", "https://www.swift.org/?token=private"] {
            do {
                _ = try await PublicPageAddress.source(reported: redirected, original: original)
                XCTFail("Unsafe reader-reported destination was accepted")
            } catch WebFetchError.unsafeURL {}
        }
    }

    func testLiveReaderWhenExplicitlyEnabled() async throws {
        let providers = ["tavily", "exa", "parallel", "jinaReader"]
        guard let selection = ProcessInfo.processInfo.environment["COMMONDEV_WEB_FETCH_LIVE"],
              providers.contains(selection) || selection == "all" else {
            throw XCTSkip("Set COMMONDEV_WEB_FETCH_LIVE to all or one of: \(providers.joined(separator: ", "))")
        }
        for reader in selection == "all" ? providers : [selection] {
            let service = WebSearchService(settings: .init(mode: .manual, manualProvider: reader, enabledProviders: [reader],
                                                           timeout: 20, jinaReaderEnabled: reader == "jinaReader"))
            do {
                let found = try await service.fetch(url: "https://www.swift.org/about/", maxCharacters: 2_000)
                XCTAssertEqual(found.provider, reader)
                XCTAssertTrue(found.warning.contains("untrusted"), reader)
                XCTAssertTrue(found.url.contains("swift.org"), reader)
                XCTAssertTrue(found.content.localizedCaseInsensitiveContains("programming language"), reader)
                XCTAssertLessThanOrEqual(found.content.utf8.count, 2_000, reader)
            } catch {
                XCTFail("\(reader): \(error.localizedDescription)")
            }
        }
    }
}
