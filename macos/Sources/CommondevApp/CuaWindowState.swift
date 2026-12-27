import AppKit
import CryptoKit
import ImageIO

typealias CuaObject = [String: Any]

extension ComputerError {
    static let nativeStale = ComputerError("Элемент или окно изменились, событие не передано.")
    static let nativeUnknown = ComputerError("В этом снимке нет такого элемента. Берите snapshot и id из последнего вида окна.")
    static let nativeCovered = ComputerError("Поверх окна открылось другое окно или диалог этого приложения. Для нового окна вызовите attachApp ещё раз. Ответить в диалоге может только пользователь.")
    static let nativeUnavailable = ComputerError("Окно недоступно для фонового ввода. Проверьте его состояние.")
    static let nativePrivate = ComputerError("Доступ к защищённому полю или секретным данным запрещён.")
}

/// A driver token belongs to one AX read. Models receive short-lived local IDs
/// instead. Re-reading the window replaces tokens, even if the UI is unchanged.
struct CuaWindowState {
    struct Element {
        let index: Int
        let token: String
        let role: String
        let subrole: String
        /// Every label of the control. Decides whether a step needs its own question.
        var labels: [String]
        var name: String
        let editable: Bool
        let search: Bool
        let enabled: Bool
        let filled: Bool
        /// Nil for a control that can't be on or off.
        let selected: Bool?
        let depth: Int
        let rect: CGRect
        let fingerprint: SHA256.Digest
        /// What stays the same while the window around the control changes.
        var identity: [String] { [role, subrole, name] }
        var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    }

    private struct Label {
        let text: String
        let rect: CGRect
        let depth: Int
        let parent: Int?
    }

    let id = UUID().uuidString
    let bounds: CGRect
    /// Nil after a read without a screenshot.
    let pixels: CGSize?
    let revision: Int?
    let elements: [Element]
    let text: [String]
    /// Changes with anything in the window except clock readings.
    let content: SHA256.Digest
    let menuOpen: Bool
    var image: CGImage?
    private let labels: [Label]
    /// The controls a model may address, usable ones first.
    private var shown: ArraySlice<Element> { (elements.filter(\.enabled) + elements.filter { !$0.enabled }).prefix(120) }

    private static let fields: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let excluded: Set<String> = [
        "AXWindow", "AXApplication", "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem",
        "AXSheet", "AXWebArea", "AXSecureTextField", "AXSystemDialog", "AXDialog"
    ]

    private static let toggles: Set<String> = ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXDisclosureTriangle"]
    /// Names for standard controls that carry none of their own.
    private static let standard = [
        "AXCloseButton": "Закрыть окно", "AXMinimizeButton": "Свернуть окно",
        "AXZoomButton": "Развернуть окно", "AXFullScreenButton": "Развернуть окно", "AXSearchField": "Поиск"
    ]

