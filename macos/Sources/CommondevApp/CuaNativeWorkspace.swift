import AgentCore
import AppKit

/// The agent can name an application. The host resolves its identity and the
/// user approves it once per task. Neither PID nor window ID is a tool input.
struct NativeApplication {
    let pid: pid_t
    let name: String
    let bundle: String
    /// Opens web pages, so typing in it can reach any site.
    var browser = false
    let valid: @MainActor () -> Bool

    @MainActor
    static func running(_ name: String) throws -> Self {
        let matches = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let id = app.bundleIdentifier, id != "dev.commondev.app", id != "com.trycua.driver" else { return false }
            return [id, app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent]
                .compactMap { $0 }.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
        }
        guard matches.count == 1, let app = matches.first, let bundle = app.bundleIdentifier else {
            throw ComputerError("Укажите точное имя или bundle ID одного уже запущенного приложения с открытым окном.")
        }
        let browsers = URL(string: "https://example.org").map(NSWorkspace.shared.urlsForApplications(toOpen:)) ?? []
        return Self(pid: app.processIdentifier, name: CuaWindowState.clean(app.localizedName ?? bundle), bundle: bundle,
                    browser: browsers.contains { Bundle(url: $0)?.bundleIdentifier == bundle }, valid: { !app.isTerminated && !app.isHidden && app.bundleIdentifier == bundle })
    }
}

@MainActor
final class CuaNativeWorkspace {
    typealias Approval = ComputerWorkspace.Approval

    struct Pace {
        /// Between two reads of a window that is still changing.
        var pause = Duration.milliseconds(80)
        /// How long to wait for a first change, and for a window that never stops changing.
        var quiet = Duration.milliseconds(400)
        var busy = Duration.milliseconds(700)
        /// How long the control of a planned step may take to appear or to become active.
        var appear = Duration.seconds(1)
        var flight: TimeInterval = 0.3
    }

    private let transport: CuaTransport
    private let app: NativeApplication
    private let policy: CuaStepPolicy
    private let pace: Pace
    private let session = "commondev-" + UUID().uuidString.prefix(12)
    private let cursor: AgentCursor
    private let overlay: NativeCursorPanel
    private var window: CGWindowID?
    private var closed = false
    /// Newest last. One reply of the model can hold several calls planned from the same view.
    private var views: [CuaWindowState] = []
    /// What the agent typed since the last question. Shown to the person who is asked to send it.
    private var typed: [String] = []
    /// The second value is true when the read was meant to refresh the picture for the viewer.
    var onView: ((CuaWindowState, Bool) -> Void)?
    var onStatus: ((String) -> Void)?

    init(app: NativeApplication, transport: CuaTransport, cursor: AgentCursor, pace: Pace = Pace()) {
        self.app = app
        self.transport = transport
        self.cursor = cursor
        self.pace = pace
        policy = CuaStepPolicy(bundle: app.bundle, name: app.name, browser: app.browser)
        overlay = NativeCursorPanel(cursor: cursor)
    }

    func close() {
        guard !closed else { return }
        closed = true
        views = []
        overlay.hide()
        transport.close()
    }

    private func check() throws {
        try Task.checkCancellation()
        guard !closed, cursor.nativeEnabled else { throw CancellationError() }
        guard app.valid() else { throw ComputerError.nativeUnavailable }
    }

    private func call(_ tool: String, _ args: CuaObject = [:]) async throws -> CuaObject {
        try check()
        var args = args
        args["session"] = session
        let result = try await transport.call(tool, args)
        try check()
        return result
    }

    private func ask(_ title: String, _ detail: String, untilDone: Bool = false, window id: CGWindowID,
                     approve: Approval) async throws {
        let location = "\(app.name) · \(app.bundle) · окно \(id)"
        onStatus?("Жду разрешения · " + app.name)
        let prompt = PendingApproval(title: title, location: location, bodyText: detail, isEdit: false,
                                     isNative: true, untilDone: untilDone)
        guard await approve(prompt) else { throw ComputerError("Пользователь отклонил действие в приложении.") }
        try check()
    }

