import AppKit
import XCTest
@testable import CommondevApp

final class NativeCursorPanelTests: XCTestCase {
    private let target = NativeCursorPanel.Target(windowID: 81, pid: 44,
                                                 bounds: CGRect(x: -400, y: -100, width: 350, height: 80))

    private var info: NSDictionary {
        [kCGWindowNumber: 81, kCGWindowOwnerPID: 44, kCGWindowIsOnscreen: true,
         kCGWindowLayer: 0, kCGWindowAlpha: 1.0, kCGWindowBounds: target.bounds.dictionaryRepresentation]
    }

    func testWindowOnDisplayAboveAndLeftOfPrimary() {
        XCTAssertEqual(target.frame(info: info, primaryTop: 1080),
                       CGRect(x: -400, y: 1100, width: 350, height: 80))
    }

    func testWrongOwnerHiddenNonNormalMovedAndResizedWindowsAreRejected() {
        for (key, value) in [
            (kCGWindowNumber, 82 as Any), (kCGWindowOwnerPID, 45), (kCGWindowIsOnscreen, false),
            (kCGWindowAlpha, 0.0), (kCGWindowLayer, 3),
            (kCGWindowBounds, target.bounds.offsetBy(dx: 1, dy: 0).dictionaryRepresentation),
            (kCGWindowBounds, target.bounds.insetBy(dx: 1, dy: 1).dictionaryRepresentation)
        ] {
            let changed = NSMutableDictionary(dictionary: info)
            changed[key] = value
            XCTAssertNil(target.frame(info: changed, primaryTop: 1080))
        }
        XCTAssertNil(target.frame(info: [:], primaryTop: 1080))
    }

    func testOnlyAcceptsAnOverlayImmediatelyAboveTheTarget() {
        XCTAssertTrue(target.isAdjacent(panelID: 7, order: [9, 7, 81, 1]))
        XCTAssertFalse(target.isAdjacent(panelID: 7, order: [7, 9, 81, 1]))
        XCTAssertFalse(target.isAdjacent(panelID: 7, order: [9, 81, 7]))
        XCTAssertFalse(target.isAdjacent(panelID: 7, order: [9, 7]))
        XCTAssertFalse(target.isAdjacent(panelID: 7, order: []))
    }
}

extension NativeCursorPanelTests {
    /// No accessibility grants, screen capture or synthetic input. Both
    /// windows are clear, click-through test panels belonging to this process.
    @MainActor
    func testOverlayIsPassiveAndRetiresOnMovement() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.screens.first else { throw XCTSkip("WindowServer required") }
        let rect = CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 150, height: 110)
        let owner = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        owner.isOpaque = false
        owner.backgroundColor = .clear
        owner.ignoresMouseEvents = true
        owner.hidesOnDeactivate = false
        owner.level = .normal
        owner.hasShadow = false
        owner.orderBack(nil)
        defer { owner.orderOut(nil) }
        let frame = owner.frame
        let quartz = CGRect(x: frame.minX, y: screen.frame.maxY - frame.maxY,
                            width: frame.width, height: frame.height)
        let cursor = AgentCursor(defaults: nil)
        let overlay = NativeCursorPanel(cursor: cursor)
        defer { overlay.hide() }
        let id = try XCTUnwrap(CGWindowID(exactly: owner.windowNumber))
        let observed = NativeCursorPanel.Target(windowID: id, pid: getpid(), bounds: quartz)
        for _ in 0..<25 where observed.currentFrame() == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(observed.currentFrame(), frame)
        overlay.show(windowID: id, pid: getpid(), bounds: quartz)
        let panel = try XCTUnwrap(overlay.panel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isFloatingPanel)
        XCTAssertEqual(panel.level, .normal)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(panel.frame, frame)
        XCTAssertTrue(panel.isVisible)
        owner.setFrameOrigin(CGPoint(x: rect.minX + 10, y: rect.minY))
        for _ in 0..<25 where overlay.panel != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(overlay.panel)
        XCTAssertFalse(panel.isVisible)
        overlay.show(windowID: id, pid: getpid(), bounds: quartz)
        XCTAssertNil(overlay.panel)
    }
}
