import JavaScriptCore
import SwiftUI

struct CursorSettings: Codable, Equatable {
    enum Style: String, Codable, CaseIterable {
        case signatureArc = "signature_arc", springSettle = "spring_settle"
        case magnetic, cometSwoop = "comet_swoop", adaptive, classic

        var title: String {
            switch self {
            case .signatureArc: return "Плавная дуга"
            case .springSettle: return "Пружина"
            case .magnetic: return "Притяжение"
            case .cometSwoop: return "Комета"
            case .adaptive: return "Адаптивный"
            case .classic: return "Классический"
            }
        }
    }

    var enabled = false
    var background = false
    var visible = true
    var style: Style = .signatureArc
    var speed = 1.0
    var smoothness = 0.65
    var trail = false
    var clickEffect = true
    var highlight = true
    var size = 26.0
    var rgb = 0x147666
    var color: Color { Color(nsColor: TideAppearance.sample(rgb)) }

    var valid: Bool {
        (0.5...2).contains(speed) && (0...1).contains(smoothness)
            && (16...44).contains(size) && (0...0xffffff).contains(rgb)
    }
}

struct CursorSample {
    let point: CGPoint
    var rotation = 0.0
}

/// The only code evaluated here is bundled Cua 0.1.0 and this numerical adapter.
/// No DOM, selectors, names or page scripts enter the JavaScriptCore context.
@MainActor
struct CursorPath {
    let duration: TimeInterval
    let samples: [CursorSample]

    private static let plan: JSValue? = {
        guard let url = Bundle.module.url(forResource: "cua-motion", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { return nil }
        context.evaluateScript(source, withSourceURL: url)
        guard context.exception == nil else { return nil }
        return context.evaluateScript("""
        (style, from, to, target, seed, smooth, width, height) => {
            const path = planMove({style, timing: "fitts"}, {from, to, target, seed});
            const seconds = path.duration();
            const count = Math.ceil(seconds * 120);
            const points = [];
            for (let i = 0; i <= count; ++i) {
                const u = i / count;
                const t = u + smooth * (u*u*(3-2*u) - u);
                points.push(path.sampleAt(t * seconds));
            }
            // Compress the excursion of the whole curve when a turn would go
            // outside the viewport. Clipping individual samples spoils the arc.
            for (const [axis, extent] of [["x", width], ["y", height]]) {
                const line = i => from[axis] + (to[axis] - from[axis]) * i / count;
                const low = Math.min(from[axis], to[axis], 8);
                const high = Math.max(from[axis], to[axis], extent - 8);
                let scale = 1;
                for (let i = 1; i < count; ++i) {
                    const p = points[i][axis], b = line(i);
                    if (p < low) scale = Math.min(scale, (b-low)/(b-p));
                    if (p > high) scale = Math.min(scale, (high-b)/(p-b));
                }
                if (scale < 1) {
                    for (let i = 1; i < count; ++i)
                        points[i][axis] = line(i) + scale * (points[i][axis] - line(i));
                }
            }
            return [seconds, ...points.flatMap(p => [p.x, p.y, p.heading - Math.PI/4])];
        }
        """)
    }()

    init(from: CGPoint, to: CGPoint, target: CGRect?, bounds: CGSize, settings: CursorSettings) throws {
        let rect = target.map { [$0.minX, $0.minY, $0.width, $0.height] } ?? []
        let arguments: [Any] = [
            settings.style.rawValue, ["x": from.x, "y": from.y], ["x": to.x, "y": to.y],
            rect.isEmpty ? NSNull() : rect as Any, UUID().uuidString, settings.smoothness,
            bounds.width, bounds.height
        ]
        guard settings.valid, let raw = Self.plan?.call(withArguments: arguments)?.toArray() as? [Double],
              raw.count >= 7, raw.count % 3 == 1, raw.allSatisfy(\.isFinite), (0.01...3).contains(raw[0]) else {
            throw CursorError.planner
        }
        duration = raw[0] / settings.speed
        var points = [CursorSample(point: from)]
        for index in stride(from: 4, to: raw.count - 3, by: 3) {
            let point = CGPoint(x: raw[index], y: raw[index + 1])
            points.append(CursorSample(point: point, rotation: raw[index + 2]))
        }
        points.append(CursorSample(point: to))
        samples = points
    }
}

private enum CursorError: LocalizedError {
    case bounds, planner

