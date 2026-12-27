import AgentCore
import Foundation

/// One approval covers an app until the task ends. This decides which steps still need their own
/// question: the ones that reach other people, lose data, cost money or hand out access. A label
/// is all there is to go by, so the list is a net for mistakes and not a security boundary.
struct CuaStepPolicy {
    struct Question: Equatable {
        let title: String
        let reason: String?
    }

    /// A stray click here runs a command, changes the system or opens a vault. Every step asks.
    let everyStep: Bool
    /// Enter only starts a new line in these.
    private let plainEditor: Bool
    /// The address field looks like a search field, but Enter there opens any page with the user's sign-ins.
    private let browser: Bool

    init(bundle: String, name: String, browser: Bool = false) {
        self.browser = browser
        let id = bundle.lowercased()
        everyStep = Self.guarded.contains(id) || id.hasPrefix("com.jetbrains.")
            || Self.matches(name, "terminal|password|lastpass|dashlane|keepass|enpass|wallet|кошел")
        plainEditor = ["com.apple.textedit", "com.apple.notes", "com.apple.stickies", "com.apple.iwork.pages"].contains(id)
    }

    /// `text` is what the window says. It gives a meaning to buttons such as "OK".
    func question(for step: ComputerUseRequest, source: CuaWindowState.Element?, end: CuaWindowState.Element? = nil,
                  text: [String] = []) -> Question? {
        let reason = reason(for: step, source: source, end: end, text: text)
        guard everyStep || reason != nil else { return nil }
        let name = source.map { $0.name.isEmpty ? "элемент без названия" : "«\($0.name)»" } ?? "элемент"
        switch step.action {
        case "click": return Question(title: "Нажать \(name)?", reason: reason)
        case "doubleClick": return Question(title: "Нажать дважды \(name)?", reason: reason)
        case "rightClick": return Question(title: "Открыть контекстное меню?", reason: reason)
        case "typeText": return Question(title: "Ввести текст?", reason: reason)
        case "pressKey": return Question(title: "Нажать клавишу \(step.key ?? "")?", reason: reason)
        case "dragAndDrop": return Question(title: "Перетащить \(name)?", reason: reason)
        default: return nil
        }
    }

