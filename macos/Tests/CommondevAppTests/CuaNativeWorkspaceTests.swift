import AgentCore
import AppKit
import XCTest
@testable import CommondevApp

/// A second-screen window with negative global X, a 2× capture and AX tokens
/// that expire on every read. No driver, accessibility grants or real windows.
@MainActor
private final class WindowDriver: CuaTransport {
    var pid: pid_t = 73
    let window: CGWindowID = 42
    let cursor = AgentCursor(defaults: nil, reduceMotion: { false })
    var valid = true
    var permissions = ["accessibility": true, "screen_recording": true]
    var driverCursor = false
    var title = "Fixture"
    var bounds = ["x": -200.0, "y": 50.0, "width": 400.0, "height": 200.0]
    var windowOverrides: CuaObject = [:]
    var stateOverrides: CuaObject = [:]
    var dialog = false
    var ambiguous = false
    var outcome: CuaObject = ["delivery": ["mode": "background"], "effect": "unverifiable", "route": "accessibility"]
    var bundle = "test.fixture"
    var texts: [String] = []
    /// How the fixture app reacts to an event that reached it.
    var react: (String, CuaObject) -> Void = { _, _ in }
    var elements: [CuaObject] = [
        ["element_index": 1, "role": "AXButton", "title": "Add",
         "frame": ["x": -170.0, "y": 90.0, "width": 40.0, "height": 20.0]],
        ["element_index": 2, "role": "AXTextField", "title": "Query", "value": "field-value",
         "frame": ["x": -165.0, "y": 135.0, "width": 140.0, "height": 24.0]],
        ["element_index": 3, "role": "AXButton", "title": "Done",
         "frame": ["x": 70.0, "y": 180.0, "width": 60.0, "height": 20.0]]
    ]
    private(set) var reads = 0
    private(set) var screenshots = 0
    private(set) var calls: [String] = []
    private(set) var session: String?
    private(set) var inputs: [(tool: String, args: CuaObject)] = []
    private(set) var closures = 0

    func makeWorkspace() -> CuaNativeWorkspace {
        cursor.nativeEnabled = true
        cursor.settings.background = true
        let app = NativeApplication(pid: pid, name: "Fixture", bundle: bundle, valid: { self.valid })
        let pace = CuaNativeWorkspace.Pace(pause: .milliseconds(1), quiet: .milliseconds(4), busy: .milliseconds(30),
                                           appear: .milliseconds(30), flight: 0)
        return CuaNativeWorkspace(app: app, transport: self, cursor: cursor, pace: pace)
    }

    func attach() async throws -> CuaNativeWorkspace {
        let workspace = makeWorkspace()
        var approvals = 0
        try await workspace.attach { request in
            approvals += 1
            XCTAssertTrue(request.isNative)
            XCTAssertTrue(request.untilDone)
            XCTAssertTrue(request.location.contains(self.bundle))
            XCTAssertTrue(request.location.contains("42"))
            XCTAssertTrue(request.bodyText.contains("Fixture"))
            return true
        }
        XCTAssertEqual(approvals, 1)
        XCTAssertEqual(reads, 0)
        return workspace
    }

