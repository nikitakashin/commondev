import Foundation
import XCTest
@testable import AgentCore

final class ComputerUseTests: XCTestCase {
    func testOnlyDocumentedArgumentsAreAccepted() throws {
        let requests: [ComputerUseRequest] = [
            .init(action: "attachApp", name: "com.apple.calculator"),
            .init(action: "open", url: "demo"),
            .init(action: "open", url: "https://example.org"),
            .init(action: "observe"), .init(action: "screenshot"), .init(action: "waitFor", name: "Готово"),
            .init(action: "moveTo", snapshot: "snap", x: 12, y: 34),
            .init(action: "scroll", snapshot: "snap", deltaX: 0, deltaY: -120),
            .init(action: "dragAndDrop", snapshot: "snap", target: "a", to: "b"),
            .init(action: "pressKey", snapshot: "snap", target: "a", key: "Enter"),
            .init(action: "typeText", snapshot: "snap", target: "a", text: "Привет!"),
            .init(action: "batch", snapshot: "snap", steps: [
                .init(action: "typeText", snapshot: "snap", target: "a", text: "Привет!"),
                .init(action: "click", snapshot: "snap", target: "b"),
                .init(action: "scroll", snapshot: "snap", deltaX: 0, deltaY: 40),
                .init(action: "waitFor", name: "Готово")
            ])
        ] + ["click", "rightClick", "doubleClick", "hover"].map {
            ComputerUseRequest(action: $0, snapshot: "snap", target: "a")
        }
        for request in requests {
            let data = try JSONEncoder().encode(request)
            XCTAssertEqual(ComputerUseRequest.parse(String(decoding: data, as: UTF8.self)), request)
        }
        guard case let .object(function) = ComputerUseRequest.tool["function"],
              case let .object(schema) = function["parameters"],
              case let .object(properties) = schema["properties"],
              case let .object(action) = properties["action"] else { return XCTFail("Missing schema") }
        XCTAssertEqual(action["enum"], .array(Set(requests.map(\.action)).sorted().map(JSONValue.string)))
        // A step may leave out the snapshot of its batch.
        XCTAssertEqual(
            ComputerUseRequest.parse(#"{"action":"batch","snapshot":"snap","steps":[{"action":"click","target":"a"}]}"#),
            .init(action: "batch", snapshot: "snap", steps: [.init(action: "click", snapshot: "snap", target: "a")]))
        func batch(_ steps: String) -> String { #"{"action":"batch","snapshot":"snap","steps":[\#(steps)]}"# }
        let click = #"{"action":"click","target":"a"}"#
        XCTAssertNotNil(ComputerUseRequest.parse(batch(Array(repeating: click, count: 20).joined(separator: ","))))
        for invalid in [
            batch(""),
            batch(Array(repeating: click, count: 21).joined(separator: ",")),
            batch(batch(click)),
            batch(#"{"action":"open","url":"demo"}"#),
            batch(#"{"action":"click","snapshot":"other","target":"a"}"#),
            batch(#"{"action":"click","target":"a","x":1}"#),
            batch(#"{"action":"typeText","target":"a","text":""}"#),
            batch(#""click""#),
            #"{"action":"batch","steps":[{"action":"click","target":"a"}]}"#,
            #"{"action":"click","snapshot":"snap","target":"a","steps":[]}"#,
            #"{"action":"attachApp","name":"TextEdit","delivery_mode":"foreground"}"#,
            #"{"action":"attachApp","pid":1}"#,
            #"{"action":"open","url":"file:///etc/hosts"}"#,
            #"{"action":"open","url":"javascript:alert(1)"}"#,
            #"{"action":"open","url":"https://name:secret@example.org"}"#,
            #"{"action":"click","target":"a"}"#,
            #"{"action":"click","snapshot":"snap","target":null}"#,
            #"{"action":"click","snapshot":"snap","target":"a","x":2,"y":1}"#,
            #"{"action":"scroll","snapshot":"snap","deltaX":0,"deltaY":999999999}"#,
            #"{"action":"moveTo","snapshot":"snap","x":false,"y":1}"#,
            #"{"action":"pressKey","snapshot":"snap","target":"a","key":"Meta+R"}"#,
            #"{"action":"dragAndDrop","snapshot":"snap","target":"a"}"#,
            #"{"action":"typeText","snapshot":"snap","target":"a","text":""}"#,
            #"{"action":"waitFor","name":" "}"#,
            #"{"action":"observe","extra":true}"#,
            #"{"action":"evaluate"}"#,
            "{"
        ] {
            XCTAssertNil(ComputerUseRequest.parse(invalid), invalid)
            let call = OpenAIToolCall(id: "id", name: "computer_use", argumentsJSON: invalid)
            XCTAssertEqual(call.historyArguments, "{}")
            XCTAssertEqual(call.activityName, "computer_use")
        }
    }

    func testDispatchAndRedactionBeforeFirstCheckpoint() async throws {
        var actions = [String]()
        var starts = [String]()
        var checkpoints = 0
        let agent = LiveAgent(workspace: FileManager.default.temporaryDirectory, client: client(enabled: true),
                              onEvent: { event in
            XCTAssertFalse(String(describing: event).contains("ephemeral-page"))
            if case .toolStarted(_, let description) = event { starts.append(description) }
            if case .conversation(let history) = event {
                checkpoints += 1
                let transcript = String(describing: history)
                XCTAssertFalse(transcript.contains("private-"))
                XCTAssertTrue(transcript.contains("typeText"))
            }
        }, approve: { _ in false }, computerUse: { request in
            XCTAssertGreaterThan(checkpoints, 0)
            actions.append(request.action)
            if request.action == "observe" { return ComputerUseResult("Осмотрено", view: "ephemeral-page") }
            if request.action == "typeText" { XCTAssertEqual(request.text, "private-text") }
            if request.action == "open" { XCTAssertEqual(request.url, "https://example.org/private-page") }
            return ComputerUseResult("ok")
        })
        let answer = try await agent.run(task: "test")
        XCTAssertEqual(answer, "done")
        XCTAssertEqual(actions, ["open", "observe", "typeText"])
        XCTAssertEqual(starts, ["computer_use · open", "computer_use · observe", "computer_use · typeText", "computer_use"])
    }

    func testOnlyTheLatestViewReachesTheModelAndNoneIsSaved() async throws {
        var step = 0
        let agent = LiveAgent(workspace: FileManager.default.temporaryDirectory, client: client(route: "views"),
                              onEvent: { XCTAssertFalse(String(describing: $0).contains("view-")) },
                              approve: { _ in false }, computerUse: { _ in
            step += 1
            switch step {
            case 1: return ComputerUseResult("Сделано", view: "view-1")
            case 2: throw ComputerUseFailure("Не вышло", view: "view-2")
            default: return ComputerUseResult("Окно сменилось", view: "")
            }
        })
        let answer = try await agent.run(task: "test")
        XCTAssertEqual(answer, "done")
        XCTAssertEqual(step, 3)
    }

    func testDisabledAndReadOnlyRejectEvenUnadvertisedCalls() async throws {
        for readOnly in [false, true] {
            var errors = [String]()
            let forbidden: ComputerUseHandler = { _ in XCTFail("Unexpected browser call"); return ComputerUseResult("bad") }
            let agent = LiveAgent(workspace: FileManager.default.temporaryDirectory, client: client(enabled: false),
                                  readOnly: readOnly, onEvent: { event in
                if case let .toolFinished(_, result) = event { errors.append(result) }
            }, approve: { _ in true }, computerUse: readOnly ? forbidden : nil)
            _ = try await agent.run(task: "test")
            XCTAssertEqual(errors.count, 4)
            XCTAssertTrue(errors.allSatisfy { $0.contains("Неизвестный инструмент") })
        }
    }

    func testCancellationStopsCurrentAndQueuedInput() async throws {
        let started = expectation(description: "browser started")
        let agent = LiveAgent(workspace: FileManager.default.temporaryDirectory, client: client(enabled: true),
                              onEvent: { _ in }, approve: { _ in false }, computerUse: { request in
            XCTAssertEqual(request.action, "open")
            started.fulfill()
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return ComputerUseResult("bad")
        })
        let run = Task { try await agent.run(task: "test") }
        await fulfillment(of: [started], timeout: 5)
        run.cancel()
        do {
            _ = try await run.value
            XCTFail("Browser action was not cancelled")
        } catch is CancellationError {}
    }

    func testUltracodeOnlyExposesBrowserToImplementer() async throws {
        let result = try await UltracodeRunner.run(
            task: "check roles", workspace: FileManager.default.temporaryDirectory, client: client(enabled: nil),
            maxModelCalls: 16, global: true, computerUse: { _ in ComputerUseResult("ok") }, onEvent: { _ in }, approve: { _, _ in false }
        )
        XCTAssertEqual(result.research, ["no browser"])
        XCTAssertEqual(result.answer, "browser")
        XCTAssertEqual(result.review, "no browser")
    }

    private func client(enabled: Bool?) -> OpenAICompatibleClient {
        client(route: enabled.map(String.init) ?? "roles")
    }

    private func client(route: String) -> OpenAICompatibleClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ComputerUseProvider.self]
        return OpenAICompatibleClient(endpoint: URL(string: "https://example.test/\(route)")!,
                                      model: "test", session: URLSession(configuration: config))
    }
}

private final class ComputerUseProvider: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(contentsOf: buffer.prefix(n))
            }
        }
        let payload = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
        let tools = payload["tools"] as? [[String: Any]] ?? []
        let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        let hasBrowser = names.contains("computer_use")
        let route = request.url?.lastPathComponent
        if route != "roles" { XCTAssertEqual(hasBrowser, route != "false") }
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("private-"))
        let messages = payload["messages"] as! [[String: Any]]
        let delta: [String: Any]
        let finish: String
        if route == "roles" {
            delta = ["content": tools.isEmpty ? #"{"tasks":["research"]}"# : (hasBrowser ? "browser" : "no browser")]
            finish = "stop"
        } else if route == "views" {
            let results = messages.filter { $0["role"] as? String == "tool" }.map { $0["content"] as? String ?? "" }
            let expected = [[], ["Сделано\nview-1"], ["Сделано", "Ошибка: Не вышло\nview-2"],
                            ["Сделано", "Ошибка: Не вышло", "Окно сменилось\n"]]
            XCTAssertEqual(results, expected[min(results.count, 3)])
            finish = results.count < 3 ? "tool_calls" : "stop"
            delta = results.count == 3 ? ["content": "done"] : ["tool_calls": [
                ["index": 0, "id": "call-\(results.count)", "type": "function",
                 "function": ["name": "computer_use", "arguments": #"{"action":"click","snapshot":"snap","target":"a"}"#]] as [String: Any]
            ]]
        } else if messages.last?["role"] as? String == "user" {
            let args = [
                #"{"action":"open","url":"https://example.org/private-page"}"#,
                #"{"action":"observe"}"#,
                #"{"action":"typeText","snapshot":"snap","target":"a","text":"private-text"}"#,
                #"{"action":"private-unknown"}"#
            ]
            delta = ["tool_calls": args.enumerated().map { index, arg -> [String: Any] in
                ["index": index, "id": "id-\(index)", "type": "function",
                 "function": ["name": "computer_use", "arguments": arg]]
            }]
            finish = "tool_calls"
        } else {
            if hasBrowser { XCTAssertTrue(messages.contains { $0["content"] as? String == "Осмотрено\nephemeral-page" }) }
            delta = ["content": "done"]
            finish = "stop"
        }
        let json = try! JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "delta": delta, "finish_reason": finish]]])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("data: ".utf8) + json + Data("\n\ndata: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
