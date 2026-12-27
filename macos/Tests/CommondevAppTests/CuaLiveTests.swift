import AgentCore
import AppKit
import XCTest
@testable import CommondevApp

/// Opt-in only. Run in a quiet GUI session with Cua Driver permissions already
/// granted. Only a unique, disposable app receives hover, a click, text and a key.
@MainActor
final class CuaLiveTests: XCTestCase {
    private struct Observation: Decodable {
        struct Element: Decodable {
            let id, role, name: String
            let filled: Bool?
        }
        let snapshot: String
        let elements: [Element]
        func button(_ name: String) -> Element? {
            elements.first { $0.role == "AXButton" && $0.name == name }
        }

        init(_ result: ComputerUseResult) throws {
            self = try JSONDecoder().decode(Self.self, from: Data(try XCTUnwrap(result.view).utf8))
        }
    }

    func testBackgroundInputDoesNotMoveMouseOrSwitchApps() async throws {
        guard ProcessInfo.processInfo.environment["COMMONDEV_CUA_LIVE"] == "1" else {
            throw XCTSkip("Set COMMONDEV_CUA_LIVE=1 to test the installed Cua Driver with a temporary app.")
        }
        try CuaProcess.verifyInstallation()
        let nonce = UUID().uuidString.lowercased()
        let bundleID = "dev.commondev.cua-test-\(nonce)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(nonce, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try Self.buildFixture(in: root, id: bundleID)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = true
        let desktop = NSWorkspace.shared
        let originalFront = desktop.frontmostApplication?.processIdentifier
        let fixture = try await desktop.openApplication(at: app, configuration: configuration)
        guard fixture.bundleIdentifier == bundleID,
              fixture.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path else {
            return XCTFail("Unexpected application launched")
        }
        defer { if !fixture.isTerminated { fixture.forceTerminate() } }

        let counter = root.appendingPathComponent("count")
        let ready = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: counter.path), !fixture.isTerminated, ContinuousClock.now < ready {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "0")
        XCTAssertEqual(desktop.frontmostApplication?.processIdentifier, originalFront)
        _ = NSApplication.shared
        let cursor = AgentCursor(defaults: nil)
        cursor.nativeEnabled = true
        cursor.settings.background = false
        let space = ComputerWorkspace(cursor: cursor)
        defer { space.finish(clear: true) }

