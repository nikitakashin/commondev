import AgentCore
import SwiftUI
import XCTest
@testable import CommondevApp

@MainActor
final class ComputerWorkspaceTests: XCTestCase {
    private func workspace() throws -> ComputerWorkspace {
        guard let node = ProcessInfo.processInfo.environment["COMMONDEV_BROWSER_TEST_NODE"] else {
            throw XCTSkip("Set COMMONDEV_BROWSER_TEST_NODE to an absolute Node 22 path to run offline Chrome tests.")
        }
        let cursor = AgentCursor(defaults: nil, reduceMotion: { false })
        cursor.settings.enabled = true
        cursor.settings.trail = true
        cursor.settings.speed = 0.7
        return ComputerWorkspace(cursor: cursor, node: URL(fileURLWithPath: node))
    }

    func testDemoWithRealInputAndPreview() async throws {
        let space = try workspace()
        let watch = Task { await space.monitor() }
        defer { watch.cancel(); space.finish(clear: true) }
        let folder = ProcessInfo.processInfo.environment["COMMONDEV_DEMO_FRAMES"]
        let deadline = ContinuousClock.now + .seconds(20)
        var frames = 0
        var pulse = false
        var trail = false
        space.startDemo()
        while space.demonstrating, ContinuousClock.now < deadline {
            let next = ContinuousClock.now + .milliseconds(33)
            if let image = space.image {
                frames += 1
                pulse = pulse || space.cursor.display.pulse != nil
                trail = trail || !space.cursor.display.trail.isEmpty
                if let folder {
                    let content = ComputerViewport(image: image, cursor: space.cursor)
                        .frame(width: 1024, height: 640)
                        .padding(12)
                        .background(Color(nsColor: .white))
                    let frame = try XCTUnwrap(ImageRenderer(content: content).cgImage)
                    let bytes = try XCTUnwrap(NSBitmapImageRep(cgImage: frame).representation(using: .jpeg, properties: [.compressionFactor: 0.96]))
                    try bytes.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(frames).jpg"))
                }
            }
            try await ContinuousClock().sleep(until: next)
        }
        XCTAssertEqual(space.status, "Пример завершён · задача перенесена")
        XCTAssertFalse(space.active)
        XCTAssertTrue(pulse)
        XCTAssertTrue(trail)
        XCTAssertGreaterThan(frames, 10)
        XCTAssertEqual(space.image?.width, 1024)
    }

    func testBackgroundKeyboardContextMenuAndStaleSnapshot() async throws {
        let space = try workspace()
        defer { space.finish(clear: true) }
        space.cursor.settings.background = true
        @discardableResult
        func run(_ request: ComputerUseRequest) async throws -> ComputerUseResult {
            try await space.perform(request) { _ in XCTFail("Unexpected prompt on fixture"); return false }
        }
        struct View: Decodable {
            struct Item: Decodable { let id, role: String }
            let snapshot: String
            let elements: [Item]
            let text: String
            func id(_ role: String) throws -> String { try XCTUnwrap(elements.first { $0.role == role }?.id) }
        }
        func observe(_ action: String = "observe") async throws -> View {
            let result = try await run(.init(action: action))
            return try JSONDecoder().decode(View.self, from: Data(try XCTUnwrap(result.view).utf8))
        }
        try await run(.init(action: "open", url: "demo"))
        XCTAssertNil(space.image)
        let form = try await observe()
        let field = try form.id("textbox")
        try await run(.init(action: "moveTo", snapshot: form.snapshot, x: 100, y: 100))
        XCTAssertEqual(space.cursor.position, CGPoint(x: 100, y: 100))
        try await run(.init(action: "hover", snapshot: form.snapshot, target: field))
        let filled = try await run(.init(action: "batch", snapshot: form.snapshot, steps: [
            .init(action: "click", snapshot: form.snapshot, target: field),
            .init(action: "typeText", snapshot: form.snapshot, target: field, text: "A sample task"),
            .init(action: "pressKey", snapshot: form.snapshot, target: field, key: "Enter")
        ]))
        XCTAssertTrue(filled.summary.hasPrefix("Выполнено шагов: 3 из 3."))
        let board = try await observe("screenshot")
        XCTAssertNotNil(space.image)
        XCTAssertTrue(board.text.contains("A sample task"))
        do {
            try await run(.init(action: "click", snapshot: form.snapshot, target: field))
            XCTFail("Old snapshot accepted")
        } catch { XCTAssertNil(space.cursor.display.pulse) }
        do {
            try await run(.init(action: "batch", snapshot: board.snapshot, steps: [
                .init(action: "waitFor", name: "A sample task"),
                .init(action: "click", snapshot: board.snapshot, target: "missing"),
                .init(action: "waitFor", name: "Never reached")
            ]))
            XCTFail("Missing target accepted")
        } catch { XCTAssertTrue(error.localizedDescription.hasPrefix("Выполнено шагов: 1 из 3. Шаг 2 не выполнен"), error.localizedDescription) }
        let task = try board.id("draggable")
        try await run(.init(action: "doubleClick", snapshot: board.snapshot, target: task))
        try await run(.init(action: "waitFor", name: "Двойной клик"))
        try await run(.init(action: "rightClick", snapshot: board.snapshot, target: task))
        try await run(.init(action: "waitFor", name: "Контекстное меню"))
        try await run(.init(action: "dragAndDrop", snapshot: board.snapshot, target: task, to: board.id("region")))
        try await run(.init(action: "waitFor", name: "Задача перемещена"))
        space.finish(clear: true)
        XCTAssertNil(space.image)
        XCTAssertNil(space.cursor.position)
    }