    func call(_ tool: String, _ args: CuaObject) async throws -> CuaObject {
        XCTAssertEqual(closures, 0, "Used a closed session")
        calls.append(tool)
        let current = try XCTUnwrap(args["session"] as? String)
        if session == nil { session = current }
        XCTAssertEqual(current, session)
        XCTAssertFalse(current.isEmpty)
        switch tool {
        case "check_permissions":
            XCTAssertEqual(args["prompt"] as? Bool, false)
            return ["structuredContent": permissions]
        case "set_agent_cursor_enabled":
            XCTAssertEqual(args["enabled"] as? Bool, false)
            return ["structuredContent": ["enabled": driverCursor]]
        case "list_windows":
            XCTAssertEqual(args["pid"] as? pid_t, pid)
            XCTAssertEqual(args["on_screen_only"] as? Bool, true)
            var current: CuaObject = ["pid": pid, "window_id": window, "layer": 0, "z_index": 1,
                                      "is_on_screen": true, "title": title, "bounds": bounds]
            current.merge(windowOverrides) { _, new in new }
            var windows = [current]
            if ambiguous {
                windows.append(current.merging(["window_id": CGWindowID(83)]) { _, new in new })
            }
            if dialog {
                windows.append(["pid": pid, "window_id": CGWindowID(91), "layer": 8, "is_on_screen": true])
            }
            return ["structuredContent": ["windows": windows]]
        case "get_window_state":
            XCTAssertEqual(args["pid"] as? pid_t, pid)
            XCTAssertEqual(args["window_id"] as? CGWindowID, window)
            XCTAssertEqual(args["tree_format"] as? String, "elements")
            reads += 1
            let snapshot = "driver-\(reads)"
            let root: CuaObject = ["element_index": 0, "role": "AXWindow", "title": title, "frame": bounds]
            let rows = try ([root] + elements).map { element -> CuaObject in
                let index = try XCTUnwrap(element["element_index"] as? Int)
                return element.merging(["element_token": "\(snapshot):\(index)"]) { old, _ in old }
            }
            var state: CuaObject = ["pid": pid, "window_id": window, "snapshot_id": snapshot, "ui_tree_revision": 12, "elements": rows]
            state["observations"] = texts.enumerated().map { index, text -> CuaObject in
                ["role": "AXStaticText", "value": text, "parent_index": 0,
                 "frame": ["x": -40.0, "y": 60.0 + Double(index) * 20, "width": 90.0, "height": 16.0]]
            }
            // The real driver sends no frame at all when it takes no screenshot.
            if try XCTUnwrap(args["include_screenshot"] as? Bool) {
                screenshots += 1
                state.merge(["screenshot_frame_valid": true, "screenshot_width": 800, "screenshot_height": 400,
                             "window_bounds": bounds]) { _, new in new }
            }
            state.merge(stateOverrides) { _, new in new }
            return ["structuredContent": state]
        case "move_cursor":
            let target = try XCTUnwrap(args["target"] as? CuaObject)
            XCTAssertEqual(target["kind"] as? String, "window")
            XCTAssertEqual(target["pid"] as? pid_t, pid)
            XCTAssertEqual(target["window_id"] as? CGWindowID, window)
        case "click", "double_click", "type_text", "press_key", "scroll", "drag":
            XCTAssertEqual(args["delivery_mode"] as? String, "background")
            XCTAssertEqual(args["pid"] as? pid_t, pid)
            XCTAssertEqual(args["window_id"] as? CGWindowID, window)
            XCTAssertEqual(args["ui_tree_revision"] as? Int, 12)
            XCTAssertEqual(args["post_action_wait"] as? String, "none")
            if let token = args["element_token"] as? String { XCTAssertTrue(token.hasPrefix("driver-\(reads):"), "Expired token") }
        default:
            XCTFail("Unexpected driver action \(tool)")
            throw ComputerError.nativeUnavailable
        }
        inputs.append((tool, args))
        react(tool, args)
        if tool == "move_cursor" { return ["content": [["type": "text", "text": "Moved"]]] }
        return ["structuredContent": outcome]
    }

    func close() { closures += 1 }
}

/// The part of a view the tests read. The model gets the same JSON.
private struct View: Decodable {
    struct Item: Decodable {
        let id, role, name: String
        let near: String?
        let editable, filled, enabled, selected: Bool?
    }
    let snapshot: String
    let elements: [Item]
    let text: [String]

    init(_ json: String?) throws {
        let json = try XCTUnwrap(json)
        self = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
        XCTAssertNotNil(UUID(uuidString: snapshot))
        XCTAssertFalse(json.contains("driver-"), "Driver token in a view")
        XCTAssertFalse(json.contains("field-value"), "Field content in a view")
    }
}

@MainActor
final class CuaNativeWorkspaceTests: XCTestCase {
    private func observe(_ workspace: CuaNativeWorkspace) async throws -> String {
        let result = try await workspace.perform(.init(action: "observe"), watching: false) { _ in false }
        return try View(result.view).snapshot
    }

    @discardableResult
    private func run(_ request: ComputerUseRequest, in workspace: CuaNativeWorkspace,
                     file: StaticString = #filePath, line: UInt = #line) async throws -> (summary: String, view: View) {
        let result = try await workspace.perform(request, watching: false) { prompt in
            XCTFail("Unexpected question: \(prompt.title)", file: file, line: line)
            return false
        }
        return (result.summary, try View(result.view))
    }

