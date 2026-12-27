import SwiftUI
import AgentCore

enum TranscriptRow: Identifiable {
    case message(ChatMessage)
    case activity(id: UUID, userMessageID: UUID?, entries: [ChatMessage])

    var id: UUID {
        switch self {
        case let .message(message): return message.id
        case let .activity(id, _, _): return id
        }
    }

    static func rows(for messages: [ChatMessage]) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var pending: [TranscriptRow] = []
        var previouslyQueued: ArraySlice<ChatMessage> = []
        var entries: [ChatMessage] = []
        var userMessageID: UUID?
        var insertion = 0

        func finishActivity() {
            guard let first = entries.first else { return }
            rows.insert(.activity(id: first.id, userMessageID: userMessageID, entries: entries), at: insertion)
            entries = []
        }

        var previousWasUser = false
        for message in messages {
            if message.queued == true {
                pending.append(.message(message))
                continue
            }
            let effort = message.role == "system" && message.text.hasPrefix("Effort:")
            // Older builds left a consumed queue item at its enqueue position. Its
            // actual execution starts at the next effort record without a user row.
            if message.role == "user", message.queued == false {
                previouslyQueued.append(message)
                continue
            }
            if effort, !previousWasUser, let started = previouslyQueued.popFirst() {
                finishActivity()
                userMessageID = started.id
                rows.append(.message(started))
            }
            previousWasUser = message.role == "user"
            if message.role == "user" {
                finishActivity()
                userMessageID = message.id
            }
            let metadata = effort || (message.role == "system" && message.text.hasPrefix("Модель:"))
            if message.role == "tool" || metadata {
                if entries.isEmpty { insertion = rows.count }
                entries.append(message)
            } else {
                rows.append(.message(message))
            }
        }
        finishActivity()
        return rows + previouslyQueued.map(TranscriptRow.message) + pending
    }
}

struct ActivityDisclosure: View {
    let entries: [ChatMessage]
    var agents: [AgentCard] = []
    var stopAgent: (UUID) -> Void = { _ in }
    var openAgent: (UUID) -> Void = { _ in }
    @State private var expanded = false

    // Start and result records share a bracketed call ID in both current and older histories.
    static func label(for entries: [ChatMessage], hasAgents: Bool = false) -> String {
        var calls = Set<Substring>()
        var hasTools = false
        for entry in entries where entry.role == "tool" {
            hasTools = true
            if entry.text.first == "[", let end = entry.text.firstIndex(of: "]") {
                calls.insert(entry.text.dropFirst()[..<end])
            }
        }
        if !hasTools && !hasAgents { return "Параметры ответа" }
        if entries.contains(where: { $0.role == "tool" && $0.text.contains("] computer_use · ") }) {
            return "Интерфейс и действия агента · \(calls.count)"
        }
        if entries.contains(where: { $0.role == "tool" && $0.text.hasSuffix("] web_search") }) {
            return "Веб-поиск и действия агента · \(calls.count)"
        }
        if entries.contains(where: { $0.role == "tool" && $0.text.hasSuffix("] web_fetch") }) {
            return "Чтение страниц и действия агента · \(calls.count)"
        }
        return calls.isEmpty ? "Действия агента" : "Действия агента · \(calls.count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold)).frame(width: 10)
                    Text(Self.label(for: entries, hasAgents: !agents.isEmpty)).font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Развёрнуто" : "Свёрнуто")
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(agents) { agent in
                        Button {
                            openAgent(agent.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkle")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(agent.title)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(agent.status)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if agent.canStop {
                                    Button("Остановить") { stopAgent(agent.id) }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(entries) { entry in
                        if let search = SearchActivity.parse(entry.text), entry.role == "tool" {
                            VStack(alignment: .leading, spacing: 6) {
                                let name = WebSearchDraft.names[search.provider] ?? search.provider
                                Text("Результаты поиска · \(name)").font(.caption.weight(.semibold))
                                if search.results.isEmpty {
                                    Text("Источники не найдены").font(.caption)
                                }
                                ForEach(Array(search.results.enumerated()), id: \.offset) { _, result in
                                    VStack(alignment: .leading, spacing: 2) {
                                        if let url = result.safeURL {
                                            Link(result.title.isEmpty ? url.absoluteString : result.title, destination: url)
                                                .font(.caption.weight(.medium))
                                        } else {
                                            Text(result.title).font(.caption.weight(.medium))
                                        }
                                        if let snippet = result.snippet, !snippet.isEmpty {
                                            Text(snippet).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                        }
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } else if entry.role == "tool", let page: WebFetchResult = SearchActivity.decode(entry.text) {
                            DisclosureGroup {
                                if let url = URL(string: page.url), WebSearchService.safeURL(url) {
                                    Link(page.title ?? url.host ?? url.absoluteString, destination: url)
                                        .font(.caption.weight(.medium))
                                }
                                if page.truncated { Text("Показана часть страницы").font(.caption) }
                                Text(page.content).font(.caption).textSelection(.enabled)
                            } label: {
                                let name = WebSearchDraft.names[page.provider] ?? page.provider
                                Text("Страница прочитана · \(name)").font(.caption.weight(.semibold))
                            }
                        } else {
                            let label = entry.role == "tool" ? Self.toolLabel(entry.text) : entry.text
                            Text(label)
                                .font(entry.role == "tool" ? .system(.caption, design: .monospaced) : .caption)
                                .foregroundStyle(entry.role == "tool" ? Color.primary : .secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.leading, 17)
            }
        }
        .foregroundStyle(.secondary)
    }

    static func toolLabel(_ text: String) -> String {
        if let action = text.components(separatedBy: "] computer_use · ").dropFirst().first {
            let titles = [
                "attachApp": "Подключение к приложению", "open": "Открытие страницы", "observe": "Осмотр окна", "screenshot": "Локальный снимок",
                "moveTo": "Движение курсора", "hover": "Наведение", "click": "Нажатие",
                "doubleClick": "Двойное нажатие", "rightClick": "Нажатие правой кнопкой",
                "typeText": "Ввод текста", "pressKey": "Клавиатура", "scroll": "Прокрутка",
                "dragAndDrop": "Перетаскивание", "waitFor": "Ожидание элемента",
                "batch": "Несколько шагов"
            ]
            if let title = titles[action] { return "Computer Use · " + title }
        }
        if text.hasSuffix("] web_search") { return "Поиск источников в интернете" }
        if text.hasSuffix("] web_fetch") { return "Чтение веб-страницы" }
        return text
    }
}

/// Only search result URLs are made clickable; all returned text stays plain text.
struct SearchActivity: Decodable {
    struct Result: Decodable {
        let title: String
        let url: String
        let snippet: String?

        var safeURL: URL? {
            guard let url = URL(string: url), WebSearchService.safeURL(url) else { return nil }
            return url
        }
    }
    let provider: String
    let results: [Result]

    static func parse(_ text: String) -> SearchActivity? {
        decode(text)
    }

    static func decode<T: Decodable>(_ text: String) -> T? {
        guard text.first == "[", let end = text.firstIndex(of: "]") else { return nil }
        let body = text[text.index(after: end)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = body.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
