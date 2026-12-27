import AppKit
import SwiftUI
import XCTest
@testable import CommondevApp

@MainActor
final class MainWindowTests: XCTestCase {
    /// The sidebar used to be a window of its own and could appear over other apps without the chat.
    func testSidebarBelongsToTheMainWindow() async throws {
        let app = AppModel(storageRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let chat = ChatSession(name: "fixture", projectPath: nil)
        app.sessions = [chat]
        app.selectSession(chat.id)
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1078, height: 756), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: ContentView(model: app))
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(window.childWindows?.isEmpty != false)
        let added = NSApplication.shared.windows.filter { !before.contains(ObjectIdentifier($0)) && $0 !== window && $0.isVisible }
        XCTAssertEqual(added, [])
    }
}
