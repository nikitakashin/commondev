import AgentCore
import CryptoKit
import XCTest
@testable import CommondevApp

final class CuaStepPolicyTests: XCTestCase {
    private func element(_ labels: String..., role: String = "AXButton", editable: Bool = false, search: Bool = false) -> CuaWindowState.Element {
        CuaWindowState.Element(index: 1, token: "", role: role, subrole: "", labels: labels, name: labels.first ?? "",
                               editable: editable, search: search, enabled: true, filled: false, selected: nil, depth: 0,
                               rect: .zero, fingerprint: SHA256.hash(data: Data()))
    }

    private let mail = CuaStepPolicy(bundle: "com.apple.mail", name: "Mail")
    private let click = ComputerUseRequest(action: "click")
    private func press(_ key: String) -> ComputerUseRequest { .init(action: "pressKey", key: key) }

    func testLabelsThatNeedAQuestion() {
        let asked: [String: [String]] = [
            "отправить": ["Send", "Send…", "Send message", "Отправить", "Отправить всем", "Опубликовать", "Post", "Publish now",
                          "Join meeting", "Видеозвонок", "Позвонить", "Upload", "Senden"],
            "удалить": ["Delete", "Delete…", "УДАЛИТЬ", "Удалить чат", "Remove from list", "Clear history", "Empty Trash", "Очистить",
                        "Move to Trash", "Переместить в корзину", "Don't Save", "Don’t Save", "Не сохранять", "Reset", "Сбросить настройки",
                        "Replace All", "Cancel subscription", "Отменить подписку", "Löschen"],
            "денег": ["Pay", "Pay $20", "Buy now", "Оплатить", "Оплата заказа", "Купить", "Checkout", "Check out", "Place your order",
                      "Перевести", "Subscribe", "Donate", "Sell"],
            "доступ": ["Allow", "Разрешить", "Install", "Установить", "I agree", "Accept", "Принять", "Подтвердить", "Trust This Computer"],
            "команду": ["Run", "Execute query", "Запустить"]
        ]
        for (word, labels) in asked {
            for label in labels {
                XCTAssertTrue(CuaStepPolicy.risk(label)?.contains(word) == true, "\(label): \(CuaStepPolicy.risk(label) ?? "no question")")
            }
        }
    }

    func testOrdinaryLabelsAreNotAskedAbout() {
        for label in ["OK", "Cancel", "Отмена", "Сохранить", "Save", "Next", "Далее", "Открыть", "Sent", "Отправленные", "Удалённые",
                      "Недавно удалённые", "Posts", "Calls", "Звонки", "All Clear", "Clear", "Payments", "Buyers", "Новый чат", "Reply",
                      "Ответить", "Archive", "Настройки", "Don't Allow", "Don’t Allow", "Not Now", "Never", "Bookmarks", "Orders",
                      "Предустановка", "Running", "Runner", "7", "+", "Equals", "Поиск", "Обновить", "Remind later"] {
            XCTAssertNil(CuaStepPolicy.risk(label), label)
        }
    }

    func testEveryLabelOfAControlCounts() {
        XCTAssertNil(mail.question(for: click, source: element("Готово")))
        XCTAssertNotNil(mail.question(for: click, source: element("Стрелка", "Send")))
        XCTAssertNotNil(mail.question(for: .init(action: "doubleClick"), source: element("Delete")))
        XCTAssertNotNil(mail.question(for: press("Space"), source: element("Delete")))
        XCTAssertNil(mail.question(for: .init(action: "rightClick"), source: element("Delete")))
        XCTAssertNil(mail.question(for: .init(action: "hover"), source: element("Delete")))
        // Putting the caret into a field called "Send to" sends nothing.
        XCTAssertNil(mail.question(for: click, source: element("Send to", role: "AXTextField", editable: true)))
    }

    func testAnswersTakeTheirMeaningFromTheWindow() {
        let asked = ["Удалить чат «Анна»?", "Это нельзя отменить."]
        for answer in ["OK", "Да", "Yes", "Продолжить"] {
            XCTAssertEqual(mail.question(for: click, source: element(answer), text: asked)?.reason, "Это может удалить данные.", answer)
            XCTAssertNil(mail.question(for: click, source: element(answer), text: ["Файл сохранён"]), answer)
        }
        XCTAssertNil(mail.question(for: click, source: element("Отмена"), text: asked))
        XCTAssertNil(mail.question(for: click, source: element("Открыть"), text: asked))
    }

