import SwiftUI
import XCTest
@testable import CommondevApp

final class AgentCursorTests: XCTestCase {
    private let bounds = CGSize(width: 820, height: 440)
    private let from = CGPoint(x: 80, y: 100)
    private let to = CGPoint(x: 570, y: 219)
    private let target = CGRect(x: 550, y: 207, width: 40, height: 24)

    @MainActor
    func testAllCuaStylesFinishOnTargetAndStayInsideViewport() throws {
        for style in CursorSettings.Style.allCases {
            let start = CGPoint(x: 3, y: 2), end = CGPoint(x: 818, y: 4)
            let path = try CursorPath(from: start, to: end, target: nil, bounds: bounds,
                                      settings: CursorSettings(style: style))
            XCTAssertEqual(path.samples.first?.point, start)
            XCTAssertEqual(path.samples.last?.point, end)
            XCTAssertEqual(path.samples.last?.rotation, 0)
            XCTAssertGreaterThan(path.samples.count, 5)
            XCTAssertLessThan(path.samples.count, 300)
            for sample in path.samples {
                XCTAssertTrue(CGRect(origin: .zero, size: bounds).contains(sample.point), style.title)
                XCTAssertTrue(sample.rotation.isFinite)
            }
        }
    }

    @MainActor
    func testSpeedSmoothnessArcAndDistance() throws {
        func path(distance: CGFloat, speed: Double, smooth: Double) throws -> CursorPath {
            try CursorPath(from: from, to: CGPoint(x: from.x + distance, y: from.y),
                           target: nil, bounds: bounds, settings: CursorSettings(speed: speed, smoothness: smooth))
        }
        let normal = try path(distance: 520, speed: 1, smooth: 0.5)
        let fast = try path(distance: 520, speed: 2, smooth: 0.5)
        let shorter = try path(distance: 100, speed: 1, smooth: 0.5)
        let smoother = try path(distance: 520, speed: 1, smooth: 1)
        XCTAssertEqual(normal.duration / 2, fast.duration, accuracy: 0.001)
        XCTAssertGreaterThan(normal.duration, shorter.duration)
        XCTAssertTrue(normal.samples.contains { abs($0.point.y - from.y) > 12 })
        let quarter = normal.samples.count / 4
        XCTAssertGreaterThan(normal.samples[quarter].point.x, smoother.samples[quarter].point.x)
    }

    @MainActor
    func testPreferencesPersistWithoutStoringActivity() async throws {
        let suite = "cursor-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = AgentCursor(defaults: defaults)
        XCTAssertFalse(first.settings.enabled)
        XCTAssertFalse(first.nativeEnabled)
        first.settings = CursorSettings(enabled: true, background: true, visible: false,
                                        style: .cometSwoop, speed: 1.8, smoothness: 0.4, trail: true,
                                        clickEffect: false, highlight: false, size: 30, rgb: 0x2563EB)
        try await first.move(to: to, target: target, bounds: bounds, animated: true)
        let second = AgentCursor(defaults: defaults)
        XCTAssertEqual(second.settings, first.settings)
        XCTAssertFalse(second.nativeEnabled)
        second.nativeEnabled = true
        XCTAssertTrue(AgentCursor(defaults: defaults).nativeEnabled)
        XCTAssertTrue(second.settings.enabled)
        XCTAssertNil(second.position)
        XCTAssertNil(second.display.target)
    }

    @MainActor
    func testSkippedAnimationStillEmitsExactEndpointAndReducedMotionSuppressesPulse() async throws {
        for reduced in [true, false] {
            let cursor = AgentCursor(defaults: nil, reduceMotion: { reduced })
            var events = [CGPoint]()
            try await cursor.move(to: to, target: target, bounds: bounds, animated: reduced) { events.append($0) }
            XCTAssertEqual(events, [to])
            XCTAssertEqual(cursor.position, to)
            XCTAssertEqual(cursor.display.target, target)
            XCTAssertNil(cursor.display.pulse)
            cursor.click()
            XCTAssertEqual(cursor.display.pulse == nil, reduced)
            cursor.clearTarget()
            XCTAssertNil(cursor.display.pulse)
            XCTAssertNil(cursor.display.target)
            XCTAssertEqual(cursor.position, to)
            cursor.reset()
            XCTAssertNil(cursor.position)
        }
    }

    @MainActor
    func testDragUsesPreviousHotspotAndEndsAtExactEndpoint() async throws {
        let cursor = AgentCursor(defaults: nil, reduceMotion: { false })
        cursor.settings.speed = 2
        try await cursor.move(to: from, target: nil, bounds: bounds, animated: false)
        var events = [CGPoint]()
        try await cursor.move(to: to, target: target, bounds: bounds, animated: true) { events.append($0) }
        XCTAssertEqual(events.first, from)
        XCTAssertEqual(events.last, to)
        XCTAssertGreaterThan(events.count, 2)
    }

    @MainActor
    func testStopDuringDragAndInvalidDestinationNeverTriggerClick() async throws {
        let cursor = AgentCursor(defaults: nil, reduceMotion: { false })
        var events = [CGPoint]()
        do {
            try await cursor.move(to: to, target: target, bounds: bounds, animated: true) {
                events.append($0)
                cursor.reset()
            }
            XCTFail("A reset must cancel pending steps")
        } catch is CancellationError {}
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(cursor.position)
        XCTAssertNil(cursor.display.target)
        XCTAssertNil(cursor.display.pulse)
        do {
            try await cursor.move(to: CGPoint(x: -1, y: 0), target: nil, bounds: bounds, animated: false) {
                events.append($0)
            }
            XCTFail("Out-of-viewport input was accepted")
        } catch {}
        XCTAssertEqual(events.count, 1)
    }

    @MainActor
    func testOverlayScalesTheHotspotAndCanBeHidden() async throws {
        let cursor = AgentCursor(defaults: nil)
        try await cursor.move(to: to, target: nil, bounds: bounds, animated: false)
        func colorNearTip() throws -> NSColor {
            let canvas = ZStack {
                Color.white
                AgentCursorOverlay(cursor: cursor, bounds: bounds)
            }.frame(width: bounds.width / 2, height: bounds.height / 2)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            return try XCTUnwrap(bitmap.colorAt(x: Int(to.x) + 10, y: Int(to.y) + 12)?.usingColorSpace(.sRGB))
        }
        let arrow = try colorNearTip()
        XCTAssertGreaterThan(arrow.greenComponent, arrow.redComponent + 0.15)
        cursor.settings.visible = false
        XCTAssertGreaterThan(try colorNearTip().redComponent, 0.98)
    }
}
