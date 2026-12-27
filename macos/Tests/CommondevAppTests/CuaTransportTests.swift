import XCTest
@testable import CommondevApp

#if DEBUG
@MainActor
final class CuaTransportTests: XCTestCase {
    private func fixture(_ script: String, timeout: Duration = .seconds(3)) throws -> CuaProcess {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cua-test-\(UUID().uuidString)")
        let source = #"""
        #!/bin/sh
        set -eu
        test "$#" = 1 && test "$1" = mcp || exit 1
        IFS= read -r line
        case "$line" in *'"method":"initialize"'*) ;; *) exit 1 ;; esac
        echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}'
        IFS= read -r line
        case "$line" in *'"method":"notifications/initialized"'*) ;; *) exit 1 ;; esac
        IFS= read -r line
        case "$line" in *'"method":"tools/call"'*) ;; *) exit 1 ;; esac
        """# + "\n" + script + "\nIFS= read -r line\n"
        try source.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try CuaProcess(fixture: url, timeout: timeout)
    }

    func testSingleHandshakeAndOrderedCallsWithFragmentedOutput() async throws {
        let transport = try fixture(#"""
        echo '{"jsonrpc":"2.0","method":"notifications/message","params":{}}'
        printf '%s' '{"jsonrpc":"2.0","id":2,"result":{"structuredContent":'
        /bin/sleep 0.04
        echo '{"snapshot_id":7},"content":[{"type":"text","text":"state"}]}}'
        IFS= read -r line
        case "$line" in *'"method":"tools/call"'*) ;; *) exit 1 ;; esac
        echo '{"jsonrpc":"2.0","id":3,"result":{"isError":false,"structuredContent":{"snapshot_id":8}}}'
        """#)
        defer { transport.close() }
        let first = Task { try await transport.call("get_window_state", ["pid": 3]) }
        let second = Task { try await transport.call("get_window_state", ["pid": 3]) }
        let replies = try await [first.value, second.value]
        XCTAssertEqual(replies.compactMap { ($0["structuredContent"] as? [String: Int])?["snapshot_id"] }.sorted(), [7, 8])
        XCTAssertEqual(replies.compactMap { ($0["content"] as? [[String: String]])?.first?["text"] }, ["state"])
    }

    func testErrorPayloadsArePrivateAndFailedActionsAreNeverRetried() async throws {
        let transport = try fixture(#"""
        echo '{"jsonrpc":"2.0","id":2,"result":{"isError":true,"content":[{"type":"text","text":"private-data"}]}}'
        IFS= read -r line
        case "$line" in *'get_window_state'*) ;; *) exit 1 ;; esac
        echo '{"jsonrpc":"2.0","id":3,"error":{"code":-1,"message":"private-data"}}'
        """#)
        defer { transport.close() }
        for tool in ["type_text", "get_window_state"] {
            do {
                _ = try await transport.call(tool, ["text": "private-data"])
                XCTFail("Unsuccessful action was reported as successful")
            } catch let error as ComputerError {
                XCTAssertFalse(error.message.contains("private-data"))
                XCTAssertTrue(error.message.contains("не подтвердил"))
            }
        }
    }

    func testPermissionsErrorUsesLocalMessage() async throws {
        let transport = try fixture(#"""
        echo '{"jsonrpc":"2.0","id":2,"result":{"isError":true,"content":[{"type":"text","text":"permissions_pending: private-data"}]}}'
        """#)
        defer { transport.close() }
        do {
            _ = try await transport.call("check_permissions", [:])
            XCTFail("Permission error accepted")
        } catch let error as ComputerError {
            XCTAssertTrue(error.message.contains("Универсальный доступ"))
            XCTAssertFalse(error.message.contains("private-data"))
        }
    }

    func testUnexpectedResponseClosesConnection() async throws {
        let transport = try fixture(#"""
        echo '{"jsonrpc":"2.0","id":9,"result":{"private-data":"ignored"}}'
        """#)
        defer { transport.close() }
        do {
            _ = try await transport.call("get_window_state", [:])
            XCTFail("Mismatched result accepted")
        } catch let error as ComputerError { XCTAssertFalse(error.message.contains("private-data")) }
    }

    func testTimeoutClosesConnectionAndRejectsFutureCalls() async throws {
        let transport = try fixture("", timeout: .milliseconds(200))
        defer { transport.close() }
        for _ in 0..<2 {
            do {
                _ = try await transport.call("get_window_state", [:])
                XCTFail("Expected a disconnected proxy")
            } catch is ComputerError {}
        }
    }

    func testCancellationReleasesActiveAndQueuedCalls() async throws {
        let transport = try fixture("")
        defer { transport.close() }
        let task = Task { try await transport.call("get_window_state", [:]) }
        try await Task.sleep(for: .milliseconds(30))
        let queued = Task { try await transport.call("get_window_state", [:]) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        do {
            _ = try await queued.value
            XCTFail("Another operation survived a stop")
        } catch is ComputerError {}
    }

    func testRejectsUnrelatedSignedExecutables() throws {
        XCTAssertThrowsError(try CuaProcess.verifySignature(of: URL(fileURLWithPath: "/bin/ls")))
    }
}
#endif
