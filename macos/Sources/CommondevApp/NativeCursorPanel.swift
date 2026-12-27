import AppKit
import SwiftUI

/// An overlay on one observed window. Never activate the target app, move the
/// system pointer or promote this panel to a floating window.
@MainActor
final class NativeCursorPanel {
    private final class Overlay: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    struct Target {
        let windowID: CGWindowID
        let pid: pid_t
        let bounds: CGRect

        // Quartz uses the top left of display zero. AppKit uses its bottom
        // left, even when the key window is on another display.
        func frame(info: NSDictionary, primaryTop: CGFloat) -> CGRect? {
            guard windowID != kCGNullWindowID, pid > 0,
                  info[kCGWindowNumber] as? CGWindowID == windowID,
                  info[kCGWindowOwnerPID] as? pid_t == pid,
                  info[kCGWindowIsOnscreen] as? Bool == true,
                  info[kCGWindowLayer] as? Int == 0,
                  let alpha = info[kCGWindowAlpha] as? Double, alpha > 0,
                  let rectangle = info[kCGWindowBounds] as? NSDictionary,
                  let current = CGRect(dictionaryRepresentation: rectangle as CFDictionary),
                  !current.isEmpty, !current.isInfinite, current == bounds else { return nil }
            return CGRect(x: current.minX, y: primaryTop - current.maxY, width: current.width, height: current.height)
        }

        @MainActor
        func currentFrame() -> CGRect? {
            guard windowID != kCGNullWindowID,
                  let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [NSDictionary],
                  let info = windows.first, let top = NSScreen.screens.first?.frame.maxY,
                  let frame = frame(info: info, primaryTop: top),
                  NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { return nil }
            return frame
        }

        func isAdjacent(panelID: Int, order: [NSNumber]) -> Bool {
            guard panelID > 0, let index = order.firstIndex(where: { $0.intValue == panelID }),
                  index + 1 < order.count else { return false }
            return order[index + 1].uint32Value == windowID
        }

        @MainActor
        func matches(_ panel: NSPanel) -> Bool {
            guard panel.isVisible, currentFrame() == panel.frame,
                  let order = NSWindow.windowNumbers(options: .allApplications) else { return false }
            return isAdjacent(panelID: panel.windowNumber, order: order)
        }
    }

    private let cursor: AgentCursor
    private var monitor: Task<Void, Never>?
    private(set) var panel: NSPanel?
    private var opened = ContinuousClock.now
    /// False while other windows cover the whole target, so nobody can follow the cursor. macOS
    /// reports a new panel as covered for a moment, which must not cost the first flight.
    var isSeen: Bool {
        guard let panel else { return false }
        return panel.occlusionState.contains(.visible) || ContinuousClock.now - opened < .milliseconds(250)
    }

    init(cursor: AgentCursor) {
        self.cursor = cursor
    }

    func show(windowID: CGWindowID, pid: pid_t, bounds: CGRect) {
        let target = Target(windowID: windowID, pid: pid, bounds: bounds)
        if let panel, cursor.settings.visible, target.matches(panel) { return }
        hide()
        guard cursor.settings.visible, let frame = target.currentFrame() else { return }
        let panel = Overlay(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isMovable = false
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications]
        panel.setFrame(frame, display: false)

        // Verify actual WindowServer order before installing the drawing.
        // Windows ahead of the target must remain ahead of the overlay too.
        panel.order(.above, relativeTo: Int(windowID))
        guard target.matches(panel) else { panel.orderOut(nil); return }
        self.panel = panel
        opened = .now
        let content = NSHostingView(rootView: AgentCursorOverlay(cursor: cursor, bounds: bounds.size))
        content.sizingOptions = []
        panel.contentView = content

        // A moved/resized window invalidates the original observation. Only a
        // fresh call to show can bind the cursor to the new geometry.
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self else { panel.orderOut(nil); return }
                guard self.panel === panel else { return }
                guard self.cursor.settings.visible, !self.cursor.settings.background, target.matches(panel) else { self.hide(); return }
            }
        }
    }

    func hide() {
        monitor?.cancel()
        monitor = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}