        var questions = [String]()
        func approve(_ request: PendingApproval) -> Bool {
            questions.append(request.title)
            let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            return request.isNative && request.location.contains(bundleID) && !fixture.isTerminated && !fixture.isActive
                && instances.count == 1 && instances.first?.processIdentifier == fixture.processIdentifier
        }
        func act(_ request: ComputerUseRequest) async throws -> Observation {
            let start = ContinuousClock.now
            let result = try await space.perform(request, approve: approve)
            print("live \(request.action): \((ContinuousClock.now - start) / .milliseconds(1)) ms · \(result.summary)")
            return try Observation(result)
        }
        let before = try await act(.init(action: "attachApp", name: bundleID))
        XCTAssertEqual(questions, ["Управлять приложением «CommondevCounter»?"])
        let mouse = NSEvent.mouseLocation
        let front = desktop.frontmostApplication?.processIdentifier
        XCTAssertEqual(front, originalFront)
        XCTAssertNotEqual(front, fixture.processIdentifier)
        let tracker = Task { @MainActor in
            while !Task.isCancelled {
                XCTAssertEqual(NSEvent.mouseLocation, mouse, "Pointer changed during the background input test")
                if NSEvent.mouseLocation != mouse { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        defer { tracker.cancel() }
        let hovered = try await act(.init(action: "hover", snapshot: before.snapshot, target: XCTUnwrap(before.button("Count 0")).id))
        // The answer to a click already shows what the click did.
        let after = try await act(.init(action: "click", snapshot: hovered.snapshot, target: XCTUnwrap(hovered.button("Count 0")).id))
        XCTAssertNotNil(after.button("Count 1"))
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "1")
        XCTAssertTrue(NSApp.windows.contains { window in
            window.isVisible && window.styleMask.contains(.nonactivatingPanel)
                && window.ignoresMouseEvents && window.frame.size == space.viewport
        }, "Expected a passive cursor overlay above the fixture")
        XCTAssertEqual(NSEvent.mouseLocation, mouse, "The physical pointer moved during the click")
        XCTAssertEqual(desktop.frontmostApplication?.processIdentifier, front)
        XCTAssertFalse(fixture.isActive)

        let field = try XCTUnwrap(after.elements.first { $0.role == "AXTextField" })
        XCTAssertNil(field.filled)
        let sample = "Привет Mac!"
        let filled = try await act(.init(action: "batch", snapshot: after.snapshot, steps: [
            .init(action: "typeText", snapshot: after.snapshot, target: field.id, text: sample),
            .init(action: "click", snapshot: after.snapshot, target: XCTUnwrap(after.button("Count 1")).id)
        ]))
        XCTAssertNotNil(filled.button("Count 2"))
        XCTAssertEqual(filled.elements.first { $0.role == "AXTextField" }?.filled, true)
        let input = root.appendingPathComponent("input")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try String(contentsOf: input, encoding: .utf8), sample)
        XCTAssertEqual(NSEvent.mouseLocation, mouse)
        XCTAssertEqual(desktop.frontmostApplication?.processIdentifier, front)

        // With the viewer open every step also refreshes the picture, and no read takes it away.
        let viewer = Task { await space.monitor() }
        defer { viewer.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        _ = try await act(.init(action: "hover", snapshot: filled.snapshot, target: field.id))
        XCTAssertNotNil(space.image)
        let typed = try await space.perform(.init(action: "screenshot"), approve: approve)
        XCTAssertNotNil(space.image)
        XCTAssertFalse(try XCTUnwrap(typed.view).contains(sample))
        let view = try Observation(typed)
        let updated = try XCTUnwrap(view.elements.first { $0.role == "AXTextField" })
        _ = try await act(.init(action: "pressKey", snapshot: view.snapshot, target: updated.id, key: "Backspace"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try String(contentsOf: input, encoding: .utf8), String(sample.dropLast()))
        XCTAssertEqual(NSEvent.mouseLocation, mouse)
        XCTAssertEqual(desktop.frontmostApplication?.processIdentifier, front)
        XCTAssertFalse(fixture.isActive)
        XCTAssertEqual(questions.count, 1, "Ordinary steps must not ask")
    }

    private static func buildFixture(in root: URL, id: String) throws -> URL {
        let app = root.appendingPathComponent("CommondevCounter.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents")
        let bin = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
                     "CFBundleName": "CommondevCounter", "CFBundleExecutable": "CommondevCounter",
                     "CFBundleVersion": "1", "NSPrincipalClass": "NSApplication"]
        let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try bytes.write(to: contents.appendingPathComponent("Info.plist"))
        let source = root.appendingPathComponent("main.swift")
        try fixtureSource.write(to: source, atomically: true, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["swiftc", "-parse-as-library", source.path, "-o", bin.appendingPathComponent("CommondevCounter").path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
        return app
    }

    private static let fixtureSource = #"""
    import AppKit

    @main
    @MainActor
    final class Counter: NSObject, NSApplicationDelegate {
        let window = NSPanel(contentRect: CGRect(x: 150, y: 150, width: 420, height: 210),
                              styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        let button = NSButton(title: "Count 0", target: nil, action: nil)
        let field = NSTextField(frame: CGRect(x: 100, y: 35, width: 220, height: 28))
        let file = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("count")
        var count = 0

        func applicationDidFinishLaunching(_ notification: Notification) {
            window.title = "Commondev counter"
            window.isRestorable = false
            button.frame = CGRect(x: 100, y: 80, width: 220, height: 50)
            button.target = self
            button.action = #selector(increment)
            window.contentView?.addSubview(button)
            field.placeholderString = "Sample"
            window.contentView?.addSubview(field)
            watchField()
            window.hidesOnDeactivate = false
            window.level = .normal
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
            window.orderBack(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.record() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { NSApp.terminate(nil) }
        }
        @objc func increment() {
            count += 1
            button.title = "Count \(count)"
            record()
        }
        func record() {
            try! String(count).write(to: file, atomically: true, encoding: .utf8)
        }
        func watchField() {
            let input = file.deletingLastPathComponent().appendingPathComponent("input")
            if (try? String(contentsOf: input, encoding: .utf8)) != field.stringValue {
                try! field.stringValue.write(to: input, atomically: true, encoding: .utf8)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.watchField() }
        }
        static func main() {
            let application = NSApplication.shared
            let counter = Counter()
            application.delegate = counter
            withExtendedLifetime(counter) { application.run() }
        }
    }
    """#
}
