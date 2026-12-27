import AppKit
import ImageIO
import XCTest
@testable import CommondevApp

final class CuaWindowStateTests: XCTestCase {
    private let bounds = ["x": -330, "y": 125, "width": 100, "height": 60]

    private func row(_ index: Int = 1, _ role: String = "AXButton", snapshot: String = "s1",
                     _ overrides: CuaObject = [:]) -> CuaObject {
        let base: CuaObject = [
            "role": role, "element_index": index, "element_token": "\(snapshot):\(index)",
            "frame": ["x": -320, "y": 130, "w": 20, "h": 10], "enabled": true
        ]
        return base.merging(overrides) { _, new in new }
    }

    // Round-trip through the same JSON representation as the MCP transport.
    // AX frames use global points, including displays left of the main display.
    private func read(_ rows: [CuaObject], state: CuaObject = [:], frame: String? = nil,
                      preview: Bool = true, listed: CGRect? = nil) throws -> CuaWindowState {
        let base: CuaObject = [
            "pid": 42, "window_id": 7, "window_bounds": bounds, "ui_tree_revision": 9,
            "screenshot_frame_valid": true, "screenshot_width": 200, "screenshot_height": 120,
            "snapshot_id": "s1", "elements": rows, "on_current_space": true,
            "tree_markdown": "private-markdown", "title": "private-title"
        ]
        var reply: CuaObject = ["structuredContent": base.merging(state) { _, new in new }]
        if let frame { reply["content"] = [["type": "image", "data": frame, "mimeType": "image/png"]] }
        let data = try JSONSerialization.data(withJSONObject: reply)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? CuaObject)
        return try CuaWindowState(reply: decoded, pid: 42, window: 7, preview: preview, listed: listed)
    }

    private func label(_ text: String, x: Int = -285, y: Int = 130, depth: Int = 0) -> CuaObject {
        ["role": "AXStaticText", "value": text, "depth": depth, "frame": ["x": x, "y": y, "w": 20, "h": 10]]
    }

    private func at(x: Int = -320, y: Int) -> CuaObject { ["frame": ["x": x, "y": y, "w": 20, "h": 10]] }

    func testMapsGlobalAXCoordinatesToLocalPointsAndCapturePixels() throws {
        let state = try read([row()])
        let target = try state.element("e1")
        XCTAssertEqual(target.rect, CGRect(x: 10, y: 5, width: 20, height: 10))
        XCTAssertEqual(try state.pixel(target.center), CGPoint(x: 40, y: 20))
        XCTAssertEqual(try state.pixel(CGPoint(x: 99.95, y: 59.99)), CGPoint(x: 199, y: 119))
        for point in [CGPoint(x: -1, y: 5), CGPoint(x: 1, y: -1), CGPoint(x: 100, y: 4), CGPoint(x: 7, y: 60)] {
            XCTAssertThrowsError(try state.pixel(point))
        }
        let downscaled = try read([row()], state: ["screenshot_width": 75, "screenshot_height": 45])
        XCTAssertEqual(try downscaled.pixel(target.center), CGPoint(x: 15, y: 7))
    }

    func testRejectsMismatchedWindowOrUnverifiedFrame() {
        let invalid: [CuaObject] = [
            ["pid": 43], ["window_id": 8], ["on_current_space": false], ["degraded": true],
            ["screenshot_frame_valid": false], ["snapshot_id": ""], ["screenshot_width": 0],
            ["screenshot_height": 100_000], ["window_bounds": ["x": 0, "y": 0, "w": -1, "h": 5]]
        ]
        for state in invalid { XCTAssertThrowsError(try read([row()], state: state)) }
    }

    func testReadsWithoutAScreenshotTakeTheFrameFromTheWindowItself() throws {
        let listed = CGRect(x: -330, y: 125, width: 100, height: 60)
        let blind: CuaObject = ["window_bounds": NSNull(), "screenshot_width": NSNull(), "screenshot_height": NSNull(),
                                "screenshot_frame_valid": NSNull()]
        let state = try read([row(0, "AXWindow", ["frame": bounds]), row()], state: blind, listed: listed)
        XCTAssertEqual(state.bounds, listed)
        XCTAssertEqual(try state.element("e1").rect, CGRect(x: 10, y: 5, width: 20, height: 10))
        // Aiming by pixels is impossible without the size of a screenshot.
        XCTAssertThrowsError(try state.pixel(CGPoint(x: 20, y: 10)))
        XCTAssertThrowsError(try read([row()], state: blind, listed: listed))
        XCTAssertThrowsError(try read([row(0, "AXWindow", ["frame": bounds]), row()], state: blind,
                                      listed: listed.offsetBy(dx: 1, dy: 0)))
    }

    func testRejectsDuplicateOrNegativeElementIndices() {
        XCTAssertThrowsError(try read([row(), row(1, "AXTextField")]))
        XCTAssertThrowsError(try read([row(-1)]))
    }

    func testExcludesNestedControlsOfWebContentMenusAndDialogs() throws {
        for role in ["AXWebArea", "AXMenu", "AXSheet", "AXSystemDialog", "AXDialog"] {
            let view = try read([
                row(0, "AXApplication"),
                row(1, "AXWindow", ["parent_index": 0]),
                row(2, "AXButton", ["parent_index": 1, "title": "Открыть"]),
                row(3, role, ["parent_index": 1]),
                row(4, "AXGroup", ["parent_index": 3]),
                row(5, "AXButton", ["parent_index": 4, "title": "private-action"])
            ])
            XCTAssertEqual(view.elements.map(\.index), [2], role)
            XCTAssertFalse(try view.observation().contains("private-action"), role)
        }
    }

    func testModelReceivesOnlySafeLabelsAndLocalIDs() throws {
        let view = try read([
            row(1, "AXButton", ["title": "  Запуск\u{202E}\n ", "url": "https://private-page.test/"]),
            row(2, "AXTextField", ["label": "private-input", "value": "private-input",
                                   "title": "private-input", "description": "private-input", "placeholder": "Задача"]),
            row(3, "AXStaticText", ["parent_index": 2, "label": "private-child"]),
            row(4, "AXTextField", ["subrole": "AXSecureTextField", "value": "private-key"]),
            row(5, "AXGroup", ["label": "Пароль"]),
            row(6, "AXStaticText", ["parent_index": 5, "label": "private-subtree"]),
            row(7, "AXLink", ["in_web_content": true, "label": "private-web"]),
            row(8, "AXButton", ["enabled": false]),
            row(9, "AXButton", ["label": "user@example.org"]),
            row(10, "AXButton", snapshot: "old"),
            row(11, "AXButton", ["frame": ["x": 0, "y": 125, "width": 8, "height": 8]])
        ])
        let text = try view.observation()
        XCTAssertEqual(view.elements.map(\.index), [1, 2, 8])
        XCTAssertEqual(try view.element("e1").name, "Запуск")
        XCTAssertTrue(try view.element("e2").editable)
        XCTAssertEqual(try view.element("e2").name, "Задача")
        XCTAssertFalse(try view.element("e8").enabled)
        XCTAssertThrowsError(try view.element("s1:2"))
        XCTAssertThrowsError(try view.element(nil))
        for hidden in ["private-", "s1:", "@example", "Пароль", "element_token", "window_id"] {
            XCTAssertFalse(text.contains(hidden))
        }
        let output = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? CuaObject)
        XCTAssertEqual(output["snapshot"] as? String, view.id)
        let elements = try XCTUnwrap(output["elements"] as? [CuaObject])
        XCTAssertEqual(elements.first?["id"] as? String, "e1")
        XCTAssertEqual(elements.first?["x"] as? Int, 20)
        XCTAssertEqual(elements.first?["y"] as? Int, 10)
        // Only what differs from an ordinary button is spelled out.
        XCTAssertEqual(elements.first.map { Set($0.keys) }, ["id", "role", "name", "x", "y"])
        XCTAssertEqual(elements[1]["filled"] as? Bool, true)
        XCTAssertEqual(elements[2]["enabled"] as? Bool, false)
    }

    func testFieldsSwitchesAndStandardButtonsDescribeTheirState() throws {
        let view = try read([
            row(1, "AXTextField", ["label": "Заметка", "value": "Заметка", "placeholder": "Заметка"]),
            row(2, "AXTextField", ["subrole": "AXSearchField"]),
            row(3, "AXCheckBox", ["title": "Звук", "value": "1"]),
            row(4, "AXCheckBox", ["title": "Свет", "value": "0", "selected": false]),
            row(5, "AXButton", ["subrole": "AXCloseButton"]),
            row(6, "AXButton", ["title": "\u{100240}"])
        ])
        XCTAssertFalse(try view.element("e1").filled, "The driver reports the placeholder of an empty field as its value")
        XCTAssertTrue(try view.element("e2").search)
        XCTAssertEqual(try view.element("e2").name, "Поиск")
        XCTAssertEqual(try view.element("e3").selected, true)
        XCTAssertEqual(try view.element("e4").selected, false)
        XCTAssertNil(try view.element("e5").selected)
        XCTAssertEqual(try view.element("e5").name, "Закрыть окно")
        XCTAssertEqual(try view.element("e6").labels, [], "An icon glyph is not a name")
    }

    func testControlWithoutALabelTakesTheTextInsideIt() throws {
        let inner: CuaObject = label("Удалить всё").merging(["parent_index": 1, "depth": 2]) { $1 }
        let view = try read([row(1), row(2, "AXButton", at(y: 150)), row(3, "AXButton", ["title": "Открыть"])],
                            state: ["observations": [inner, inner.merging(["value": "Ещё текст", "parent_index": 3]) { $1 }]])
        XCTAssertEqual(try view.element("e1").name, "Удалить всё")
        XCTAssertEqual(try view.element("e1").labels, ["Удалить всё"])
        XCTAssertEqual(try view.element("e2").name, "")
        XCTAssertEqual(try view.element("e3").labels, ["Открыть"])
    }

    func testEqualControlsAreMatchedByTheirRow() throws {
        func table(_ files: [String]) throws -> CuaWindowState {
            try read(files.indices.map { row($0 + 1, "AXButton", ["title": "Удалить"].merging(at(y: 130 + $0 * 12)) { $1 }) },
                     state: ["observations": files.enumerated().map { label($1, y: 130 + $0 * 12) }])
        }
        let old = try table(["a.pdf", "b.pdf", "c.pdf"])
        let second = try old.element("e2")
        XCTAssertEqual(old.near(second), "b.pdf")
        XCTAssertEqual(try table(["b.pdf", "c.pdf"]).find(second, from: old)?.index, 1)
        XCTAssertEqual(try table(["new.pdf", "a.pdf", "b.pdf", "c.pdf"]).find(second, from: old)?.index, 3)
        XCTAssertNil(try table(["a.pdf", "c.pdf", "d.pdf"]).find(second, from: old), "The row is gone")
        XCTAssertNil(try table(["a.pdf", "b.pdf", "b.pdf"]).find(second, from: old), "Two rows fit")
        // Rows that read the same are only told apart while nothing around them moved.
        let twins = try table(["a.pdf", "a.pdf", "c.pdf"])
        let twin = try twins.element("e2")
        XCTAssertEqual(try table(["a.pdf", "a.pdf", "c.pdf"]).find(twin, from: twins)?.index, 2)
        XCTAssertNil(try table(["a.pdf", "a.pdf", "a.pdf"]).find(twin, from: twins))
        // Text of another level, such as a sidebar beside the table, does not name the row.
        let mixed = try read([row(1, "AXButton", ["title": "Удалить", "depth": 4])],
                             state: ["observations": [label("Входящие", depth: 1), label("a.pdf", x: -260, depth: 4)]])
        XCTAssertEqual(mixed.near(try mixed.element("e1")), "a.pdf")
    }

    func testSingleControlIsFoundAfterItsSurroundingsChangeButASwitchIsNeverFlippedBack() throws {
        func form(_ count: String, _ first: String, _ second: String) throws -> CuaWindowState {
            try read([row(1, "AXButton", ["title": "+"]),
                      row(2, "AXCheckBox", ["title": "Выбрать", "value": first].merging(at(y: 145)) { $1 }),
                      row(3, "AXCheckBox", ["title": "Выбрать", "value": second].merging(at(y: 160)) { $1 })],
                     state: ["observations": [label(count), label("Анна", y: 145), label("Борис", y: 160)]])
        }
        let old = try form("1", "0", "1")
        let (plus, anna, boris) = (try old.element("e1"), try old.element("e2"), try old.element("e3"))
        XCTAssertEqual(try form("2", "0", "1").find(plus, from: old)?.index, 1)
        XCTAssertEqual(try form("2", "1", "1").find(boris, from: old)?.index, 3)
        XCTAssertNil(try form("1", "1", "0").find(anna, from: old), "Someone already ticked it")
        XCTAssertNil(try form("1", "1", "0").find(boris, from: old))
        let json = try old.observation()
        XCTAssertTrue(json.contains("Анна") && json.contains("Борис"))
    }

    func testFieldWithoutANameIsDescribedByItsLabel() throws {
        let view = try read([row(1, "AXTextField", at(x: -290, y: 130)), row(2, "AXTextField", at(x: -290, y: 165))],
                            state: ["observations": [label("Имя", x: -320), label("справа", x: -260), label("Почта", x: -290, y: 150)]])
        XCTAssertEqual(view.near(try view.element("e1")), "Имя")
        XCTAssertEqual(view.near(try view.element("e2")), "Почта")
    }

    func testStaticObservationsDoNotBecomeTargetsOrRevealMaskedText() throws {
        let visible = ["x": -285, "y": 130, "w": 20, "h": 10]
        let covered = ["x": -320, "y": 130, "w": 20, "h": 10]
        let laterMask = ["x": -320, "y": 160, "w": 20, "h": 10]
        let sensitive = ["x": -285, "y": 160, "w": 20, "h": 10]
        let observations: [CuaObject] = [
            ["role": "AXStaticText", "label": "  Итог\u{202E}\n", "frame": visible],
            ["role": "AXStaticText", "value": "42", "frame": visible],
            ["role": "AXStaticText", "label": "private-child", "frame": covered, "parent_index": 1],
            ["role": "AXStaticText", "label": "private-overlap", "frame": covered],
            ["role": "AXStaticText", "label": "private-overlap-later", "frame": laterMask],
            ["role": "AXTextField", "value": "private-input", "frame": laterMask],
            ["role": "AXStaticText", "label": "user@example.com", "frame": sensitive],
            ["role": "AXStaticText", "value": "private-web", "in_web_content": true, "frame": sensitive],
            ["role": "AXStaticText", "value": "offscreen", "frame": ["x": 0, "y": 0, "w": 8, "h": 8]],
            ["role": "AXButton", "label": "Go", "frame": visible]
        ]
        let view = try read([row(1, "AXTextField")], state: ["observations": observations])
        let json = try view.observation()
        let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? CuaObject)
        XCTAssertEqual(result["text"] as? [String], ["Итог", "42"])
        XCTAssertEqual(view.elements.map(\.index), [1])
        XCTAssertFalse(json.contains("private-"))
    }

    func testRevalidationUsesNewTokenAndRejectsChangedSemanticsOrGeometry() throws {
        let initial = try read([row(1, "AXButton", ["title": "Save"])])
        let target = try initial.element("e1")
        let renewed = try read([row(1, "AXButton", snapshot: "s2", ["title": "Save"])],
                               state: ["snapshot_id": "s2"])
        XCTAssertNotEqual(initial.id, renewed.id)
        XCTAssertEqual(try renewed.element("e1").token, "s2:1")
        XCTAssertNoThrow(try renewed.validate(initial, targets: [target]))
        let changed = [
            try read([]),
            try read([row(1, "AXButton", ["title": "Delete"])]),
            try read([row(1, "AXButton", ["title": "Save", "enabled": false])]),
            try read([row(1, "AXButton", ["title": "Save", "frame": ["x": -319, "y": 130, "w": 20, "h": 10]])]),
            try read([row(1, "AXButton", ["title": "Save"]), row(2, "AXButton", ["title": "New"])]),
            try read([row(1, "AXButton", ["title": "Save"])], state: ["observations": [label("Заменить файл?")]]),
            try read([row(1, "AXButton", ["title": "Save"])], state: ["window_bounds": ["x": -330, "y": 124, "width": 100, "height": 60]])
        ]
        for fresh in changed { XCTAssertThrowsError(try fresh.validate(initial, targets: [target])) }
        let noon = try read([row()], state: ["observations": [label("12:00")]])
        XCTAssertNoThrow(try read([row()], state: ["observations": [label("12:01")]]).validate(noon, targets: [noon.element("e1")]))
        XCTAssertThrowsError(try read([row()], state: ["observations": [label("12:01", y: 140)]])
            .validate(noon, targets: [noon.element("e1")]))
    }

    func testPreviewMasksTheFieldAtRetinaScaleAndRejectsUnverifiableFrames() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        let png = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let frame = png.base64EncodedString()
        let field = row(1, "AXTextArea", ["value": "private-text"])
        let view = try read([field], frame: frame)
        let image = try XCTUnwrap(view.image)
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        func green(x: Int, y: Int) -> UInt8 { bytes[y * image.bytesPerRow + x * 4 + 1] }
        XCTAssertGreaterThan(green(x: 40, y: 20), 100)
        XCTAssertLessThan(green(x: 40, y: 100), 10)
        XCTAssertLessThan(green(x: 180, y: 20), 10)
        XCTAssertNil(try read([field], frame: frame, preview: false).image)
        XCTAssertNil(try read([field], state: ["truncated": true], frame: frame).image)
        XCTAssertNil(try read([field], state: ["observations_truncated": true], frame: frame).image)
        XCTAssertNil(try read([field], state: ["screenshot_width": 190], frame: frame).image)
        XCTAssertNil(try read([row(1, "AXTextField", ["frame": NSNull()])], frame: frame).image)
        XCTAssertNil(try read([field, ["role": "AXTextField"]], frame: frame).image)
        XCTAssertNil(try read([field, ["element_index": 2]], frame: frame).image)
        XCTAssertNil(try read([field], frame: "not-a-frame").image)
    }
}
