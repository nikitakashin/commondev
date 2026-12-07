import AppKit
import SwiftUI

enum TideAppearance {
    static let mint = 0x246C59
    static let swatches = [
        ("Мята", mint), ("Океан", 0x1B73A6), ("Ирис", 0x7855B0),
        ("Роза", 0xAC4E73), ("Янтарь", 0xA86020)
    ]

    static func sample(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func packed(_ color: Color) -> Int? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return (Int((rgb.redComponent * 255).rounded()) << 16)
            | (Int((rgb.greenComponent * 255).rounded()) << 8)
            | Int((rgb.blueComponent * 255).rounded())
    }

    static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func accent(_ rgb: Int) -> Color {
        let color = sample(rgb)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        let light = NSColor(hue: hue, saturation: saturation,
                            brightness: min(brightness, 0.76), alpha: 1)
        let dark = NSColor(hue: hue, saturation: saturation * 0.65,
                           brightness: max(0.80, brightness), alpha: 1)
        return adaptive(light: light, dark: dark)
    }

    static let canvas = adaptive(light: sample(0xF8FAF9), dark: sample(0x191F20))
    static let card = adaptive(light: .white, dark: sample(0x242B2B))
}

struct TideMark: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.28)
                    .fill(Color.accentColor.gradient)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.28).fill(.black.opacity(0.24)))
            }
            .accessibilityHidden(true)
    }
}

struct TideAccentPicker: View {
    @AppStorage("accentRGB") private var accent = TideAppearance.mint

    var body: some View {
        HStack(spacing: 7) {
                Text("Акцентный цвет")
                Spacer()
                ForEach(TideAppearance.swatches, id: \.1) { name, value in
                    Button { accent = value } label: {
                        Circle().fill(Color(nsColor: TideAppearance.sample(value)))
                            .frame(width: 23, height: 23)
                            .overlay {
                                if accent == value {
                                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain).help(name).accessibilityLabel(name)
                    .accessibilityAddTraits(accent == value ? .isSelected : [])
                }
                ColorPicker("Свой цвет", selection: Binding(
                    get: { Color(nsColor: TideAppearance.sample(accent)) },
                    set: { if let value = TideAppearance.packed($0) { accent = value } }
                ), supportsOpacity: false)
                .labelsHidden().help("Выбрать свой цвет").accessibilityLabel("Свой акцентный цвет")
        }
        .accessibilityElement(children: .contain)
    }
}

/// Hosts the overhanging sidebar in a borderless child window so the main window keeps native chrome and traffic lights.
final class FloatingSidebarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct FloatingSidebarHost<Sidebar: View>: NSViewRepresentable {
    let width: CGFloat
    let overhang: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    let scale: CGFloat
    @Binding var isFullScreen: Bool
    let sidebar: () -> Sidebar

    final class Coordinator: NSObject {
        var panel: FloatingSidebarPanel?
        var hosting: NSHostingView<Sidebar>?
        weak var parentWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []
        var width: CGFloat = 232
        var overhang: CGFloat = 28
        var topInset: CGFloat = 46
        var bottomInset: CGFloat = 22
        var scale: CGFloat = 1
        var isFullScreen = false
        var setFullScreen: (Bool) -> Void = { _ in }

        func attach(to parent: NSWindow?, sidebar: () -> Sidebar) {
            guard parentWindow !== parent else {
                if !isFullScreen {
                    hosting?.rootView = sidebar()
                }
                syncVisibilityAndFrame()
                return
            }
            detach()
            guard let parent else { return }
            parentWindow = parent

            let content = NSHostingView(rootView: sidebar())
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
            let panel = FloatingSidebarPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovable = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentView = content
            self.panel = panel
            self.hosting = content

            let currentlyFullScreen = parent.styleMask.contains(.fullScreen)
            isFullScreen = currentlyFullScreen
            if currentlyFullScreen {
                DispatchQueue.main.async { self.setFullScreen(true) }
            }
            syncVisibilityAndFrame()

            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
                self?.syncVisibilityAndFrame()
            })
            observers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: parent, queue: .main) { [weak self] _ in
                self?.syncVisibilityAndFrame()
            })
            observers.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: parent, queue: .main) { [weak self] _ in
                self?.isFullScreen = true
                self?.setFullScreen(true)
                self?.syncVisibilityAndFrame()
            })
            observers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: parent, queue: .main) { [weak self] _ in
                self?.isFullScreen = false
                self?.setFullScreen(false)
                self?.syncVisibilityAndFrame()
            })
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                self?.detach()
            })
        }

        func syncVisibilityAndFrame() {
            guard let parent = parentWindow, let panel else { return }
            let fullScreen = isFullScreen || parent.styleMask.contains(.fullScreen)
            if fullScreen {
                if panel.parent != nil { parent.removeChildWindow(panel) }
                panel.orderOut(nil)
                return
            }
            if panel.parent == nil {
                parent.addChildWindow(panel, ordered: .above)
            }
            let parentFrame = parent.frame
            let scaledWidth = width * scale
            let scaledOverhang = overhang * scale
            let scaledTop = topInset * scale
            let scaledBottom = bottomInset * scale
            let height = max(180, parentFrame.height - scaledTop - scaledBottom)
            let frame = NSRect(
                x: parentFrame.minX - scaledOverhang,
                y: parentFrame.minY + scaledBottom,
                width: scaledWidth,
                height: height
            )
            if panel.frame != frame {
                panel.setFrame(frame, display: true)
            }
        }

        func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            if let panel, let parent = parentWindow {
                parent.removeChildWindow(panel)
            }
            panel?.orderOut(nil)
            panel = nil
            hosting = nil
            parentWindow = nil
        }

        deinit {
            detach()
        }
    }

    final class AnchorView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        updateCoordinator(context.coordinator)
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window, sidebar: sidebar)
        }
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        updateCoordinator(context.coordinator)
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window, sidebar: sidebar)
        }
        context.coordinator.attach(to: view.window, sidebar: sidebar)
    }

    private func updateCoordinator(_ coordinator: Coordinator) {
        coordinator.width = width
        coordinator.overhang = overhang
        coordinator.topInset = topInset
        coordinator.bottomInset = bottomInset
        coordinator.scale = scale
        coordinator.isFullScreen = isFullScreen
        coordinator.setFullScreen = { value in
            if isFullScreen != value { isFullScreen = value }
        }
    }
}

