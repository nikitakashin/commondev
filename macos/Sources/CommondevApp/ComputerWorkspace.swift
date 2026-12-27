import AgentCore
import AppKit
import Combine

/// Only one workspace is active at a time. Native windows and browser tabs
/// have separate opt-ins and never share a snapshot or driver connection.
@MainActor
final class ComputerWorkspace: ObservableObject {
    typealias Approval = (PendingApproval) async -> Bool
    let cursor: AgentCursor
    let showWindow = PassthroughSubject<Void, Never>()
    @Published private(set) var image: CGImage?
    @Published private(set) var origin = ""
    @Published private(set) var status = ""
    @Published private(set) var active = false
    @Published private(set) var demonstrating = false
    var hasBrowser: Bool { browser != nil }
    var hasNative: Bool { native != nil }
    @Published private(set) var viewport = ComputerBrowser.bounds
    private var native: CuaNativeWorkspace?
    private var nativeBusy = false
    private var nativePreview: Task<Void, Error>?
    private var watching = false
    /// Running apps the person let the agent into. Lasts until the task ends.
    private var allowed: [NativeApplication] = []
    private let node: URL?
    private let connect: @MainActor (String) throws -> (NativeApplication, CuaTransport)
    private var browser: ComputerBrowser?
    private var generation: Int?
    private var demoTask: Task<Void, Never>?

    init(cursor: AgentCursor? = nil, node: URL? = nil,
         connect: @escaping @MainActor (String) throws -> (NativeApplication, CuaTransport) = {
             (try NativeApplication.running($0), try CuaProcess())
         }) {
        self.cursor = cursor ?? AgentCursor()
        self.node = node
        self.connect = connect
    }

    /// Ends the task: the next one asks for every app again.
    func finish(clear: Bool = false) {
        allowed = []
        disconnect(clear: clear)
    }

    private func disconnect(clear: Bool) {
        demoTask?.cancel()
        demoTask = nil
        demonstrating = false
        if let native {
            native.close()
            self.native = nil
            cursor.reset()
            image = nil
            origin = ""
            viewport = ComputerBrowser.bounds
        }
        browser?.close()
        browser = nil
        generation = nil
        active = false
        if clear {
            image = nil
            status = ""
            origin = ""
            cursor.reset()
        } else {
            cursor.clearTarget()
        }
    }

    func monitor() async {
        watching = true
        defer { watching = false }
        while !Task.isCancelled {
            if let browser, active {
                do { try await refresh(browser) }
                catch where Task.isCancelled { break }
                catch { if self.browser === browser { image = nil } }
            }
            if let native, active, !nativeBusy, nativePreview == nil {
                // A viewer closing must not cancel the shared MCP connection.
                let update = Task { try await native.refreshPreview() }
                nativePreview = update
                do { try await update.value }
                catch { if self.native === native { image = nil } }
                nativePreview = nil
            }
            try? await Task.sleep(for: .milliseconds(hasNative ? 950 : 180))
        }
    }

    private func refresh(_ driver: ComputerBrowser) async throws {
        let frame = try await driver.call("frame")
        guard browser === driver, active else { throw CancellationError() }
        if let generation, generation != frame.generation { cursor.reset() }
        generation = frame.generation
        // Only the local, scripted board demo has known, non-user input.
        // Even a model operating the same fixture gets the normal masks.
        image = try frame.previewImage(maskFields: !(demonstrating && origin == "demo"))
    }

    private func open(_ request: ComputerUseRequest, approve: Approval) async throws -> String {
        let demo = request.url == "demo"
        let driver = try ComputerBrowser(node: node)
        var opened = false
        defer {
            if !opened {
                driver.close()
                if browser === driver { browser = nil }
            }
        }
        var url = "demo"
        if !demo {
            let result = try await driver.call("address", request)
            guard let address = result.address, let site = result.origin else { throw ComputerError.closed }
            status = "Жду разрешения открыть сайт"
            guard await approve(PendingApproval(title: "Открыть сайт в отдельном браузере?", location: site,
                bodyText: address + "\n\nСтраница сможет выполнять скрипты. Модель получит видимый текст и названия элементов. Снимки останутся на Mac.",
                isEdit: false, isBrowser: true)) else { throw ComputerError("Пользователь отклонил открытие сайта.") }
            url = address
        }
        try Task.checkCancellation()
        guard cursor.settings.enabled || demonstrating else { throw CancellationError() }
        native?.close()
        native = nil
        viewport = ComputerBrowser.bounds
        browser?.close()
        browser = driver
        cursor.reset()
        image = nil
        origin = ""
        generation = nil
        active = false
        status = "Открываю браузер"
        if !cursor.settings.background || demonstrating { showWindow.send() }
        let result = try await driver.call("open", .init(action: "open", url: url))
        guard browser === driver, let site = result.origin else { throw ComputerError.closed }
        origin = site
        active = true
        opened = true
        if watching || !cursor.settings.background || demonstrating { try? await refresh(driver) }
        return "Открыто. Вызовите observe для получения элементов."
    }