    @discardableResult
    private func rejects(_ operation: () async throws -> Void,
                         file: StaticString = #filePath, line: UInt = #line) async throws -> ComputerUseFailure? {
        do {
            try await operation()
            XCTFail("Expected rejection", file: file, line: line)
        } catch let failure as ComputerUseFailure { return failure }
        catch is ComputerError {}
        return nil
    }

    private func button(_ index: Int, _ name: String, y: Double, _ extra: CuaObject = [:]) -> CuaObject {
        ["element_index": index, "role": "AXButton", "title": name,
         "frame": ["x": 60.0, "y": y, "width": 60.0, "height": 16.0]].merging(extra) { _, new in new }
    }

    func testPermissionFailuresAndRefusedAttachmentNeverReadPage() async throws {
        for missing in ["accessibility", "screen_recording"] {
            let driver = WindowDriver()
            driver.permissions[missing] = false
            let workspace = driver.makeWorkspace()
            try await rejects { try await workspace.attach { _ in XCTFail("Unexpected dialog"); return true } }
            XCTAssertEqual(driver.calls, ["check_permissions"])
            workspace.close()
        }
        for failure in ["overlay", "declined", "replaced", "renamed", "modal", "ambiguous", "hidden", "anotherSpace", "wrongOwner"] {
            let driver = WindowDriver()
            let workspace = driver.makeWorkspace()
            driver.driverCursor = failure == "overlay"
            try await rejects {
                try await workspace.attach { _ in
                    switch failure {
                    case "declined": return false
                    case "replaced": driver.windowOverrides["window_id"] = CGWindowID(20)
                    case "renamed": driver.title = "Another document"
                    case "modal": driver.dialog = true
                    case "ambiguous": driver.ambiguous = true
                    case "hidden": driver.windowOverrides["is_on_screen"] = false
                    case "anotherSpace": driver.windowOverrides["on_current_space"] = false
                    case "wrongOwner": driver.windowOverrides["pid"] = pid_t(93)
                    default: XCTFail("No prompt for driver overlay failure")
                    }
                    return true
                }
            }
            try await rejects { try await workspace.refreshPreview() }
            try await rejects { _ = try await observe(workspace) }
            XCTAssertEqual(driver.reads, 0)
            XCTAssertTrue(driver.inputs.isEmpty)
            workspace.close()
        }
    }

