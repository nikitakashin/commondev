import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import CommondevApp

@MainActor
final class TranscriptScrollTests: XCTestCase {
    /// Distance between the end of the chat and the visible area above the message field.
    private func distance(_ scroll: NSScrollView) -> CGFloat {
        scroll.documentView!.frame.maxY + scroll.contentView.contentInsets.bottom - scroll.contentView.bounds.maxY
    }

    private func transcript(in view: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.contentView.contentInsets.bottom > 60 { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(view)
        return found.max { $0.frame.height < $1.frame.height }
    }

    func testChatFollowsApprovalsAndNewText() async throws {
        let zoom = UserDefaults.standard.object(forKey: "windowZoom")
        defer { UserDefaults.standard.set(zoom, forKey: "windowZoom") }
        for (percent, count) in [(100, 12), (140, 1), (140, 2)] {
            UserDefaults.standard.set(percent, forKey: "windowZoom")
            try await check(messages: count, label: "\(percent)%, \(count)")
        }
    }

    private func check(messages: Int, label: String) async throws {
        let app = AppModel(storageRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        var chat = ChatSession(name: "fixture", projectPath: nil)
        chat.messages = (0..<messages).map { ChatMessage(role: $0 % 2 == 0 ? "user" : "assistant", text: String(repeating: "Строка сообщения. ", count: 40)) }
        app.sessions = [chat]
        app.selectSession(chat.id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1078, height: 756), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: ContentView(model: app))
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        func settle() async throws { try await Task.sleep(nanoseconds: 250_000_000) }
        try await settle()
        let scroll = try XCTUnwrap(transcript(in: window.contentView!))
        XCTAssertLessThan(distance(scroll), 3, "\(label): start")

        app.isRunning = true
        for step in 0..<3 {
            app.sessions[0].messages.append(ChatMessage(role: "tool", text: "[\(step)] run_command"))
            app.approval = PendingApproval(title: "Выполнить команду?", location: "/tmp", bodyText: "ls -la\npwd\necho \(step)\ngit status", isEdit: false)
            try await settle()
            XCTAssertLessThan(distance(scroll), 3, "\(label): approval \(step)")
            app.approval = nil
            try await settle()
            XCTAssertLessThan(distance(scroll), 3, "\(label): after approval \(step)")
        }
        // A question right after new text and a tool call, all in one update.
        app.sessions[0].messages.append(ChatMessage(role: "assistant", text: String(repeating: "Сейчас проверю. ", count: 30)))
        app.sessions[0].messages.append(ChatMessage(role: "tool", text: "[9] run_command"))
        app.approval = PendingApproval(title: "Выполнить команду?", location: "/tmp", bodyText: "ls", isEdit: false)
        try await settle()
        XCTAssertLessThan(distance(scroll), 3, "\(label): combined")
        app.approval = nil
        app.sessions[0].messages.append(ChatMessage(role: "assistant", text: ""))
        for _ in 0..<15 {
            app.sessions[0].messages[app.sessions[0].messages.count - 1].text += String(repeating: "Новый текст ответа. ", count: 12)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try await settle()
        XCTAssertLessThan(distance(scroll), 3, "\(label): streaming")

        // Reading older messages is not interrupted by new text, only by a question.
        let clip = scroll.contentView
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 150))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        let position = clip.bounds.minY
        app.sessions[0].messages[app.sessions[0].messages.count - 1].text += String(repeating: "Ещё текст. ", count: 60)
        try await settle()
        XCTAssertEqual(clip.bounds.minY, position, accuracy: 1, "\(label): reading")
        app.approval = PendingApproval(title: "Выполнить команду?", location: "/tmp", bodyText: "ls", isEdit: false)
        try await settle()
        XCTAssertLessThan(distance(scroll), 3, "\(label): question while reading")
        app.approval = nil
        app.sessions[0].messages[app.sessions[0].messages.count - 1].text += String(repeating: "Конец. ", count: 80)
        app.isRunning = false
        try await settle()
        XCTAssertLessThan(distance(scroll), 3, "\(label): end of the task")
    }
}
