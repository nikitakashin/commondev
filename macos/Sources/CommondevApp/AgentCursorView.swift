import SwiftUI

struct AgentCursorOverlay: View {
    @ObservedObject var cursor: AgentCursor
    @ObservedObject private var display: AgentCursor.Display
    let bounds: CGSize

    init(cursor: AgentCursor, bounds: CGSize) {
        self.cursor = cursor
        self.display = cursor.display
        self.bounds = bounds
    }

    // The origin is the hotspot. The tip follows the path even as the
    // arrow rotates, and stays on target at any panel or cursor size.
    private static let arrow = Path { p in
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: 4, y: -0.5), control: CGPoint(x: 1, y: -1.8))
        p.addLine(to: CGPoint(x: 24, y: 10))
        p.addQuadCurve(to: CGPoint(x: 23.5, y: 14), control: CGPoint(x: 27, y: 12))
        p.addLine(to: CGPoint(x: 15, y: 16))
        p.addQuadCurve(to: CGPoint(x: 12, y: 19), control: CGPoint(x: 13, y: 16.5))
        p.addLine(to: CGPoint(x: 8.5, y: 25))
        p.addQuadCurve(to: CGPoint(x: 4, y: 24), control: CGPoint(x: 5.5, y: 28.5))
        p.addLine(to: CGPoint(x: -0.4, y: 3))
        p.addQuadCurve(to: .zero, control: CGPoint(x: -0.9, y: 1))
        p.closeSubpath()
    }

    var body: some View {
        let prefs = cursor.settings
        let color = prefs.color
        let sample = display.sample, target = display.target, trail = display.trail, pulse = display.pulse
        Canvas { context, size in
            guard prefs.visible, bounds.width > 0, bounds.height > 0 else { return }
            let sx = size.width / bounds.width, sy = size.height / bounds.height
            func scaled(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * sx, y: point.y * sy) }

            if prefs.highlight, let target, !target.isNull {
                let rect = target.applying(CGAffineTransform(scaleX: sx, y: sy)).insetBy(dx: -3, dy: -3)
                let outline = Path(roundedRect: rect, cornerRadius: min(9, rect.height / 3))
                context.fill(outline, with: .color(color.opacity(0.10)))
                context.stroke(outline, with: .color(.white.opacity(0.8)), lineWidth: 4)
                context.stroke(outline, with: .color(color), lineWidth: 2)
            }
            guard let sample else { return }
            let point = scaled(sample.point)
            if prefs.trail {
                for (i, p) in trail.enumerated() {
                    let opacity = Double(i + 1) / Double(trail.count)
                    let radius = prefs.size * 0.18 * opacity
                    let dot = CGRect(origin: scaled(p), size: .zero).insetBy(dx: -radius, dy: -radius)
                    context.fill(Path(ellipseIn: dot), with: .color(color.opacity(0.55 * opacity)))
                }
            }
            if prefs.clickEffect, let t = pulse {
                let radius = prefs.size * (0.15 + 1.1 * t * (2 - t))
                let wave = Path(ellipseIn: CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius))
                context.fill(wave, with: .color(color.opacity(0.25 * (1 - t))))
                context.stroke(wave, with: .color(color.opacity(1 - t)), lineWidth: 2.5)
            }

            context.translateBy(x: point.x, y: point.y)
            context.rotate(by: .radians(sample.rotation))
            context.scaleBy(x: prefs.size / 26, y: prefs.size / 26)
            context.addFilter(.shadow(color: .black.opacity(0.38), radius: 2, y: 2))
            context.drawLayer { layer in
                layer.fill(Self.arrow, with: .color(color))
                layer.stroke(Self.arrow, with: .color(.white), lineWidth: 1.8)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .clipped()
    }
}

struct ComputerSettings: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var cursor: AgentCursor
    @State private var guideStatus = ""
    @State private var checkingDriver = false

    var body: some View {
        Section("Браузер") {
            SettingToggle(title: "Управлять отдельным браузером",
                          detail: "Нужен Google Chrome. Профиль временный, ваша мышь не двигается. Модель может получить текст страницы.",
                          isOn: $cursor.settings.enabled)
        }
        Section("Приложения macOS") {
            SettingToggle(title: "Управлять приложениями",
                          detail: "Агент спросит один раз на приложение и будет работать в нём до конца задачи. Перед отправкой, удалением, оплатой и Enter спросит отдельно. Модель увидит подписи и текст в окне.",
                          isOn: $cursor.nativeEnabled)
            LabeledContent("Cua Driver") {
                HStack {
                    Button("Выдать права…") {
                        do {
                            try CuaProcess.verifyInstallation()
                            let guide = Process()
                            guide.executableURL = CuaProcess.executable
                            guide.arguments = ["permissions", "grant"]
                            guide.standardOutput = FileHandle.nullDevice
                            guide.standardError = FileHandle.nullDevice
                            guide.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
                            try guide.run()
                            guideStatus = "Следуйте инструкциям CuaDriver. После выдачи прав macOS может попросить перезапустить драйвер."
                        } catch { guideStatus = error.localizedDescription }
                    }
                    Button(checkingDriver ? "Проверяю…" : "Проверить") {
                        checkingDriver = true
                        Task { @MainActor in
                            defer { checkingDriver = false }
                            do {
                                let driver = try CuaProcess()
                                defer { driver.close() }
                                try await CuaNativeWorkspace.checkPermissions(transport: driver, session: "check-" + UUID().uuidString.prefix(12))
                                guideStatus = "Cua Driver подключён. Оба системных разрешения включены."
                            } catch { guideStatus = error.localizedDescription }
                        }
                    }
                    .disabled(checkingDriver)
                }
            }
            if !guideStatus.isEmpty { Text(guideStatus).font(.callout).foregroundStyle(.secondary) }
        }
        Section {
            Picker("Где работает агент", selection: $cursor.settings.background) {
                Text("На экране").tag(false)
                Text("В фоне").tag(true)
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Открыть рабочее пространство агента") { openWindow(id: "computer") }
            }
        }
    }
}