    func testControlsWithoutALabelAskUnlessTheyOnlySelect() {
        XCTAssertEqual(mail.question(for: click, source: element())?.title, "Нажать элемент без названия?")
        XCTAssertNil(mail.question(for: click, source: element(role: "AXRow")))
        XCTAssertNil(mail.question(for: click, source: element(role: "AXTextArea", editable: true)))
    }

    func testChoosingAMessageIsNotACommand() {
        let preview = "Анна: отправь мне, пожалуйста, файл с отчётом до вечера"
        XCTAssertNil(mail.question(for: click, source: element(preview, role: "AXRow")))
        XCTAssertNotNil(mail.question(for: click, source: element(preview)))
        XCTAssertNotNil(mail.question(for: click, source: element("Удалить аккаунт", role: "AXRow")))
    }

    func testEnterAsksUnlessItCannotSend() {
        let area = element("Сообщение", role: "AXTextArea", editable: true)
        let search = element("Поиск", role: "AXTextField", editable: true, search: true)
        XCTAssertNotNil(mail.question(for: press("Enter"), source: area))
        XCTAssertNotNil(mail.question(for: press("Enter"), source: element("Имя", role: "AXTextField", editable: true)))
        XCTAssertNil(mail.question(for: press("Enter"), source: search))
        let notes = CuaStepPolicy(bundle: "com.apple.Notes", name: "Notes")
        XCTAssertNil(notes.question(for: press("Enter"), source: area))
        XCTAssertNotNil(notes.question(for: press("Enter"), source: element("Имя", role: "AXTextField", editable: true)))
        // An address field is also called a search field, and Enter there opens any page.
        let chrome = CuaStepPolicy(bundle: "com.google.Chrome", name: "Google Chrome", browser: true)
        XCTAssertNotNil(chrome.question(for: press("Enter"), source: search))
        for key in ["Tab", "Escape", "ArrowDown", "Home"] { XCTAssertNil(mail.question(for: press(key), source: area), key) }
        for key in ["Backspace", "Delete"] {
            XCTAssertNil(mail.question(for: press(key), source: area), key)
            XCTAssertNotNil(mail.question(for: press(key), source: element("Письмо", role: "AXRow")), key)
        }
    }

    func testDraggingToTheTrashAsks() {
        let drag = ComputerUseRequest(action: "dragAndDrop")
        XCTAssertNotNil(mail.question(for: drag, source: element("Файл"), end: element("Корзина")))
        XCTAssertNotNil(mail.question(for: drag, source: element("File"), end: element("Trash")))
        XCTAssertNil(mail.question(for: drag, source: element("Файл"), end: element("Архив")))
    }

    func testSensitiveAppsAskBeforeEveryInput() {
        for (bundle, name) in [("com.apple.Terminal", "Терминал"), ("com.microsoft.VSCode", "Code"), ("com.jetbrains.pycharm", "PyCharm"),
                               ("com.apple.systempreferences", "Системные настройки"), ("com.1password.1password", "1Password"),
                               ("com.apple.Passwords", "Пароли"), ("example.unknown", "My Wallet"), ("example.shell", "Super Terminal")] {
            let policy = CuaStepPolicy(bundle: bundle, name: name)
            XCTAssertTrue(policy.everyStep, name)
            for step: ComputerUseRequest in [click, .init(action: "typeText", text: "ls"), press("Tab"), .init(action: "rightClick")] {
                XCTAssertNotNil(policy.question(for: step, source: element("Файл")), "\(name) \(step.action)")
            }
            XCTAssertNil(policy.question(for: .init(action: "scroll"), source: nil))
        }
        for (bundle, name) in [("com.apple.calculator", "Калькулятор"), ("com.apple.TextEdit", "TextEdit"), ("com.apple.mail", "Почта")] {
            XCTAssertFalse(CuaStepPolicy(bundle: bundle, name: name).everyStep, name)
        }
    }
}
