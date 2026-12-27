import SwiftUI

/// Every setting here applies at once. Model providers have their own window.
struct SettingsWindow: View {
    @ObservedObject var model: AppModel
    @AppStorage("settingsPane") private var pane = Pane.general

    enum Pane: String, CaseIterable {
        case general, search, computer, cursor, agent

        var title: String {
            switch self {
            case .general: return "Основные"
            case .search: return "Веб-поиск"
            case .computer: return "Компьютер"
            case .cursor: return "Курсор агента"
            case .agent: return "Самообучение"
            }
        }

        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .search: return "magnifyingglass"
            case .computer: return "macwindow"
            case .cursor: return "cursorarrow"
            case .agent: return "sparkles"
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Pane.allCases, id: \.self) { item in
                    Button { pane = item } label: {
                        HStack(spacing: 9) {
                            Image(systemName: item.icon).foregroundStyle(.secondary).frame(width: 18)
                            Text(item.title).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 32)
                        .background(pane == item ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(pane == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 210)
            .background(Color.primary.opacity(0.03))
            Divider()
            Form {
                switch pane {
                case .general: GeneralSettings(model: model)
                case .search: WebSearchSettingsPane(model: model)
                case .computer: ComputerSettings(cursor: model.computer.cursor)
                case .cursor: CursorSettingsPane(cursor: model.computer.cursor)
                case .agent: HarnessSettings(model: model, harness: model.harness)
                }
            }
            .formStyle(.grouped)
            .id(pane)
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}

/// A switch with an explanation under its title.
struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("windowZoom") private var zoom = 100
    @AppStorage("dictationLanguage") private var dictationLanguage = "ru-RU"

    private enum ContextChoice: Hashable { case model, preset(Int), custom }

    private var contextChoice: Binding<ContextChoice> {
        Binding(get: {
            guard let limit = model.contextLimit else { return .model }
            return ContextLimit.choices.contains(limit) ? .preset(limit) : .custom
        }, set: { choice in
            switch choice {
            case .model: model.contextLimit = nil
            case .preset(let tokens): model.contextLimit = tokens
            case .custom: model.contextLimit = 200_000
            }
        })
    }

    private static func title(_ tokens: Int) -> String { tokens >= 1_000_000 ? "\(tokens / 1_000_000) млн" : "\(tokens / 1_000) тыс." }

    private var contextNote: String {
        let general = "Когда чат дорастает до этого размера, старые сообщения заменяются для модели кратким пересказом. Сама переписка остаётся. Чем больше размер, тем дороже каждый запрос."
        if let window = model.modelContextLength {
            return "\(general) Окно \(model.modelTitle): \(ComposerModelPanel.contextTitle(window)), часть его остаётся под ответ. Больше окна модели отправить нельзя."
        }
        return "\(general) Размер окна \(model.modelTitle) неизвестен, поэтому по умолчанию взято \(ComposerModelPanel.contextTitle(ContextLimit.unknown))."
    }

    var body: some View {
        Section("Модели") {
            LabeledContent("Провайдер", value: model.activeProvider?.name ?? "Бесплатные модели")
            HStack {
                Spacer()
                Button("Настроить провайдеров…") { model.openWindow.send(.providers) }
            }
        }
        Section {
            Picker("Размер контекста до сжатия", selection: contextChoice) {
                Text("По окну модели").tag(ContextChoice.model)
                ForEach(ContextLimit.choices, id: \.self) { Text(Self.title($0)).tag(ContextChoice.preset($0)) }
                Text("Своё число").tag(ContextChoice.custom)
            }
            if contextChoice.wrappedValue == .custom {
                TextField("Токенов", value: Binding(
                    get: { model.contextLimit ?? 0 },
                    set: { model.contextLimit = min(max($0, ContextLimit.range.lowerBound), ContextLimit.range.upperBound) }
                ), format: .number)
            }
            LabeledContent("Сейчас сжатие после", value: "\(ComposerModelPanel.contextTitle(model.contextTokens)) токенов")
        } header: {
            Text("Контекст чата")
        } footer: {
            Text(contextNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Section("Внешний вид") {
            Picker("Тема", selection: $appearance) {
                Text("Системная").tag("system")
                Text("Светлая").tag("light")
                Text("Тёмная").tag("dark")
            }
            .pickerStyle(.segmented)
            TideAccentPicker()
            Picker("Масштаб окна чата", selection: $zoom) {
                ForEach(Array(stride(from: 70, through: 150, by: 10)), id: \.self) { Text("\($0)%").tag($0) }
            }
        }
        Section("Диктовка") {
            Picker("Язык", selection: $dictationLanguage) {
                Text("Русский").tag("ru-RU")
                Text("English").tag("en-US")
            }
        }
    }
}

private struct HarnessSettings: View {
    @ObservedObject var model: AppModel
    @ObservedObject var harness: HarnessSupport

    var body: some View {
        let hasProject = model.selectedSession?.project != nil
        Section {
            SettingToggle(title: "Harness²",
                          detail: "Агент пробует разные инструкции на копиях ваших задач и оставляет те, что помогают.",
                          isOn: Binding(get: { harness.enabled }, set: { harness.setEnabled($0) }))
                .disabled(!hasProject)
            if harness.enabled && !harness.status.isEmpty {
                Text(harness.status).font(.callout).foregroundStyle(.secondary)
            }
        } footer: {
            Text(hasProject
                 ? "Действует для проекта открытого чата. Проверки тратят дополнительные запросы к модели. После выключения агент вернётся к стандартным инструкциям."
                 : "Откройте чат с папкой проекта, чтобы включить Harness².")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