struct CursorSettingsPane: View {
    @ObservedObject var cursor: AgentCursor

    var body: some View {
        Section {
            Toggle("Показывать курсор", isOn: $cursor.settings.visible).toggleStyle(.switch)
            if cursor.settings.visible { CursorPreview(settings: cursor.settings) }
        }
        if cursor.settings.visible {
            Section("Вид и движение") {
                Picker("Стиль движения", selection: $cursor.settings.style) {
                    ForEach(CursorSettings.Style.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Slider(value: $cursor.settings.speed, in: 0.5...2, step: 0.1) {
                    Text("Скорость")
                } minimumValueLabel: {
                    Text(Image(systemName: "tortoise"))
                } maximumValueLabel: {
                    Text("\(cursor.settings.speed, specifier: "%.1f")×").monospacedDigit()
                }.disabled(cursor.settings.smoothness == 0)
                Slider(value: $cursor.settings.smoothness, in: 0...1, step: 0.05) {
                    Text("Плавность")
                } minimumValueLabel: {
                    Text("Без анимации").font(.caption)
                } maximumValueLabel: {
                    Text(cursor.settings.smoothness, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
                Slider(value: $cursor.settings.size, in: 16...44, step: 1) {
                    Text("Размер")
                } minimumValueLabel: {
                    Text("")
                } maximumValueLabel: {
                    Text("\(Int(cursor.settings.size)) пт").monospacedDigit()
                }
                ColorPicker("Цвет", selection: Binding(
                    get: { cursor.settings.color },
                    set: { if let rgb = TideAppearance.packed($0) { cursor.settings.rgb = rgb } }
                ), supportsOpacity: false)
                Toggle("След курсора", isOn: $cursor.settings.trail).disabled(cursor.settings.smoothness == 0)
                Toggle("Волна при клике", isOn: $cursor.settings.clickEffect)
                Toggle("Подсветка цели", isOn: $cursor.settings.highlight)
            }
        }
    }
}

private struct CursorPreview: View {
    let settings: CursorSettings
    @StateObject private var preview = AgentCursor(defaults: nil)
    @State private var destination = 2
    @State private var play = 0
    @State private var error: String?
    private let icons = ["doc.text", "folder", "checkmark"]
    private let labels = ["Документ", "Папка", "Готово"]

    private struct Example: Equatable {
        var size: CGSize
        var settings: CursorSettings
        var play: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Предпросмотр").foregroundStyle(.secondary)
                Spacer()
                Button {
                    destination = destination == 2 ? 0 : 2
                    play += 1
                } label: {
                    Label("Показать пример", systemImage: "play.fill")
                }.buttonStyle(.bordered)
            }

            GeometryReader { geometry in
                let size = geometry.size
                let centers = [
                    CGPoint(x: size.width * 0.14, y: size.height * 0.57),
                    CGPoint(x: size.width * 0.50, y: size.height * 0.40),
                    CGPoint(x: size.width * 0.86, y: size.height * 0.57)
                ]
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(settings.color.opacity(0.08))
                    ForEach(icons.indices, id: \.self) { index in
                        Button {
                            destination = index
                            play += 1
                        } label: {
                            Image(systemName: icons[index])
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 42, height: 36)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                                .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                        }
                        .accessibilityLabel(labels[index])
                        .buttonStyle(.plain)
                        .position(centers[index])
                    }
                    AgentCursorOverlay(cursor: preview, bounds: size)
                }
                .task(id: Example(size: size, settings: settings, play: play)) {
                    guard size.width > 0, size.height > 0 else { return }
                    do {
                        error = nil
                        preview.settings = settings
                        let point = centers[destination]
                        if preview.position == nil || preview.position == point {
                            let start = centers[destination == 0 ? 2 : 0]
                            try await preview.move(to: start, target: nil, bounds: size, animated: false)
                        }
                        let target = CGRect(origin: point, size: .zero).insetBy(dx: -21, dy: -18)
                        try await preview.move(to: point, target: target, bounds: size, animated: true)
                        preview.click()
                    } catch is CancellationError {
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }.frame(height: 102)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }.padding(.vertical, 4)
    }
}
