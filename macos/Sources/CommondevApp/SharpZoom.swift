import AppKit
import SwiftUI

/// Keeps text sharp under `scaleEffect`. SwiftUI rasterizes text at the window's backing scale and
/// then stretches the bitmap, so the zoomed interface looks blurred. This view gives those layers
/// the real on-screen scale. SwiftUI resets the scale when text changes, so it is checked on each
/// run loop pass, both before Core Animation commits and after layout performed by the commit.
struct SharpZoom: NSViewRepresentable {
    let scale: CGFloat

    final class Anchor: NSView {
        var scale: CGFloat = 1
        private var observers: [CFRunLoopObserver] = []
        private static let coreAnimationCommitOrder = 2_000_000

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            for order in [Self.coreAnimationCommitOrder - 1, Self.coreAnimationCommitOrder + 1] {
                let observer = CFRunLoopObserverCreateWithHandler(
                    nil, CFRunLoopActivity.beforeWaiting.rawValue, true, order
                ) { [weak self] _, _ in
                    guard let self, let window = self.window, window.isVisible,
                          let layer = window.contentView?.layer else { return }
                    SharpZoom.sharpen(layer, to: window.backingScaleFactor * self.scale)
                }
                guard let observer else { continue }
                CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
                observers.append(observer)
            }
        }

        private func stop() {
            observers.forEach(CFRunLoopObserverInvalidate)
            observers.removeAll()
        }

        deinit { stop() }
    }

    /// Only layers that draw vector content are changed. Bitmaps such as images keep their scale.
    @discardableResult
    static func sharpen(_ layer: CALayer, to scale: CGFloat) -> Int {
        var changed = 0
        if NSStringFromClass(type(of: layer)).contains("CGDrawingLayer"),
           abs(layer.contentsScale - scale) > 0.001 {
            layer.contentsScale = scale
            layer.setNeedsDisplay()
            changed = 1
        }
        for child in layer.sublayers ?? [] { changed += sharpen(child, to: scale) }
        return changed
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.scale = scale
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) { view.scale = scale }
}