    private func topWindow() async throws -> CuaObject {
        let reply = try await call("list_windows", ["pid": app.pid, "on_screen_only": true])
        guard let data = reply["structuredContent"] as? CuaObject, let windows = data["windows"] as? [CuaObject] else {
            throw ComputerError.nativeUnavailable
        }
        let visible = windows.filter {
            $0["pid"] as? pid_t == app.pid && $0["is_on_screen"] as? Bool == true &&
            $0["on_current_space"] as? Bool != false && $0["kind"] as? String != "window_sharing_indicator"
        }
        let normal = visible.filter { $0["layer"] as? Int == 0 }
        guard !visible.contains(where: { $0["layer"] as? Int == 8 }),
              normal.count == 1 || Set(normal.compactMap { $0["z_index"] as? Int }).count == normal.count,
              let item = normal.max(by: {
                  ($0["z_index"] as? Int ?? Int.min) < ($1["z_index"] as? Int ?? Int.min)
              }), CuaWindowState.box(item["bounds"]) != nil else {
            throw ComputerError("Нужно видимое, несвёрнутое окно без модального диалога.")
        }
        return item
    }

    static func checkPermissions(transport: CuaTransport, session: String) async throws {
        let permissions = try await transport.call("check_permissions", ["prompt": false, "session": session])
        guard let grants = permissions["structuredContent"] as? CuaObject,
              grants["accessibility"] as? Bool == true, grants["screen_recording"] as? Bool == true else {
            throw ComputerError("Для CuaDriver включите «Универсальный доступ» и «Запись экрана» в настройках macOS.")
        }
    }

    /// `allowed` is true when the person already let the agent into this running app during the task.
    func attach(allowed: Bool = false, approve: Approval) async throws {
        guard window == nil else { throw ComputerError.nativeUnavailable }
        try check()
        try await Self.checkPermissions(transport: transport, session: String(session))
        // Disable the additional driver overlay only in this private session.
        let hidden = try await call("set_agent_cursor_enabled", ["enabled": false])
        guard (hidden["structuredContent"] as? CuaObject)?["enabled"] as? Bool == false else {
            throw ComputerError("Не удалось настроить виртуальный курсор Cua Driver.")
        }
        let info = try await topWindow()
        guard let id = info["window_id"] as? CGWindowID, id != 0 else { throw ComputerError.nativeUnavailable }
        if !allowed {
            let title = CuaWindowState.clean(info["title"] as? String ?? "")
            let rule = policy.everyStep
                ? "Модель увидит подписи и текст в его окнах. Каждое нажатие и ввод здесь подтверждаете вы."
                : "Модель увидит подписи и текст в его окнах, сможет нажимать и вводить текст. Перед отправкой, удалением, оплатой и Enter спросит отдельно."
            try await ask("Управлять приложением «\(app.name)»?", """
                \(title.isEmpty ? "Окно без названия" : title)

                \(rule) Снимки остаются на Mac.
                """, untilDone: true, window: id, approve: approve)
            let confirmed = try await topWindow()
            guard confirmed["window_id"] as? CGWindowID == id,
                  confirmed["title"] as? String == info["title"] as? String else { throw ComputerError.nativeStale }
        }
        window = id
    }

    /// The tree alone comes back several times faster. A screenshot is needed only to show the
    /// window or to aim by pixels, and when the tree does not carry the frame of the window.
    private func read(preview: Bool = false, pixels: Bool = false) async throws -> CuaWindowState {
        guard let window else { throw ComputerError.nativeUnavailable }
        let info = try await topWindow()
        guard info["window_id"] as? CGWindowID == window else { throw ComputerError.nativeCovered }
        let bounds = CuaWindowState.box(info["bounds"])
        var args: CuaObject = [
            "pid": app.pid, "window_id": window, "tree_format": "elements", "include_accessibility_tree": true,
            "include_screenshot": false, "max_elements": 500
        ]
        if !preview, !pixels {
            let reply = try await call("get_window_state", args)
            if let state = try? CuaWindowState(reply: reply, pid: app.pid, window: window, preview: false, listed: bounds) {
                onView?(state, false)
                return state
            }
        }
        args["include_screenshot"] = true
        args["max_image_dimension"] = 1440
        let state = try CuaWindowState(reply: try await call("get_window_state", args), pid: app.pid, window: window, preview: preview)
        guard bounds == state.bounds else { throw ComputerError.nativeStale }
        onView?(state, preview)
        return state
    }

    func refreshPreview() async throws {
        _ = try await read(preview: true)
    }