    private func reason(for step: ComputerUseRequest, source: CuaWindowState.Element?, end: CuaWindowState.Element?,
                        text: [String]) -> String? {
        guard let source else { return nil }
        switch (step.action, step.key) {
        case ("click", _), ("doubleClick", _), ("pressKey", "Space"):
            return Self.press(source, text: text)
        case ("pressKey", "Enter"):
            if source.search && !browser || plainEditor && source.role == "AXTextArea" { return nil }
            return "Enter может отправить сообщение или форму."
        case ("pressKey", "Backspace"), ("pressKey", "Delete"):
            return source.editable ? nil : "Это может удалить выбранное."
        case ("dragAndDrop", _):
            let labels = source.labels + (end?.labels ?? [])
            return labels.lazy.compactMap(Self.risk).first
                ?? (end?.labels.contains { Self.matches($0, #"trash|\bbin\b|корзин"#) } == true ? Self.risks[1].reason : nil)
        default: return nil
        }
    }

    private static func press(_ element: CuaWindowState.Element, text: [String]) -> String? {
        if element.editable { return nil }
        let row = rows.contains(element.role)
        if element.labels.isEmpty {
            return row ? nil : "Приложение не подписало этот элемент. Посмотрите в окне, что это."
        }
        // A long line in a list is somebody's text and not a command.
        if let reason = element.labels.lazy.filter({ !row || $0.count <= 40 }).compactMap(risk).first { return reason }
        guard element.labels.contains(where: { matches($0, answer) }) else { return nil }
        return text.lazy.compactMap(risk).first
    }

    static func isSearch(_ name: String) -> Bool {
        matches(name, #"\b(search|find|filter)\b|поиск|найти|искать|фильтр"#)
    }

    /// Why a control with this label needs a question, or nil for an ordinary one.
    static func risk(_ label: String) -> String? {
        // "Don't Allow" changes nothing. "Don't Save" is the one refusal that loses something.
        guard !matches(label, #"^\s*(do(n.?t| not) (?!save)|not now|never\b)"#) else { return nil }
        return risks.first { matches(label, "(?x)" + $0.words) }?.reason
    }

    /// Choosing one of these is not pressing a button.
    private static let rows: Set<String> = ["AXRow", "AXCell", "AXTable", "AXOutline", "AXList", "AXScrollArea", "AXStaticText"]

    /// Says yes to whatever the window asks.
    private static let answer = #"^\s*(ok(ay)?|yes|continue|proceed|next|done|finish|ок|да|продолжить|далее|готово|хорошо)\s*$"#

    private static let risks: [(reason: String, words: String)] = [
        ("Это может отправить данные другим людям.", #"""
            \b(send|submit|publish|post|tweet|upload|invite|call|dial|join|push|deploy|senden|absenden|enviar|publicar|envoyer|publier)\b|
            \b(отправ(ить|ь|ьте)|послать|опубликовать|выложить|пригласить|позвонить|\w*звонок|присоединиться|надіслати|опублікувати)\b
            """#),
        ("Это может удалить данные.", #"""
            \b(delete|remove|erase|discard|empty|reset|wipe|uninstall|overwrite|replace|revert|unsubscribe|deactivate|terminate|revoke)\b|
            \bclear\ \w|\b(don.?t|do\ not)\ save\b|\bto\ (the\ )?(trash|bin)\b|
            \bcancel\ (my\ |your\ |the\ )?(order|subscription|booking|reservation|plan|membership|trip)\b|
            \b(удалить|удалите|стереть|очистить|сбросить|заменить|перезаписать|отписаться|отозвать)\b|не\ сохранять|в\ корзину|
            отменить\ (заказ|подписку|бронь|бронирование|поездку)|
            \b(löschen|entfernen|verwerfen|eliminar|borrar|descartar|supprimer|effacer|видалити|стерти|очистити)\b
            """#),
        ("Это может стоить денег.", #"""
            \b(pay|buy|purchase|check\ ?out|donate|subscribe|withdraw|deposit|trade|swap|sell|bid|transfer|upgrade|free\ trial)\b|
            \bplace\ (your\ |an?\ |the\ )?order\b|\border\ now\b|^\s*order\s*$|\b(book|reserve|rent)\ now\b|^\s*(book|reserve)\s*$|
            \bоплат\w*|\b(заплатить|купить|заказать|оформить|подписаться|перевести|пополнить|пожертвовать|забронировать|продать|обменять)\b|
            \b(bezahlen|kaufen|bestellen|pagar|comprar|payer|acheter|commander|сплатити|купити|замовити)\b
            """#),
        ("Это может выдать доступ, установить программу или подтвердить действие.", #"""
            \b(allow|grant|authori[sz]e|trust|confirm|approve|accept|agree|install|permit)\b|
            \b(разрешить|предоставить|авторизовать|доверять|подтвердить|одобрить|принять|согласиться|согласен|согласна|установить)\b|
            \b(erlauben|zulassen|bestätigen|akzeptieren|installieren|permitir|confirmar|aceptar|instalar|autoriser|confirmer|accepter|installer)\b|
            \b(дозволити|підтвердити|прийняти|встановити)\b
            """#),
        ("Это может запустить команду или программу.", #"\b(run|execute|запустить|выполнить)\b"#)
    ]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let guarded: Set<String> = [
        // Terminals
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable", "net.kovidgoyal.kitty",
        "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
        // Code editors
        "com.apple.dt.xcode", "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity", "dev.kiro.desktop",
        "dev.zed.zed", "dev.zed.zed-preview", "com.google.android.studio", "com.panic.nova", "com.sublimetext.4",
        "com.barebones.bbedit", "org.gnu.emacs", "org.vim.macvim",
        // System settings and automation
        "com.apple.systempreferences", "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
        "com.apple.diskutility", "com.apple.activitymonitor",
        // Passwords and wallets
        "com.apple.passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "me.proton.pass.electron",
        "com.electron.exodus", "so.onekey.wallet", "com.ledger.live", "io.trezor.trezorsuite"
    ]
}