    private func ask(_ title: String, _ details: String, approve: Approval) async throws {
        guard origin != "demo" else { return }
        status = "Жду разрешения"
        let prompt = PendingApproval(title: title, location: origin, bodyText: details, isEdit: false, isBrowser: true)
        guard await approve(prompt) else { throw ComputerError("Действие отклонено пользователем.") }
        try Task.checkCancellation()
        guard cursor.settings.enabled else { throw CancellationError() }
    }

    private func connectNative(_ request: ComputerUseRequest, approve: Approval) async throws -> ComputerUseResult {
        guard cursor.nativeEnabled, !demonstrating, let name = request.name else {
            throw ComputerError("В настройках курсора отключено управление приложениями macOS.")
        }
        nativeBusy = true
        defer { nativeBusy = false }
        let (app, transport) = try connect(name)
        // A restarted app is another process and needs a new answer.
        let known = allowed.contains { $0.pid == app.pid && $0.bundle == app.bundle && $0.valid() }
        let session = CuaNativeWorkspace(app: app, transport: transport, cursor: cursor)
        disconnect(clear: true)
        native = session
        origin = app.name
        session.onView = { [weak self, weak session] state, preview in
            guard let self, let session, self.native === session else { return }
            if viewport != state.bounds.size {
                cursor.reset()
                image = nil
            }
            viewport = state.bounds.size
            // The other reads have no picture. The viewer keeps the last one until the next.
            if preview || !watching { image = state.image }
        }
        session.onStatus = { [weak self] in self?.status = $0 }
        do {
            try await session.attach(allowed: known, approve: approve)
            guard native === session, cursor.nativeEnabled else { throw CancellationError() }
            if !known { allowed.append(app) }
            active = true
        } catch {
            if native === session { disconnect(clear: true) }
            throw error
        }
        let view = try await session.perform(.init(action: "observe"), watching: watching, approve: approve).view
        status = "Подключено · " + app.name
        return ComputerUseResult("Приложение подключено, вид окна получен.", view: view)
    }

    @discardableResult
    func perform(_ request: ComputerUseRequest, approve: Approval) async throws -> ComputerUseResult {
        try Task.checkCancellation()
        do {
            if request.action == "attachApp" { return try await connectNative(request, approve: approve) }
            if let native, request.action != "open" {
                guard !nativeBusy, active else { throw ComputerError.nativeUnavailable }
                nativeBusy = true
                defer { nativeBusy = false }
                // Every AX read replaces the session's element tokens. Finish
                // any live preview before beginning the read + dispatch pair.
                _ = try? await nativePreview?.value
                guard self.native === native else { throw CancellationError() }
                return try await native.perform(request, watching: watching, approve: approve)
            }
            guard cursor.settings.enabled || demonstrating else { throw ComputerError("Управление браузером выключено.") }
            if request.action == "open" {
                let result = try await open(request, approve: approve)
                status = "Страница открыта"
                return ComputerUseResult(result)
            }
            guard active, let browser else { throw ComputerError("Сначала откройте страницу с помощью open.") }
            if let steps = request.steps {
                // Each step keeps its own checks and its own question.
                for (index, step) in steps.enumerated() {
                    do { try await perform(step, approve: approve) }
                    catch where !(error is CancellationError) {
                        throw ComputerError("Выполнено шагов: \(index) из \(steps.count). Шаг \(index + 1) не выполнен, следующие не запускались. \(error.localizedDescription)")
                    }
                }
                return ComputerUseResult("Выполнено шагов: \(steps.count) из \(steps.count). Проверьте результат с помощью observe.")
            }
            switch request.action {
            case "observe", "screenshot":
                status = "Осматриваю страницу"
                let result = try await browser.call("observe")
                if let generation, generation != result.generation { cursor.reset() }
                generation = result.generation
                guard let observation = result.observation else { throw ComputerError.closed }
                if request.action == "screenshot" {
                    image = nil
                    try await refresh(browser)
                    guard result.generation == generation else { throw ComputerError.frame }
                    status = "Снимок доступен в окне браузера"
                }
                return ComputerUseResult(request.action == "observe" ? "Окно осмотрено." : "Снимок показан локально.", view: observation)
            case "waitFor":
                status = "Ожидаю появления элемента"
                let deadline = ContinuousClock.now + .seconds(8)
                repeat {
                    if try await browser.call("wait", request).found == true { return ComputerUseResult("Элемент виден. Вызовите observe.") }
                    try await Task.sleep(for: .milliseconds(160))
                } while ContinuousClock.now < deadline
                throw ComputerError("Элемент не появился за 8 секунд.")
            case "scroll":
                cursor.clearTarget()
                let point = cursor.position ?? CGPoint(x: 512, y: 320)
                try await browser.call("execute", .init(action: "scroll", snapshot: request.snapshot,
                    x: Int(point.x), y: Int(point.y), deltaX: request.deltaX, deltaY: request.deltaY))
                status = "Прокручиваю страницу"
            default:
                try await input(request, driver: browser, approve: approve)
            }
            try Task.checkCancellation()
            return ComputerUseResult("Событие передано браузеру. Проверьте результат с помощью observe.")
        } catch {
            if Task.isCancelled { throw CancellationError() }
            cursor.clearTarget()
            if error is CancellationError {
                status = "Окно изменилось. Снова выполните observe."
                throw ComputerError(status)
            }
            status = error.localizedDescription
            throw error
        }
    }

