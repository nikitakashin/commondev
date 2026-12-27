import AppKit
import SwiftUI
import XCTest
@testable import CommondevApp

@MainActor
final class SharpZoomTests: XCTestCase {
    private final class Counter: ObservableObject { @Published var value = 0 }
    private struct Zoomed: View {
        @ObservedObject var counter: Counter
        var body: some View {
            Text("Agent \(counter.value)")
                .scaleEffect(1.4, anchor: .topLeading)
                .frame(width: 300, height: 100, alignment: .topLeading)
                .background { SharpZoom(scale: 1.4) }
        }
    }

    func testTextKeepsZoomedRasterScaleAfterUpdates() throws {
        let counter = Counter()
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 300, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Zoomed(counter: counter))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for value in [0, 111, 222] {
            counter.value = value
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let scales = drawingScales(try XCTUnwrap(window.contentView?.layer))
            XCTAssertFalse(scales.isEmpty)
            for scale in scales { XCTAssertEqual(scale, window.backingScaleFactor * 1.4, accuracy: 0.01) }
        }
    }

    private func drawingScales(_ layer: CALayer) -> [CGFloat] {
        let own = NSStringFromClass(type(of: layer)).contains("CGDrawingLayer") ? [layer.contentsScale] : []
        return own + (layer.sublayers ?? []).flatMap(drawingScales)
    }
}