    /// Remembers the view for the steps the model plans from it.
    private func present(_ state: CuaWindowState, _ summary: String) throws -> ComputerUseResult {
        var kept = state
        kept.image = nil
        views = (views + [kept]).suffix(20)
        var notes = [summary]
        if state.menuOpen { notes.append("Открыто меню. Его пункты агенту недоступны, закрыть его можно клавишей Escape.") }
        if state.elements.isEmpty { notes.append("Доступных элементов нет: открыт диалог или приложение не описывает своё содержимое.") }
        return ComputerUseResult(notes.joined(separator: " "), view: try state.observation())
    }

    func perform(_ request: ComputerUseRequest, watching: Bool, approve: Approval) async throws -> ComputerUseResult {
        try check()
        guard window != nil else { throw ComputerError.nativeUnavailable }
        do {
            switch request.action {
            case "observe":
                onStatus?("Осмотр окна · " + app.name)
                return try present(await read(preview: watching), "Окно осмотрено.")
            case "screenshot":
                let state = try await read(preview: true)
                guard state.image != nil else { throw ComputerError.frame }
                onStatus?("Осмотр окна · " + app.name)
                return try present(state, "Снимок показан локально.")
            case "waitFor":
                return try present(await wait(for: request.name, watching: watching), "Элемент появился.")
            default:
                return try await act(request, watching: watching, approve: approve)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Calls planned on top of a failed one must not run, so their snapshot expires.
            views = []
            let view = try? await present(read(preview: watching), "").view
            try check()
            throw ComputerUseFailure(error.localizedDescription, view: view)
        }
    }

    private func wait(for name: String?, watching: Bool) async throws -> CuaWindowState {
        guard let name else { throw ComputerError.nativeUnavailable }
        onStatus?("Жду элемент · " + app.name)
        let deadline = ContinuousClock.now + .seconds(8)
        while true {
            let view = try await read(preview: watching)
            if view.shows(name) { return view }
            guard ContinuousClock.now < deadline else { throw ComputerError("Время ожидания элемента истекло.") }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func act(_ request: ComputerUseRequest, watching: Bool, approve: Approval) async throws -> ComputerUseResult {
        guard let plan = views.last(where: { $0.id == request.snapshot }) else { throw ComputerError.nativeUnknown }
        let steps = request.steps ?? [request]
        // A malformed step is refused before an earlier one reaches the app.
        for step in steps where step.action != "waitFor" {
            _ = try step.to.map(plan.element)
            _ = try command(for: step, source: step.target.map(plan.element), size: plan.bounds.size)
        }
        var state: CuaWindowState?
        var quiet = [String]()
        for (index, step) in steps.enumerated() {
            do {
                if steps.count > 1 { onStatus?("Шаг \(index + 1) из \(steps.count) · " + app.name) }
                if step.action == "waitFor" {
                    state = try await wait(for: step.name, watching: watching)
                    continue
                }
                let targets = try await locate([step.target, step.to], of: plan, in: state)
                let before = try await deliver(step, to: targets, watching: watching, approve: approve)
                do {
                    let after = try await settled(after: before)
                    state = watching ? try await read(preview: true) : after.state
                    if !after.changed, !["moveTo", "hover"].contains(step.action) { quiet.append(String(index + 1)) }
                } catch where !(error is CancellationError) {
                    // The event has reached the app. Calling this a failure would invite a repeat.
                    views = []
                    let done = steps.count > 1 ? "Выполнено шагов: \(index + 1) из \(steps.count)." : "Событие передано."
                    let rest = index + 1 < steps.count ? " Остальные шаги не запускались." : ""
                    onStatus?("Окно сменилось · " + app.name)
                    return ComputerUseResult("\(done) \(error.localizedDescription)\(rest)", view: "")
                }
            } catch where steps.count > 1 && !(error is CancellationError) {
                throw ComputerError("Выполнено шагов: \(index) из \(steps.count). Шаг \(index + 1) не выполнен, следующие не запускались. \(error.localizedDescription)")
            }
        }
        guard let state else { throw ComputerError.nativeUnavailable }
        onStatus?("Готово · " + app.name)
        guard steps.count > 1 else {
            return try present(state, quiet.isEmpty ? "Событие передано, вид окна обновлён."
                : "Событие передано, но в окне ничего не изменилось. Не повторяйте его вслепую.")
        }
        let note = quiet.isEmpty ? "" : " Без видимых изменений: \(quiet.joined(separator: ", "))."
        return try present(state, "Выполнено шагов: \(steps.count) из \(steps.count).\(note) Вид окна обновлён.")
    }

    /// Finds the planned controls in the window as it is now. One that is missing or not active yet
    /// gets a moment: a form often enables its button only after the text before it was entered.
    private func locate(_ ids: [String?], of plan: CuaWindowState,
                        in known: CuaWindowState?) async throws -> (state: CuaWindowState, elements: [CuaWindowState.Element]) {
        let planned = try ids.compactMap { $0 }.map(plan.element)
        let deadline = ContinuousClock.now + pace.appear
        var state: CuaWindowState
        if let known { state = known } else { state = try await read() }
        while true {
            let found = planned.compactMap { state.find($0, from: plan) }
            if found.count == planned.count, found.allSatisfy(\.enabled) { return (state, found) }
            guard ContinuousClock.now < deadline else {
                throw found.count == planned.count ? ComputerError("Элемент сейчас неактивен.") : ComputerError.nativeStale
            }
            try await Task.sleep(for: pace.pause)
            state = try await read()
        }
    }

    /// The driver call for a step, without the parts that depend on the current window.
    private func command(for step: ComputerUseRequest, source: CuaWindowState.Element?,
                         size: CGSize) throws -> (tool: String, args: CuaObject) {
        switch step.action {
        case "moveTo":
            guard let x = step.x, let y = step.y, CGRect(origin: .zero, size: size).contains(CGPoint(x: x, y: y)) else {
                throw ComputerError("Точка вне окна.")
            }
            return ("move_cursor", [:])
        case "hover": return ("move_cursor", [:])
        case "click": return ("click", [:])
        case "rightClick": return ("click", ["button": "right"])
        case "doubleClick": return ("double_click", [:])
        case "typeText":
            guard source?.editable == true, let text = step.text, !CuaWindowState.sensitive(text),
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { throw ComputerError.nativePrivate }
            return ("type_text", ["text": text, "literal": true])
        case "pressKey":
            let keys = ["Enter":"return", "Space":"space", "Tab":"tab", "Escape":"escape",
                        "Backspace":"backspace", "Delete":"forward_delete", "Home":"home", "End":"end",
                        "ArrowUp":"up", "ArrowDown":"down", "ArrowLeft":"left", "ArrowRight":"right"]
            guard let name = step.key, let key = keys[name] else { throw ComputerError.nativeUnavailable }
            return ("press_key", ["key": key])
        case "scroll":
            guard let dx = step.deltaX, let dy = step.deltaY, (dx == 0) != (dy == 0) else {
                throw ComputerError("Прокручивайте одну ось за раз.")
            }
            return ("scroll", ["direction": dx == 0 ? (dy > 0 ? "down" : "up") : (dx > 0 ? "right" : "left"),
                               "amount": min(30, max(1, (abs(dx + dy) + 39) / 40))])
        case "dragAndDrop": return ("drag", [:])
        default: throw ComputerError.nativeUnavailable
        }
    }

    /// Points at the control, asks if the step needs it and sends one event. Returns the window
    /// as it was right before the event.
    private func deliver(_ step: ComputerUseRequest, to targets: (state: CuaWindowState, elements: [CuaWindowState.Element]),
                         watching: Bool, approve: Approval) async throws -> CuaWindowState {
        guard let window else { throw ComputerError.nativeUnavailable }
        let state = targets.state
        let source = targets.elements.first
        var (tool, args) = try command(for: step, source: source, size: state.bounds.size)
        let area = CGRect(origin: .zero, size: state.bounds.size)
        let resting = cursor.position.flatMap { area.contains($0) ? $0 : nil } ?? CGPoint(x: area.midX, y: area.midY)
        let point = step.x.flatMap { x in step.y.map { CGPoint(x: x, y: $0) } } ?? source?.center ?? resting

        let onScreen = !cursor.settings.background
        if onScreen { overlay.show(windowID: window, pid: app.pid, bounds: state.bounds) } else { overlay.hide() }
        let animated = onScreen && (watching || overlay.isSeen)
        try await cursor.move(to: point, target: source?.rect, bounds: area.size, animated: animated, limit: pace.flight)

        let end = targets.elements.dropFirst().first
        let question = policy.question(for: step, source: source, end: end, text: state.text)
        if let question {
            try await ask(question.title, details(of: step, reason: question.reason, source: source, end: end, in: state),
                          window: window, approve: approve)
            typed = []
        }

        // Tokens live until the next read, and time has passed since the last one.
        let aimed = ["move_cursor", "scroll", "drag"].contains(tool)
        var fresh = state
        if animated || question != nil || aimed { fresh = try await read(pixels: aimed) }
        if question != nil { try fresh.validate(state, targets: targets.elements) }
        let current = targets.elements.compactMap { fresh.find($0, from: state) }
        guard current.count == targets.elements.count, current.allSatisfy(\.enabled) else { throw ComputerError.nativeStale }
        let from = current.first?.center ?? point
        let destination = current.dropFirst().first
        if tool == "move_cursor" {
            // Only this target form uses window-local pixels. Desktop scope
            // would move the physical mouse and is never permitted.
            args["target"] = ["kind": "window", "pid": app.pid, "window_id": window] as CuaObject
        } else {
            args.merge(["pid": app.pid, "window_id": window, "delivery_mode": "background", "post_action_wait": "none"]) { _, new in new }
            args["ui_tree_revision"] = fresh.revision
            if !aimed { args["element_token"] = current.first?.token }
        }
        if aimed {
            let pixel = try fresh.pixel(from)
            let axes = tool == "drag" ? ("from_x", "from_y") : ("x", "y")
            args[axes.0] = pixel.x
            args[axes.1] = pixel.y
        }
        if onScreen { overlay.show(windowID: window, pid: app.pid, bounds: fresh.bounds) }
        try check()

        let result: CuaObject
        if tool == "drag" {
            guard let destination else { throw ComputerError.nativeStale }
            let pixel = try fresh.pixel(destination.center)
            args["to_x"] = pixel.x
            args["to_y"] = pixel.y
            let path = try CursorPath(from: from, to: destination.center, target: destination.rect, bounds: area.size, settings: cursor.settings)
            args["duration_ms"] = animated ? Int(path.duration * 1000) : 150
            let dragArguments = args
            async let gesture = call("drag", dragArguments)
            try await cursor.move(to: destination.center, target: destination.rect, bounds: area.size, animated: animated)
            result = try await gesture
        } else {
            result = try await call(tool, args)
        }
        let outcome = result["structuredContent"] as? CuaObject ?? [:]
        let mode = (outcome["delivery"] as? CuaObject)?["mode"] as? String ?? outcome["delivery_mode"] as? String
        // Window-scoped move_cursor is the only text-only response in 0.73.7.
        guard tool == "move_cursor" || !outcome.isEmpty, mode != "foreground",
              outcome["success"] as? Bool != false, outcome["ok"] as? Bool != false,
              !["refused", "failed", "suspected_noop", "no_drop", "blocked"].contains(outcome["effect"] as? String ?? "") else {
            throw ComputerError.nativeUnavailable
        }
        if tool == "click" || tool == "double_click" { cursor.click() }
        else if tool == "scroll" { cursor.clearTarget() }
        if let text = step.text { typed = (typed + [text]).suffix(10) }
        return fresh
    }

    private func details(of step: ComputerUseRequest, reason: String?, source: CuaWindowState.Element?,
                         end: CuaWindowState.Element?, in state: CuaWindowState) -> String {
        var lines = [String]()
        if let source {
            let near = state.near(source)
            lines.append((source.name.isEmpty ? source.role : source.name) + (near.isEmpty ? "" : " · рядом: " + near))
        }
        if let end { lines.append("Куда: " + (end.name.isEmpty ? end.role : end.name)) }
        if let text = step.text { lines.append(text) }
        if let reason { lines.append(reason) }
        if step.text == nil, !typed.isEmpty { lines.append("\nАгент ввёл:\n" + typed.joined(separator: "\n")) }
        return lines.joined(separator: "\n")
    }

    /// The app answers in its own time. Reads until two trees in a row agree, so the model never
    /// plans from a half-drawn window.
    private func settled(after old: CuaWindowState) async throws -> (state: CuaWindowState, changed: Bool) {
        let start = ContinuousClock.now
        var state = try await read()
        while true {
            let changed = state.content != old.content || state.bounds != old.bounds
            guard ContinuousClock.now - start < (changed ? pace.busy : pace.quiet) else { return (state, changed) }
            try await Task.sleep(for: pace.pause)
            let next = try await read()
            if changed, next.content == state.content { return (next, true) }
            state = next
        }
    }
}
