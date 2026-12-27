import Gateway
import SwiftUI

struct ComposerModelPicker: View {
    @ObservedObject var model: AppModel
    @State private var presented = false

    var body: some View {
        let mode = model.selectedWorkMode
        let modelTitle = model.modelTitle
        Button { presented.toggle() } label: {
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    Text(modelTitle).frame(maxWidth: 220).fixedSize(horizontal: true, vertical: false)
                    Text(modelTitle)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                if mode != .standard { Text(mode.title).foregroundStyle(.secondary).fixedSize() }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                if presented { Capsule().fill(Color.primary.opacity(0.08)) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Модель и усилие")
        .accessibilityValue("\(modelTitle), \(mode.title)")
        .help(model.useFreeModel || !model.hasCustomModel ? "Выбрать модель и усилие" : model.modelName)
        .task(id: model.activeProvider?.id) {
            // The list brings the name and the price of the selected model.
            if model.activeProvider != nil, model.customCatalog.models.isEmpty { await model.loadCustomModels() }
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            ComposerModelPanel(model: model) {
                presented = false
                model.openWindow.send(.providers)
            }
        }
    }
}

struct ComposerModelPanel: View {
    @ObservedObject var model: AppModel
    let openSettings: () -> Void
    @State private var search = ""
    @State private var retry = 0

    private struct Request: Hashable { let endpoint: String?; let provider: UUID?; let retry: Int }
    private var showsCustom: Bool { !model.useFreeModel }
    private var request: Request {
        showsCustom ? Request(endpoint: model.endpoint, provider: model.activeProviderID, retry: retry)
                    : Request(endpoint: nil, provider: nil, retry: retry)
    }
    private var catalog: ModelCatalogState { showsCustom ? model.customCatalog : model.gatewayCatalog }
    private var filtered: [CatalogModel] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return catalog.models }
        return catalog.models.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    providerMenu
                    Button(action: openSettings) {
                        Image(systemName: "gearshape").frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Настройки провайдера")
                    .accessibilityLabel("Настройки провайдера")
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Найти модель", text: $search).textFieldStyle(.plain)
                    if catalog.loading { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(12)
            modelList.frame(height: 236)
            Divider()
            effortSection.padding(12)
        }
        .frame(width: 360)
        .onChange(of: request) { _ in search = "" }
        .task(id: request) {
            if showsCustom { await model.loadCustomModels() } else { await model.loadGatewayModels() }
        }
    }

    private var providerMenu: some View {
        Menu {
            providerButton("Бесплатные модели", id: nil)
            if !model.providers.isEmpty { Divider() }
            ForEach(model.providers) { providerButton($0.name, id: $0.id) }
            Divider()
            Button("Настроить провайдеров…", action: openSettings)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: showsCustom ? "server.rack" : "gift").foregroundStyle(.secondary)
                Text(model.activeProvider?.name ?? (showsCustom ? "Свой API" : "Бесплатные модели"))
                    .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Провайдер")
    }

    private func providerButton(_ title: String, id: UUID?) -> some View {
        Toggle(title, isOn: Binding(get: { model.activeProvider?.id == id && model.useFreeModel == (id == nil) },
                                    set: { _ in model.selectProvider(id) }))
    }

    private var modelList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    if search.isEmpty { pinnedRow }
                    ForEach(filtered) { item in
                        row(item.name, id: item.id, context: item.contextLength, selected: isSelected(item)) {
                            if showsCustom { model.selectCustomModel(item) } else { model.selectBuiltinModel(item) }
                        }
                        .id(item.id)
                    }
                    if let error = catalog.error {
                        message(error, button: "Повторить") { retry += 1 }
                    } else if filtered.isEmpty && !catalog.loading && !(search.isEmpty && catalog.models.isEmpty) {
                        message("Ничего не нашлось.")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .onChange(of: catalog.models) { models in
                if let selected = models.first(where: isSelected) { proxy.scrollTo(selected.id, anchor: .center) }
            }
            .onAppear {
                if let selected = catalog.models.first(where: isSelected) { proxy.scrollTo(selected.id, anchor: .center) }
            }
        }
    }

    /// The router option, or a manually entered model that the server does not list.
    @ViewBuilder private var pinnedRow: some View {
        if !showsCustom {
            row("Автомодель", detail: "Шлюз сам выберет доступную", id: "auto:fast",
                selected: model.useFreeModel && model.builtinModel == "auto:fast") { model.selectBuiltinModel(nil) }
        } else if model.hasCustomModel, !catalog.models.contains(where: { $0.id == model.modelName }) {
            row(model.customModelTitle(model.modelName), detail: "Указана в настройках", id: model.modelName, selected: !model.useFreeModel) {
                model.selectModel(useFree: false)
            }
        }
    }