/// This layer samples the desktop and other windows. The chat canvas stays opaque.
struct DesktopSidebarMaterial: NSViewRepresentable {
    final class Surface: NSVisualEffectView {
        var cornerRadius: CGFloat = 12 {
            didSet { if cornerRadius != oldValue { updateMask() } }
        }

        override func layout() {
            super.layout()
            updateMask()
        }

        private func updateMask() {
            guard cornerRadius > 0, bounds.width > 0, bounds.height > 0 else {
                maskImage = nil
                return
            }
            let image = NSImage(size: bounds.size, flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: self.cornerRadius, yRadius: self.cornerRadius).fill()
                return true
            }
            image.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
            image.resizingMode = .stretch
            maskImage = image
        }
    }

    var cornerRadius: CGFloat = 12

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        view.cornerRadius = cornerRadius
        if #available(macOS 26, *) {
            view.alphaValue = 0.42
        } else {
            view.alphaValue = 0.86
        }
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.cornerRadius = cornerRadius
    }
}

struct TideSidebarSurface: View {
    private let diffusionScale: CGFloat = 2.5
    var cornerRadius: CGFloat = 12
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if reduceTransparency {
                TideAppearance.canvas
            } else {
                if #available(macOS 26, *) {
                    GeometryReader { geometry in
                        let innerShape = RoundedRectangle(cornerRadius: cornerRadius / diffusionScale, style: .continuous)
                        Color.clear
                            .frame(width: geometry.size.width / diffusionScale,
                                   height: geometry.size.height / diffusionScale)
                            .glassEffect(.regular.tint(Color.accentColor.opacity(0.15)), in: innerShape)
                            .scaleEffect(diffusionScale, anchor: .topLeading)
                    }
                    .clipped()
                } else {
                    DesktopSidebarMaterial(cornerRadius: cornerRadius)
                    Color.accentColor.opacity(0.08)
                }
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TideComposerGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if reduceTransparency {
            content.background(TideAppearance.card, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.12)))
        } else if #available(macOS 26, *) {
            content
                .background(TideAppearance.canvas.opacity(0.22), in: shape)
                .glassEffect(.clear.tint(Color.accentColor.opacity(0.09)), in: shape)
        } else {
            content.background(.thinMaterial, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.09)))
        }
    }
}

extension View {
    @ViewBuilder
    func tideWindowBackground() -> some View {
        if #available(macOS 26, *) {
            // The chat is opaque. Only the sidebar's separate panel uses a desktop backdrop.
            containerBackground(TideAppearance.canvas, for: .window)
        } else {
            self
        }
    }

    @ViewBuilder
    func tideActionStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}