    func testDeniedOpenAndDisabledWorkspace() async throws {
        let space = try workspace()
        defer { space.finish(clear: true) }
        var prompted = false
        do {
            try await space.perform(.init(action: "open", url: "https://example.org/")) { approval in
                prompted = true
                XCTAssertTrue(approval.isBrowser)
                XCTAssertEqual(approval.location, "https://example.org")
                return false
            }
            XCTFail("Executed without approval")
        } catch { XCTAssertTrue(prompted) }
        XCTAssertFalse(space.active)
        space.cursor.settings.enabled = false
        do {
            try await space.perform(.init(action: "open", url: "demo")) { _ in true }
            XCTFail("Disabled workspace opened")
        } catch { XCTAssertFalse(space.active) }
    }
}

extension ComputerWorkspaceTests {
    func testChatRoundTripAndRevocationWhileWaitingForApproval() async throws {
        let space = try workspace()
        space.cursor.settings.background = true
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineBrowserModel.self]
        let session = URLSession(configuration: config)
        let model = AppModel(storageRoot: root, computer: space) {
            OpenAICompatibleClient(endpoint: $0, model: $1, apiKey: $2, session: session)
        }
        defer { model.stop() }
        model.useFreeModel = false
        model.modelName = "offline"
        model.endpoint = "https://model.test/chat/completions"
        model.newChat(inProject: nil)
        model.setApprovalMode(.fullAccess)
        model.draft = "Exercise the test board"
        model.send()
        for _ in 0..<600 where model.approval == nil && model.isRunning {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.approval?.location, "https://example.org")
        XCTAssertEqual(model.approval?.isBrowser, true)
        XCTAssertNotNil(space.image)
        XCTAssertTrue(space.active)
        space.cursor.settings.enabled = false
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isRunning)
        XCTAssertNil(model.approval)
        XCTAssertFalse(space.hasBrowser)
        XCTAssertNil(space.image)
        let saved = try XCTUnwrap(try SessionStore(root: root).load().first)
        let savedChat = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        XCTAssertFalse(savedChat.contains("temporary-task"))
        XCTAssertFalse(savedChat.contains("Название задачи"))
        XCTAssertTrue(savedChat.contains("computer_use · pressKey"))
    }
}

/// Deterministic chat-completions provider. It must use the actual observation
/// returned by the previous tool call to locate the field and submit the form.
private final class OfflineBrowserModel: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    guard count > 0 else { break }
                    body.append(contentsOf: bytes.prefix(count))
                }
            }
            let input = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try XCTUnwrap(input["messages"] as? [[String: Any]])
            let calls: [[String: String]]
            if messages.last?["role"] as? String == "user" {
                calls = [["action": "open", "url": "demo"], ["action": "observe"]]
            } else {
                // The first line says what happened, the view follows it.
                let text = try XCTUnwrap((messages.last?["content"] as? String)?.split(separator: "\n", maxSplits: 1).last)
                let view = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                if (view["text"] as? String)?.contains("temporary-task") == true {
                    calls = [["action": "open", "url": "https://example.org/"]]
                } else {
                    let elements = try XCTUnwrap(view["elements"] as? [[String: Any]])
                    let target = try XCTUnwrap(elements.first { $0["role"] as? String == "textbox" }?["id"] as? String)
                    let snapshot = try XCTUnwrap(view["snapshot"] as? String)
                    calls = [["action": "click", "snapshot": snapshot, "target": target],
                             ["action": "typeText", "snapshot": snapshot, "target": target, "text": "temporary-task"],
                             ["action": "pressKey", "snapshot": snapshot, "target": target, "key": "Enter"],
                             ["action": "screenshot"]]
                }
            }
            let tools = try calls.enumerated().map { index, call -> [String: Any] in
                let args = String(decoding: try JSONEncoder().encode(call), as: UTF8.self)
                return ["id": UUID().uuidString, "index": index, "type": "function",
                        "function": ["name": "computer_use", "arguments": args]]
            }
            let json = try JSONSerialization.data(withJSONObject: [
                "choices": [["index": 0, "delta": ["tool_calls": tools], "finish_reason": "tool_calls"]]
            ])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("data: ".utf8) + json + Data("\n\ndata: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