    var errorDescription: String? {
        switch self {
        case .bounds: return "Точка вне рабочего пространства."
        case .planner: return "Не удалось рассчитать движение курсора Cua."
        }
    }
}

@MainActor
final class AgentCursor: ObservableObject {
    private static let key = "computerUse.cursor.v1"
    private static let nativeKey = "computerUse.native.enabled"
    @Published var nativeEnabled: Bool {
        didSet { defaults?.set(nativeEnabled, forKey: Self.nativeKey) }
    }
    private let defaults: UserDefaults?
    private let reduceMotion: () -> Bool
    private var generation = 0
    @Published var settings: CursorSettings {
        didSet {
            if let defaults, settings.valid, let data = try? JSONEncoder().encode(settings) {
                defaults.set(data, forKey: Self.key)
            }
        }
    }

    // Only the overlay subscribes to per-frame updates.
    final class Display: ObservableObject {
        @Published var sample: CursorSample?
        @Published var target: CGRect?
        @Published var pulse: Double?
        var trail = [CGPoint]()
    }
    let display = Display()
    var position: CGPoint? { display.sample?.point }

    init(defaults: UserDefaults? = .standard,
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.defaults = defaults
        nativeEnabled = defaults?.bool(forKey: Self.nativeKey) ?? false
        self.reduceMotion = reduceMotion
        if let data = defaults?.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(CursorSettings.self, from: data), decoded.valid {
            settings = decoded
        } else {
            settings = CursorSettings()
        }
    }

    func reset() {
        clearTarget()
        display.sample = nil
    }

    func clearTarget() {
        generation += 1
        display.trail.removeAll()
        display.target = nil
        display.pulse = nil
    }

    /// `limit` keeps a long flight from holding up the work.
    func move(to: CGPoint, target: CGRect?, bounds: CGSize, animated: Bool, limit: TimeInterval = .infinity,
              onStep: ((CGPoint) async throws -> Void)? = nil) async throws {
        try Task.checkCancellation()
        clearTarget()
        let token = generation
        let viewport = CGRect(origin: .zero, size: bounds)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              viewport.contains(to) else { throw CursorError.bounds }
        let from = position.flatMap { viewport.contains($0) ? $0 : nil }
            ?? CGPoint(x: bounds.width * 0.18, y: bounds.height * 0.32)
        display.target = target?.intersection(viewport)
        func check() throws {
            try Task.checkCancellation()
            if generation != token { throw CancellationError() }
        }

        do {
            if animated, settings.visible, settings.smoothness > 0, !reduceMotion(),
               hypot(from.x - to.x, from.y - to.y) > 1 {
                let path = try CursorPath(from: from, to: to, target: target, bounds: bounds, settings: settings)
                let duration = min(path.duration, limit)
                let clock = ContinuousClock()
                let start = clock.now
                var nextInput = start
                while true {
                    try check()
                    let now = clock.now
                    let progress = (now - start) / Duration.seconds(duration)
                    guard progress < 1 else { break }
                    let sample = path.samples[Int(progress * Double(path.samples.count - 1))]
                    if let onStep, now >= nextInput {
                        try await onStep(sample.point)
                        try check()
                        nextInput = now + .milliseconds(33)
                    }
                    if settings.trail {
                        display.trail = Array((display.trail + [sample.point]).suffix(9))
                    }
                    display.sample = sample
                    try await clock.sleep(until: min(now + .milliseconds(16), start + .seconds(duration)))
                }
            }
            try check()
            try await onStep?(to)
            try check()
            display.trail = []
            display.sample = CursorSample(point: to)
        } catch {
            if token == generation { clearTarget() }
            throw error
        }
    }

    /// Called by the executor only after a successful mouse release.
    func click() {
        clearTarget()
        guard position != nil, settings.visible, settings.clickEffect, !reduceMotion() else { return }
        let token = generation
        display.pulse = 0
        Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            while let self, token == self.generation {
                let t = (clock.now - start) / Duration.milliseconds(400)
                if t >= 1 { self.display.pulse = nil; return }
                self.display.pulse = t
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }
}