    static func sensitive(_ text: String) -> Bool {
        let pattern = #"(?i)password|passcode|passwd|securetext|secret|api[-_ ]?key|token|credit[-_ ]?card|card number|one.time.code|verification code|\b(pin|otp|cvv|cvc|iban|ssn|2fa|bearer)\b|парол|код подтверждения|номер карт|секрет|токен|(?:\d[ -]*){12,}|(?:sk-|gh[porsu]_|AKIA|eyJ)[a-z0-9._-]{8,}|[a-z0-9_-]{32,}|\S+@\S+\.\S+"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func clean(_ text: String) -> String {
        String(text.replacingOccurrences(of: #"[\p{Cc}\p{Cf}\p{Co}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    }

    static func box(_ value: Any?) -> CGRect? {
        guard let frame = value as? CuaObject, let x = frame["x"] as? Double, let y = frame["y"] as? Double,
              let w = (frame["width"] ?? frame["w"]) as? Double, let h = (frame["height"] ?? frame["h"]) as? Double,
              [x,y,w,h].allSatisfy({ $0.isFinite && abs($0) < 100_000 }), w > 0, h > 0 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// `listed` is the frame from the window list. It is needed for a read without a screenshot,
    /// which has no frame of its own: the tree must start with a window of exactly that size.
    init(reply: CuaObject, pid: pid_t, window: CGWindowID, preview: Bool, listed: CGRect? = nil) throws {
        guard let state = reply["structuredContent"] as? CuaObject,
              state["pid"] as? pid_t == pid, state["window_id"] as? CGWindowID == window,
              state["on_current_space"] as? Bool != false, state["degraded"] as? Bool != true,
              let snapshot = state["snapshot_id"] as? String, !snapshot.isEmpty,
              let rows = state["elements"] as? [CuaObject] else { throw ComputerError.nativeUnavailable }
        let bounds: CGRect
        if let listed {
            guard let root = rows.first, root["role"] as? String == "AXWindow", Self.box(root["frame"]) == listed else {
                throw ComputerError.nativeStale
            }
            bounds = listed
            pixels = nil
        } else {
            guard state["screenshot_frame_valid"] as? Bool == true, let frame = Self.box(state["window_bounds"]),
                  let width = state["screenshot_width"] as? Int, let height = state["screenshot_height"] as? Int,
                  (1...4096).contains(width), (1...4096).contains(height) else { throw ComputerError.nativeUnavailable }
            bounds = frame
            pixels = CGSize(width: width, height: height)
        }
        self.bounds = bounds
        revision = state["ui_tree_revision"] as? Int
        var content = SHA256()
        var menuOpen = false
        var elements = [Element]()
        var masks = [CGRect]()
        var unsafePreview = state["truncated"] as? Bool == true || state["observations_truncated"] as? Bool == true
        var excludedParents = Set<Int>()
        var indices = Set<Int>()
        let local = CGRect(origin: .zero, size: bounds.size)
        for row in rows {
            guard let index = row["element_index"] as? Int, let role = row["role"] as? String else {
                unsafePreview = true
                continue
            }
            guard index >= 0, indices.insert(index).inserted else { throw ComputerError.nativeUnavailable }
            let semantic = try JSONSerialization.data(withJSONObject: row.filter { !["element_token", "screenshot_frame"].contains($0.key) },
                                                      options: .sortedKeys)
            content.update(data: semantic)
            if role == "AXMenu", Self.box(row["frame"]) != nil { menuOpen = true }
            let editable = Self.fields.contains(role)
            let metadata = ["role", "subrole", "title", "description", "placeholder", "label", "value"]
                .compactMap { row[$0] as? String }.joined(separator: " ")
            let excludedRoot = Self.excluded.contains(role) && role != "AXWindow" && role != "AXApplication"
            let parent = row["parent_index"] as? Int
            let blocked = excludedRoot || row["in_web_content"] as? Bool == true || Self.sensitive(metadata)
                || parent.map { $0 == index || !indices.contains($0) || excludedParents.contains($0) } == true
            if blocked || editable { excludedParents.insert(index) }
            guard let global = Self.box(row["frame"]) else {
                if blocked || editable { unsafePreview = true }
                continue
            }
            let rect = global.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            if blocked || editable { masks.append(rect.insetBy(dx: -5, dy: -5)) }
            guard !blocked, !Self.excluded.contains(role),
                  rect.width >= 2, rect.height >= 2, local.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  role.range(of: #"^AX[A-Za-z0-9]{1,48}$"#, options: .regularExpression) != nil,
                  let token = row["element_token"] as? String, token == "\(snapshot):\(index)" else { continue }
            // Driver labels may be the current AXValue. Never expose a field's
            // label/value, the window title, automation IDs, URLs or raw AX data.
            // An empty field reports its placeholder as the value, so that one is safe.
            let value = row["value"] as? String
            let placeholder = row["placeholder"] as? String
            let subrole = row["subrole"] as? String ?? ""
            let given = (editable ? ["title", "description"] : ["title", "description", "label"])
                .compactMap { row[$0] as? String }.filter { !editable || $0 != value }
            let labels = (given + [editable ? placeholder : nil, Self.standard[subrole]].compactMap { $0 })
                .map(Self.clean).filter { !$0.isEmpty }
            let name = labels.first ?? ""
            elements.append(Element(
                index: index, token: token, role: role, subrole: subrole, labels: labels, name: name, editable: editable,
                search: editable && (role == "AXSearchField" || subrole == "AXSearchField" || CuaStepPolicy.isSearch(name)),
                enabled: row["enabled"] as? Bool != false,
                filled: editable && value?.isEmpty == false && value != placeholder,
                selected: row["selected"] as? Bool ?? (Self.toggles.contains(role) ? value == "1" : nil),
                depth: row["depth"] as? Int ?? 0, rect: rect,
                fingerprint: SHA256.hash(data: semantic)))
        }
        self.menuOpen = menuOpen
        // Static labels (for example a calculator result) have no actionable
        // token. Do not make them targets or expose text under a masked field.
        var labels = [Label]()
        for row in state["observations"] as? [CuaObject] ?? [] {
            let role = row["role"] as? String ?? ""
            let raw = (row["label"] ?? row["value"]) as? String ?? ""
            let frame = Self.box(row["frame"])
            content.update(data: Data("\(role)|\(Self.withoutClock(raw))|\(frame.map(String.init(describing:)) ?? "")".utf8))
            let hidden = Self.fields.contains(role) || role == "AXSecureTextField"
                || row["in_web_content"] as? Bool == true || Self.sensitive(raw)
                || Self.sensitive(row["value"] as? String ?? "")
                || (row["parent_index"] as? Int).map { !indices.contains($0) || excludedParents.contains($0) } == true
            guard let rect = frame?.offsetBy(dx: -bounds.minX, dy: -bounds.minY) else {
                if hidden { unsafePreview = true }
                continue
            }
            if hidden { masks.append(rect.insetBy(dx: -5, dy: -5)); continue }
            guard role == "AXStaticText", !raw.isEmpty, local.contains(rect) else { continue }
            labels.append(Label(text: Self.clean(raw), rect: rect, depth: row["depth"] as? Int ?? 0,
                                parent: row["parent_index"] as? Int))
        }
        self.content = content.finalize()
        labels.removeAll { label in label.text.isEmpty || masks.contains { $0.intersects(label.rect) } }
        self.labels = labels
        text = labels.prefix(20).map(\.text)
        // Apps that draw their own buttons often leave the control unnamed and put the text inside.
        for index in elements.indices where elements[index].labels.isEmpty && !elements[index].editable {
            elements[index].labels = labels.filter { $0.parent == elements[index].index }.map(\.text)
            elements[index].name = String(elements[index].labels.prefix(3).joined(separator: " ").prefix(120))
        }
        self.elements = elements
        image = nil
        if preview, !unsafePreview, let pixels { image = Self.render(reply, size: pixels, viewport: bounds.size, masks: masks) }
    }

    private static func withoutClock(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b\d{1,2}:\d{2}(:\d{2})?\b"#, with: "0:00", options: .regularExpression)
    }

    func observation() throws -> String {
        let shown = shown
        let copies = Dictionary(grouping: shown, by: \.identity).mapValues(\.count)
        let targets: [CuaObject] = shown.map {
            var target: CuaObject = ["id": "e\($0.index)", "role": $0.role, "name": $0.name,
                                     "x": Int($0.center.x.rounded()), "y": Int($0.center.y.rounded())]
            if $0.editable { target["editable"] = true }
            if $0.filled { target["filled"] = true }
            if !$0.enabled { target["enabled"] = false }
            if $0.selected == true || Self.toggles.contains($0.role) { target["selected"] = $0.selected }
            if $0.name.isEmpty || copies[$0.identity, default: 0] > 1 {
                let near = near($0)
                if !near.isEmpty { target["near"] = near }
            }
            return target
        }
        let view: CuaObject = ["snapshot": id, "width": bounds.width, "height": bounds.height,
                               "units": "window points", "elements": targets, "text": text]
        return String(decoding: try JSONSerialization.data(withJSONObject: view, options: [.sortedKeys, .withoutEscapingSlashes]),
                      as: UTF8.self)
    }

    /// Looks through all labels. The view for the model holds only the first of them.
    func shows(_ name: String) -> Bool {
        elements.contains { $0.name.localizedCaseInsensitiveContains(name) }
            || labels.contains { $0.text.localizedCaseInsensitiveContains(name) }
    }

    func element(_ id: String?) throws -> Element {
        guard let id, let element = shown.first(where: { "e\($0.index)" == id }) else {
            throw ComputerError.nativeUnknown
        }
        return element
    }

    /// The text that belongs to a control. The driver lists no table rows, so this is what tells
    /// equal buttons of different rows apart, and it names a field whose label is a separate text.
    func near(_ element: Element) -> String {
        let related = labels.filter { abs($0.depth - element.depth) <= 1 }
        let line = related.filter {
            abs($0.rect.midY - element.center.y) <= min(40, max($0.rect.height, element.rect.height)) / 2
        }.sorted { $0.rect.minX < $1.rect.minX }
        guard element.editable else {
            return String(line.prefix(3).map(\.text).joined(separator: " · ").prefix(120))
        }
        let left = line.last { $0.rect.midX < element.rect.minX }
        let above = related.last {
            $0.rect.maxY <= element.rect.minY + 4 && element.rect.minY - $0.rect.maxY < 24
                && $0.rect.minX < element.rect.maxX && $0.rect.maxX > element.rect.minX
        }
        return (left ?? above)?.text ?? ""
    }

    /// The control from an earlier read as it is in this one. Nil if it is gone or can't be told
    /// from others like it: a wrong guess would press the button of another row.
    func find(_ target: Element, from old: Self) -> Element? {
        let now = elements.filter { $0.identity == target.identity }
        let before = old.elements.filter { $0.identity == target.identity }
        var found: Element?
        if now.count == 1, before.count == 1 {
            found = now[0]
        } else {
            let beside = now.map(near), planned = before.map(old.near), mine = old.near(target)
            if !mine.isEmpty, planned.filter({ $0 == mine }).count == 1, beside.filter({ $0 == mine }).count == 1 {
                found = zip(now, beside).first { $0.1 == mine }?.0
            } else if beside == planned {
                found = now.first { $0.index == target.index && $0.rect == target.rect }
            }
        }
        // A switch that was flipped meanwhile would be flipped back.
        return Self.toggles.contains(target.role) && found?.selected != target.selected ? nil : found
    }

    /// A question can wait for minutes. The answer holds only for the window it was asked about.
    func validate(_ old: Self, targets: [Element]) throws {
        guard bounds == old.bounds, content == old.content else { throw ComputerError.nativeStale }
        for element in targets {
            guard let current = elements.first(where: { $0.index == element.index }),
                  current.fingerprint == element.fingerprint, current.rect == element.rect else {
                throw ComputerError.nativeStale
            }
        }
    }

    func pixel(_ position: CGPoint) throws -> CGPoint {
        guard let pixels, CGRect(origin: .zero, size: bounds.size).contains(position) else { throw ComputerError.nativeStale }
        return CGPoint(x: floor(position.x * pixels.width / bounds.width),
                       y: floor(position.y * pixels.height / bounds.height))
    }

    private static func render(_ reply: CuaObject, size: CGSize, viewport: CGSize, masks: [CGRect]) -> CGImage? {
        guard let parts = reply["content"] as? [CuaObject],
              let encoded = parts.first(where: { $0["type"] as? String == "image" })?["data"] as? String,
              let bytes = Data(base64Encoded: encoded),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let raw = CGImageSourceCreateImageAtIndex(source, 0, nil),
              raw.width == Int(size.width), raw.height == Int(size.height),
              let context = CGContext(data: nil, width: raw.width, height: raw.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(raw, in: CGRect(origin: .zero, size: size))
        context.scaleBy(x: size.width / viewport.width, y: size.height / viewport.height)
        context.setFillColor(CGColor(gray: 0.72, alpha: 1))
        for mask in masks {
            context.fill(CGRect(x: mask.minX, y: viewport.height - mask.maxY, width: mask.width, height: mask.height))
        }
        return context.makeImage()
    }
}