    func testMoveHoverAndScrollUseWindowPixelsWithoutDesktopFallback() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        func act(_ request: ComputerUseRequest) async throws -> CuaObject {
            try await run(request, in: space)
            return try XCTUnwrap(driver.inputs.last?.args)
        }
        let id = try await observe(space)
        XCTAssertEqual(driver.screenshots, 0)
        let move = try await act(.init(action: "moveTo", snapshot: id, x: 379, y: 125))
        XCTAssertEqual(move["x"] as? CGFloat, 758)
        XCTAssertEqual(move["y"] as? CGFloat, 250)
        let hover = try await act(.init(action: "hover", snapshot: id, target: "e1"))
        XCTAssertEqual(hover["x"] as? CGFloat, 100)
        XCTAssertEqual(hover["y"] as? CGFloat, 100)
        XCTAssertEqual(driver.cursor.position, CGPoint(x: 50, y: 50))
        for (dx, dy, direction, amount) in [(0, -41, "up", 2), (0, 90, "down", 3),
                                            (-1, 0, "left", 1), (5000, 0, "right", 30)] {
            let scroll = try await act(.init(action: "scroll", snapshot: id, deltaX: dx, deltaY: dy))
            XCTAssertEqual(scroll["direction"] as? String, direction)
            XCTAssertEqual(scroll["amount"] as? Int, amount)
            XCTAssertEqual(scroll["x"] as? CGFloat, 100)
            XCTAssertEqual(scroll["y"] as? CGFloat, 100)
        }
        XCTAssertEqual(driver.inputs.map(\.tool), ["move_cursor", "move_cursor", "scroll", "scroll", "scroll", "scroll"])
        XCTAssertEqual(driver.screenshots, driver.inputs.count, "Aiming by pixels needs one screenshot each")
    }

    func testOrdinaryStepsRunWithoutQuestionsAndReturnTheNewWindow() async throws {
        let driver = WindowDriver()
        driver.texts = ["Итог 0"]
        var count = 0
        driver.react = { _, _ in count += 1; driver.texts = ["Итог \(count)"] }
        let space = try await driver.attach()
        defer { space.close() }
        var id = try await observe(space)
        for (index, (action, tool)) in [("click","click"), ("doubleClick","double_click"), ("rightClick","click")].enumerated() {
            let reads = driver.reads
            let result = try await run(.init(action: action, snapshot: id, target: "e1"), in: space)
            let input = try XCTUnwrap(driver.inputs.last)
            XCTAssertEqual(input.tool, tool)
            XCTAssertEqual(input.args["button"] as? String, action == "rightClick" ? "right" : nil)
            XCTAssertEqual(input.args["element_token"] as? String, "driver-\(reads + 1):1")
            XCTAssertNotNil(driver.cursor.display.pulse)
            XCTAssertEqual(result.view.text, ["Итог \(index + 1)"])
            XCTAssertNotEqual(result.view.snapshot, id)
            XCTAssertFalse(result.summary.contains("Итог"), "Window text in the saved summary")
            id = result.view.snapshot
        }
        XCTAssertEqual(driver.screenshots, 0, "An ordinary step does not need a screenshot")
        driver.react = { _, _ in }
        let same = try await run(.init(action: "click", snapshot: id, target: "e1"), in: space)
        XCTAssertTrue(same.summary.contains("ничего не изменилось"))
    }

    func testSeveralCallsPlannedFromOneViewFindTheirControls() async throws {
        let driver = WindowDriver()
        driver.react = { _, args in
            // The first event inserts a banner: indices and positions of everything else move.
            guard driver.elements.count == 3 else { return }
            driver.elements = [self.button(1, "Banner", y: 60)] + driver.elements.enumerated().map { index, row in
                row.merging(["element_index": index + 2, "frame": ["x": -100.0, "y": 100.0 + Double(index) * 30, "width": 50.0, "height": 20.0]]) { _, new in new }
            }
        }
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        try await run(.init(action: "click", snapshot: id, target: "e1"), in: space)
        try await run(.init(action: "click", snapshot: id, target: "e3"), in: space)
        XCTAssertTrue(try XCTUnwrap(driver.inputs.last?.args["element_token"] as? String).hasSuffix(":4"))
        XCTAssertEqual(driver.cursor.position, CGPoint(x: 125, y: 120))
        driver.elements.removeAll { $0["title"] as? String == "Done" }
        let failure = try await rejects { try await run(.init(action: "click", snapshot: id, target: "e3"), in: space) }
        XCTAssertEqual(driver.inputs.count, 2)
        // The failure already carries the window as it is now, and older plans have expired.
        let view = try View(failure?.view)
        XCTAssertEqual(view.elements.map(\.name), ["Banner", "Add", "Query"])
        try await rejects { try await run(.init(action: "click", snapshot: id, target: "e1"), in: space) }
        XCTAssertEqual(driver.inputs.count, 2)
    }

    func testEqualButtonsAreToldApartByTheTextBesideThem() async throws {
        let driver = WindowDriver()
        func fill(_ files: [String]) {
            driver.texts = files
            driver.elements = files.indices.map { button($0 + 1, "Открыть", y: 60 + Double($0) * 20) }
        }
        fill(["a.pdf", "b.pdf", "c.pdf"])
        let space = try await driver.attach()
        defer { space.close() }
        let first = try await space.perform(.init(action: "observe"), watching: false) { _ in false }
        let view = try View(first.view)
        XCTAssertEqual(view.elements.map(\.near), ["a.pdf", "b.pdf", "c.pdf"])
        // The first row goes away while the model thinks. "e2" now is the button of another file.
        fill(["b.pdf", "c.pdf"])
        try await run(.init(action: "click", snapshot: view.snapshot, target: "e2"), in: space)
        XCTAssertTrue(try XCTUnwrap(driver.inputs.last?.args["element_token"] as? String).hasSuffix(":1"))
        fill(["c.pdf", "d.pdf"])
        try await rejects { try await run(.init(action: "click", snapshot: view.snapshot, target: "e2"), in: space) }
        XCTAssertEqual(driver.inputs.count, 1)
    }

    func testBatchFillsAFormAndWaitsForItsButton() async throws {
        let driver = WindowDriver()
        driver.elements[2]["enabled"] = false
        driver.react = { tool, _ in
            if tool == "type_text" {
                driver.elements[1]["value"] = "field-value Привет"
                driver.elements[2]["enabled"] = true
            } else { driver.texts = ["Готово"] }
        }
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        let steps: [ComputerUseRequest] = [
            .init(action: "typeText", snapshot: id, target: "e2", text: "Привет"),
            .init(action: "click", snapshot: id, target: "e3"),
            .init(action: "waitFor", name: "готово")
        ]
        let result = try await run(.init(action: "batch", snapshot: id, steps: steps), in: space)
        XCTAssertEqual(driver.inputs.map(\.tool), ["type_text", "click"])
        XCTAssertTrue(result.summary.hasPrefix("Выполнено шагов: 3 из 3."), result.summary)
        XCTAssertEqual(result.view.text, ["Готово"])
        XCTAssertEqual(result.view.elements.first { $0.id == "e2" }?.filled, true)
    }

    func testBatchStopsAtTheFirstFailureAndNeverStartsWithAMalformedStep() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        let add = ComputerUseRequest(action: "click", snapshot: id, target: "e1")
        for broken: ComputerUseRequest in [
            .init(action: "click", snapshot: id, target: "e88"),
            .init(action: "typeText", snapshot: id, target: "e1", text: "hello"),
            .init(action: "scroll", snapshot: id, deltaX: 10, deltaY: 10)
        ] {
            let current = try await observe(space)
            try await rejects { try await run(.init(action: "batch", snapshot: current, steps: [add, broken]), in: space) }
        }
        XCTAssertTrue(driver.inputs.isEmpty)

        driver.react = { _, _ in driver.elements.removeLast() }
        let current = try await observe(space)
        let done = ComputerUseRequest(action: "click", snapshot: current, target: "e3")
        let failure = try await rejects {
            try await run(.init(action: "batch", snapshot: current, steps: [add, done, add]), in: space)
        }
        XCTAssertEqual(driver.inputs.count, 1)
        XCTAssertTrue(try XCTUnwrap(failure?.summary).hasPrefix("Выполнено шагов: 1 из 3. Шаг 2 не выполнен"))
        XCTAssertEqual(try View(failure?.view).elements.count, 2)
    }

    func testDeliveredEventThatOpensAnotherWindowIsNotReportedAsAFailure() async throws {
        for change in ["window", "dialog"] {
            let driver = WindowDriver()
            driver.react = { _, _ in
                if change == "dialog" { driver.dialog = true } else { driver.windowOverrides["window_id"] = CGWindowID(20) }
            }
            let space = try await driver.attach()
            defer { space.close() }
            let id = try await observe(space)
            let add = ComputerUseRequest(action: "click", snapshot: id, target: "e1")
            let result = try await space.perform(.init(action: "batch", snapshot: id, steps: [add, add]), watching: false) { _ in false }
            XCTAssertEqual(driver.inputs.count, 1, change)
            XCTAssertEqual(result.view, "", "The old window must not stay in front of the model")
            XCTAssertTrue(result.summary.hasPrefix("Выполнено шагов: 1 из 2."), result.summary)
            XCTAssertTrue(result.summary.contains("не запускались"))
            try await rejects { try await run(add, in: space) }
            XCTAssertEqual(driver.inputs.count, 1, change)
        }
    }

    func testRiskyStepsAskAndShowWhatIsAtStake() async throws {
        let driver = WindowDriver()
        driver.texts = ["Анна", "отчёт.pdf"]
        driver.elements = [button(1, "Отправить", y: 60), button(2, "Delete", y: 80), button(3, "", y: 120),
                           ["element_index": 4, "role": "AXTextArea", "title": "Сообщение", "value": "field-value",
                            "frame": ["x": -190.0, "y": 150.0, "width": 140.0, "height": 60.0]],
                           ["element_index": 5, "role": "AXRow", "title": "Письмо",
                            "frame": ["x": -190.0, "y": 120.0, "width": 100.0, "height": 20.0]]]
        let space = try await driver.attach()
        defer { space.close() }
        func ask(_ request: ComputerUseRequest) async throws -> PendingApproval {
            var asked: [PendingApproval] = []
            _ = try await space.perform(request, watching: false) { asked.append($0); return true }
            XCTAssertEqual(asked.count, 1)
            return try XCTUnwrap(asked.first)
        }
        let id = try await observe(space)
        try await run(.init(action: "typeText", snapshot: id, target: "e4", text: "Привет, Анна"), in: space)
        let send = try await ask(.init(action: "click", snapshot: id, target: "e1"))
        XCTAssertEqual(send.title, "Нажать «Отправить»?")
        XCTAssertTrue(send.isNative)
        XCTAssertFalse(send.untilDone)
        XCTAssertTrue(send.bodyText.contains("рядом: Анна"))
        XCTAssertTrue(send.bodyText.contains("Агент ввёл:\nПривет, Анна"), "The person must see what is about to be sent")
        let delete = try await ask(.init(action: "click", snapshot: id, target: "e2"))
        XCTAssertTrue(delete.bodyText.contains("отчёт.pdf"))
        XCTAssertFalse(delete.bodyText.contains("Привет, Анна"), "Already answered")
        _ = try await ask(.init(action: "click", snapshot: id, target: "e3"))
        _ = try await ask(.init(action: "pressKey", snapshot: id, target: "e1", key: "Space"))
        _ = try await ask(.init(action: "pressKey", snapshot: id, target: "e4", key: "Enter"))
        _ = try await ask(.init(action: "pressKey", snapshot: id, target: "e5", key: "Delete"))
        let sent = driver.inputs.count
        for request: ComputerUseRequest in [
            .init(action: "click", snapshot: id, target: "e4"), .init(action: "click", snapshot: id, target: "e5"),
            .init(action: "pressKey", snapshot: id, target: "e4", key: "Backspace"),
            .init(action: "pressKey", snapshot: id, target: "e4", key: "Space"),
            .init(action: "pressKey", snapshot: id, target: "e5", key: "ArrowDown")
        ] { try await run(request, in: space) }
        XCTAssertEqual(driver.inputs.count, sent + 5)
    }

    func testGuardedAppsAskBeforeEveryStep() async throws {
        let driver = WindowDriver()
        driver.bundle = "com.apple.Terminal"
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        for request: ComputerUseRequest in [
            .init(action: "click", snapshot: id, target: "e1"),
            .init(action: "typeText", snapshot: id, target: "e2", text: "ls"),
            .init(action: "pressKey", snapshot: id, target: "e2", key: "Tab")
        ] {
            var asked = 0
            _ = try await space.perform(request, watching: false) { prompt in
                asked += 1
                if let text = request.text { XCTAssertTrue(prompt.bodyText.contains(text)) }
                return true
            }
            XCTAssertEqual(asked, 1, request.action)
        }
        try await run(.init(action: "scroll", snapshot: id, deltaX: 0, deltaY: 40), in: space)
        XCTAssertEqual(driver.inputs.count, 4)
    }

    func testDragChecksBothElementsAndUsesWindowPixelEndpoints() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        try await run(.init(action: "dragAndDrop", snapshot: id, target: "e1", to: "e3"), in: space)
        let drag = try XCTUnwrap(driver.inputs.last)
        XCTAssertEqual(drag.tool, "drag")
        XCTAssertEqual(drag.args["from_x"] as? CGFloat, 100)
        XCTAssertEqual(drag.args["from_y"] as? CGFloat, 100)
        XCTAssertEqual(drag.args["to_x"] as? CGFloat, 600)
        XCTAssertEqual(drag.args["to_y"] as? CGFloat, 280)
        XCTAssertEqual(drag.args["duration_ms"] as? Int, 150)
        XCTAssertEqual(driver.cursor.position, CGPoint(x: 300, y: 140))
        driver.elements[2]["title"] = "Корзина"
        let next = try await observe(space)
        var asked = false
        try await rejects {
            _ = try await space.perform(.init(action: "dragAndDrop", snapshot: next, target: "e1", to: "e3"),
                                        watching: false) { prompt in
                asked = true
                XCTAssertTrue(prompt.bodyText.contains("Add"))
                XCTAssertTrue(prompt.bodyText.contains("Корзина"))
                driver.elements[2]["title"] = "Changed"
                return true
            }
        }
        XCTAssertTrue(asked)
        XCTAssertEqual(driver.inputs.count, 1)
    }

    func testTypingAndKeysAreLiteralAndBoundToTheRevalidatedField() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        try await run(.init(action: "typeText", snapshot: id, target: "e2", text: "Тест + 1"), in: space)
        let input = try XCTUnwrap(driver.inputs.last)
        XCTAssertEqual(input.tool, "type_text")
        XCTAssertEqual(input.args["literal"] as? Bool, true)
        XCTAssertEqual(input.args["text"] as? String, "Тест + 1")
        XCTAssertEqual(input.args["element_token"] as? String, "driver-2:2")
        for (key, translated) in [("Enter", "return"), ("ArrowLeft", "left"), ("Delete", "forward_delete"),
                                  ("Escape", "escape"), ("Tab", "tab"), ("Space", "space")] {
            var asked = 0
            _ = try await space.perform(.init(action: "pressKey", snapshot: id, target: "e2", key: key), watching: false) {
                asked += 1
                return $0.isNative && $0.title.contains(key)
            }
            XCTAssertEqual(asked, key == "Enter" ? 1 : 0, key)
            let action = try XCTUnwrap(driver.inputs.last)
            XCTAssertEqual(action.tool, "press_key")
            XCTAssertEqual(action.args["key"] as? String, translated)
        }
    }

    func testInvalidInputsNeverReachAnApprovalOrDriver() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let requests: [(String) -> ComputerUseRequest] = [
            { .init(action: "moveTo", snapshot: $0, x: 400, y: 60) },
            { .init(action: "scroll", snapshot: $0, deltaX: 10, deltaY: 10) },
            { .init(action: "click", snapshot: $0, target: "e88") },
            { _ in .init(action: "click", snapshot: "expired", target: "e1") },
            { .init(action: "pressKey", snapshot: $0, target: "e2", key: "Cmd+Q") },
            { .init(action: "typeText", snapshot: $0, target: "e2", text: "password") },
            { .init(action: "typeText", snapshot: $0, target: "e2", text: "hello\n") },
            { .init(action: "typeText", snapshot: $0, target: "e1", text: "hello") }
        ]
        for request in requests {
            let id = try await observe(space)
            try await rejects { try await run(request(id), in: space) }
        }
        XCTAssertTrue(driver.inputs.isEmpty)
        XCTAssertEqual(driver.screenshots, 0)
    }

    func testDenialAndMutationsDuringApprovalPreventClick() async throws {
        for change in ["deny", "moved", "removed", "renamed", "disabled", "text", "neighbour", "window",
                       "pid", "newWindow", "dialog", "appGone", "clock"] {
            let driver = WindowDriver()
            driver.elements[0]["title"] = "Delete"
            driver.texts = ["Счёт 100 ₽", "12:30"]
            let space = try await driver.attach()
            defer { space.close() }
            let id = try await observe(space)
            let request = ComputerUseRequest(action: "click", snapshot: id, target: "e1")
            var asked = false
            func act() async throws {
                _ = try await space.perform(request, watching: false) { _ in
                    asked = true
                    switch change {
                    case "deny": return false
                    case "moved": driver.elements[0]["frame"] = ["x": -169.0, "y": 90.0, "width": 40.0, "height": 20.0]
                    case "removed": driver.elements.removeFirst()
                    case "renamed": driver.elements[0]["title"] = "Delete all"
                    case "disabled": driver.elements[0]["enabled"] = false
                    case "text": driver.texts[0] = "Счёт 9000 ₽"
                    case "neighbour": driver.elements[2]["title"] = "Other"
                    case "window": driver.bounds["x"] = -201
                    case "pid": driver.stateOverrides["pid"] = pid_t(1)
                    case "newWindow": driver.windowOverrides["window_id"] = CGWindowID(15)
                    case "dialog": driver.dialog = true
                    case "appGone": driver.valid = false
                    case "clock": driver.texts[1] = "12:31"
                    default: XCTFail("Unknown change")
                    }
                    return true
                }
            }
            if change == "clock" {
                // The time in a corner is the one thing that may move on while the person decides.
                try await act()
                XCTAssertEqual(driver.inputs.count, 1)
                continue
            }
            try await rejects { try await act() }
            XCTAssertTrue(asked, change)
            XCTAssertTrue(driver.inputs.isEmpty, change)
            XCTAssertNil(driver.cursor.display.pulse, change)
        }
    }

    func testNoClickPulseOrRetryWhenDeliveryIsRefusedOrUncertain() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let failures: [CuaObject] = [
            [:], ["effect": "suspected_noop"], ["effect": "refused"], ["success": false],
            ["ok": false], ["delivery_mode": "foreground"], ["delivery": ["mode": "foreground"]]
        ]
        for outcome in failures {
            driver.outcome = outcome
            let id = try await observe(space)
            let click = ComputerUseRequest(action: "click", snapshot: id, target: "e1")
            for _ in 0..<2 {
                try await rejects { try await run(click, in: space) }
            }
            XCTAssertNil(driver.cursor.display.pulse)
        }
        XCTAssertEqual(driver.inputs.count, failures.count)
    }

    func testFailedScreenshotInvalidatesOldObservation() async throws {
        let driver = WindowDriver()
        let space = try await driver.attach()
        defer { space.close() }
        let id = try await observe(space)
        // The fake returns AX metadata but no frame bytes.
        try await rejects { try await run(.init(action: "screenshot"), in: space) }
        try await rejects { try await run(.init(action: "click", snapshot: id, target: "e1"), in: space) }
        XCTAssertTrue(driver.inputs.isEmpty)
    }

    func testWaitForReturnsTheWindowAndCleanupIsIdempotent() async throws {
        let driver = WindowDriver()
        // The label comes after the ones a view has room for.
        driver.texts = (0..<30).map { "Строка \($0)" }
        driver.bounds["height"] = 900
        let space = try await driver.attach()
        try await run(.init(action: "waitFor", name: "строка 29"), in: space)
        let found = try await run(.init(action: "waitFor", name: "done"), in: space)
        try await run(.init(action: "click", snapshot: found.view.snapshot, target: "e1"), in: space)
        driver.elements[0]["title"] = "Delete"
        let fresh = try await observe(space)
        do {
            _ = try await space.perform(.init(action: "click", snapshot: fresh, target: "e1"),
                                        watching: false) { _ in
                driver.cursor.nativeEnabled = false
                return true
            }
            XCTFail("Permission revocation ignored")
        } catch is CancellationError {}
        driver.cursor.nativeEnabled = true
        space.close()
        space.close()
        XCTAssertEqual(driver.closures, 1)
        let count = driver.calls.count
        do {
            _ = try await observe(space)
            XCTFail("Closed workspace accepted observation")
        } catch is CancellationError {}
        XCTAssertEqual(driver.calls.count, count)
        XCTAssertEqual(driver.inputs.count, 1)
    }

    func testAnAppIsAllowedOncePerTask() async throws {
        var drivers: [WindowDriver] = []
        let cursor = AgentCursor(defaults: nil, reduceMotion: { true })
        cursor.nativeEnabled = true
        cursor.settings.background = true
        var pid: pid_t = 73
        let space = ComputerWorkspace(cursor: cursor) { _ in
            let driver = WindowDriver()
            driver.pid = pid
            drivers.append(driver)
            let current = pid
            return (NativeApplication(pid: current, name: "Fixture", bundle: "test.fixture", valid: { current == pid }), driver)
        }
        func attach(expecting questions: Int, answer: Bool = true, line: UInt = #line) async throws {
            var asked = 0
            let result = try? await space.perform(.init(action: "attachApp", name: "Fixture")) { prompt in
                asked += 1
                XCTAssertTrue(prompt.untilDone, line: line)
                return answer
            }
            XCTAssertEqual(asked, questions, line: line)
            XCTAssertEqual(result?.view != nil, answer, "Connecting already returns the window", line: line)
        }
        try await attach(expecting: 1, answer: false)
        try await attach(expecting: 1)
        try await attach(expecting: 0)
        XCTAssertEqual(drivers.dropLast().map(\.closures), [1, 1])
        space.finish()
        try await attach(expecting: 1)
        pid = 74
        drivers.removeAll()
        // The app was restarted: same name and bundle, another process.
        var asked = false
        _ = try? await space.perform(.init(action: "attachApp", name: "Fixture")) { _ in asked = true; return false }
        XCTAssertTrue(asked)
        space.finish(clear: true)
    }
}