    private func isSelected(_ item: CatalogModel) -> Bool {
        showsCustom ? !model.useFreeModel && model.modelName == item.id
                    : model.useFreeModel && model.builtinModel == item.id
    }

    private func row(_ title: String, detail: String? = nil, id: String, context: Int? = nil,
                     selected: Bool, action: @escaping () -> Void) -> some View {
        ComposerModelRow(title: title, detail: detail, context: context.map(Self.contextTitle), selected: selected, action: action)
            .help(id)
    }

    static func contextTitle(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            let millions = Double(tokens) / 1_000_000
            return millions.rounded() == millions || millions >= 10 ? "\(Int(millions))M" : String(format: "%.1fM", millions).replacingOccurrences(of: ".0M", with: "M")
        }
        return tokens >= 1_000 ? "\(tokens / 1_000)K" : "\(tokens)"
    }

    private func message(_ text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 10) {
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let button { Button(button, action: action) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var effortSection: some View {
        let levels = model.availableEfforts
        return VStack(alignment: .leading, spacing: 8) {
            Text("Усилие").font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                effortCard(.standard, detail: model.defaultEffort.map { "У модели: \(ChatWorkMode.title(forLevel: $0))" } ?? "Решает модель")
                effortCard(.ultracode, detail: "Исследование и проверка")
            }
            if !levels.isEmpty {
                ComposerSegments(items: levels.map(ChatWorkMode.level), selection: model.selectedWorkMode,
                                 title: \.title, prominent: true) { model.setWorkMode($0) }
            }
        }
    }

    private func effortCard(_ mode: ChatWorkMode, detail: String) -> some View {
        let selected = model.selectedWorkMode == mode
        return Button { model.setWorkMode(mode) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(mode.title).font(.callout.weight(selected ? .semibold : .regular))
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ComposerSegments<Item: Hashable>: View {
    let items: [Item]
    let selection: Item
    let title: (Item) -> String
    var prominent = false
    let select: (Item) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                Button { select(item) } label: {
                    Text(title(item))
                        .font((prominent ? Font.caption : .callout).weight(selected ? .semibold : .regular))
                        .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                        .foregroundStyle(selected && prominent ? Color.white : Color.primary)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(selected ? (prominent ? Color.accentColor : Color.primary.opacity(0.13)) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ComposerModelRow: View {
    let title: String
    let detail: String?
    let context: String?
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
                    .frame(width: 12)
                Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let note = detail ?? context {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(Color.primary.opacity(hovered ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ComposerPermissionPicker: View {
    @ObservedObject var model: AppModel
    @State private var presented = false
    @State private var confirmFullAccess = false

    var body: some View {
        Button { presented.toggle() } label: {
            Label(model.approvalMode.title, systemImage: "shield")
                .foregroundStyle(model.approvalMode == .fullAccess ? Color.orange : Color.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Capsule())
                .background {
                    if presented { Capsule().fill(Color.primary.opacity(0.08)) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Разрешения агента")
        .accessibilityValue(model.approvalMode.title)
        .help("Разрешения агента")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Разрешения для этого чата")
                    .font(.headline)
                    .padding(.bottom, 5)
                ForEach(ChatApprovalMode.allCases, id: \.self) { mode in
                    let selected = model.approvalMode == mode
                    let needsFolder = mode == .projectEdits && model.selectedSession?.project == nil
                    Button {
                        presented = false
                        if mode == .fullAccess && !selected { confirmFullAccess = true }
                        else { model.setApprovalMode(mode) }
                    } label: {
                        ComposerOptionLabel(title: mode.title,
                                            detail: needsFolder ? "Сначала выберите папку проекта." : mode.detail,
                                            selected: selected,
                                            tint: mode == .fullAccess ? .orange : .primary)
                    }
                    .buttonStyle(.plain)
                    .disabled(needsFolder || !model.canChangeApprovalMode)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if model.isPlanning {
                    Text("Сейчас включён режим плана. Агент только читает файлы.")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
            }
            .padding(14)
            .frame(width: 325, alignment: .leading)
        }
        .alert("Включить полный доступ к действиям?", isPresented: $confirmFullAccess) {
            Button("Отмена", role: .cancel) {}
            Button("Включить", role: .destructive) { model.setApprovalMode(.fullAccess) }
        } message: {
            Text("Агент сможет выполнять команды и правки без подтверждения. Режим сбросится после выхода из приложения или смены папки.")
        }
    }
}

private struct ComposerOptionLabel: View {
    let title: String
    let detail: String?
    let selected: Bool
    var tint: Color = .primary

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(tint).lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if selected {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 29)
        .background(selected ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}