    private func input(_ request: ComputerUseRequest, driver: ComputerBrowser, approve: Approval) async throws {
        let action = request.action
        let target = try await driver.call("resolve", request)
        let (point, rect) = try target.destination()
        var destination: (CGPoint, CGRect)?
        let name = target.name.flatMap { $0.isEmpty ? nil : $0 } ?? target.role ?? "Элемент"
        let label = "«\(name)» · (\(Int(point.x)), \(Int(point.y)))"
        let title: String
        var details = label
        switch action {
        case "click": title = "Нажать на элемент?"
        case "rightClick": title = "Нажать правой кнопкой?"
        case "doubleClick": title = "Нажать дважды?"
        case "typeText":
            guard target.editable == true else { throw ComputerError("Это поле недоступно для ввода.") }
            title = "Ввести текст в поле?"
            details += "\n\n" + (request.text ?? "")
        case "pressKey":
            title = "Нажать клавишу \(request.key ?? "")?"
            if request.key == "Enter" { details += "\nЭто может отправить форму." }
        case "dragAndDrop":
            let end = try await driver.call("resolve", .init(action: "hover", snapshot: request.snapshot, target: request.to))
            destination = try end.destination()
            title = "Перетащить элемент?"
            details += " → «\(end.name ?? "")»"
        case "moveTo", "hover": title = ""
        default: throw ComputerError("Неизвестное действие.")
        }
        status = "Навожу курсор"
        let animated = demonstrating || (watching && !cursor.settings.background)
        try await cursor.move(to: point, target: action == "moveTo" ? nil : rect,
                              bounds: ComputerBrowser.bounds, animated: animated)
        if !title.isEmpty { try await ask(title, details, approve: approve) }
        // The driver re-resolves the exact observed node after approval and
        // again after hover. Never use the original coordinates as a fallback.
        guard browser === driver else { throw CancellationError() }
        try Task.checkCancellation()
        try await driver.call("execute", request)
        switch action {
        case "click", "rightClick", "doubleClick":
            cursor.click()
            status = "Нажатие · " + name
        case "pressKey": status = "Клавиша · " + (request.key ?? "")
        case "typeText": status = "Ввод текста"
        case "dragAndDrop":
            guard let (end, box) = destination else { throw ComputerError.closed }
            status = "Перетаскиваю элемент"
            do {
                try await cursor.move(to: end, target: box, bounds: ComputerBrowser.bounds, animated: animated) { sample in
                    try await driver.call("step", point: sample)
                }
                try await driver.call("drop", point: end)
                status = "Перетаскивание завершено"
            } catch {
                driver.close()
                active = false
                throw error
            }
        default: status = "Курсор на цели"
        }
    }

    /// A local user can exercise exactly the same path without a model or network.
    func startDemo() {
        guard !active, !demonstrating else { return }
        demonstrating = true
        demoTask = Task {
            do {
                try await runDemo()
                status = "Пример завершён · задача перенесена"
            } catch where Task.isCancelled { return }
            catch { status = error.localizedDescription }
            finish()
        }
    }

    private func runDemo() async throws {
        struct View: Decodable {
            struct Element: Decodable { let id, name: String }
            let snapshot: String
            let elements: [Element]
            func id(_ name: String) throws -> String {
                guard let item = elements.first(where: { $0.name == name }) else {
                    throw ComputerError("На странице примера нет элемента «\(name)».")
                }
                return item.id
            }
        }
        func step(_ request: ComputerUseRequest) async throws {
            try await perform(request) { _ in false }
            try await Task.sleep(for: .milliseconds(520))
        }
        func observe() async throws -> View {
            let result = try await perform(.init(action: "observe")) { _ in false }
            return try JSONDecoder().decode(View.self, from: Data((result.view ?? "").utf8))
        }
        try await step(.init(action: "open", url: "demo"))
        let form = try await observe()
        let title = "Проверить сборку"
        let field = try form.id("Название задачи")
        try await step(.init(action: "click", snapshot: form.snapshot, target: field))
        try await step(.init(action: "typeText", snapshot: form.snapshot, target: field, text: title))
        try await step(.init(action: "click", snapshot: form.snapshot, target: form.id("Добавить")))
        let board = try await observe()
        try await step(.init(action: "dragAndDrop", snapshot: board.snapshot, target: board.id(title), to: board.id("Готово")))
        try await step(.init(action: "waitFor", name: "Задача перемещена"))
        try await perform(.init(action: "screenshot")) { _ in false }
    }
}
