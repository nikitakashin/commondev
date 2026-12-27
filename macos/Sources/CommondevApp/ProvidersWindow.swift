import Gateway
import SwiftUI

struct ProvidersWindow: View {
    @ObservedObject var model: AppModel
    /// `nil` shows the bundled gateway.
    @State private var draft: ProviderDraft?
    @State private var deleting: ModelProvider?
    @State private var pending: Pending?

    /// The list of known providers is on screen.
    @State private var adding = false

    private enum Pending { case open(UUID?), add }
    @State private var failure: String?
    private var hasChanges: Bool { draft?.hasChanges ?? false }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 220)
            Divider()
            Group {
                if let current = draft {
                    ProviderEditor(draft: Binding(get: { draft ?? current }, set: { draft = $0 }),
                                   doc: model.knownProviders.first { $0.id == current.catalogID }?.doc,
                                   hasChanges: hasChanges,
                                   isActive: model.activeProvider?.id == current.id,
                                   save: save, use: { model.selectProvider(current.id) },
                                   delete: { deleting = model.providers.first { $0.id == current.id } },
                                   cancel: { proceed(.add) })
                        .id(current.id)
                } else if adding {
                    ProviderPicker(model: model) { entry in
                        let same = model.providers.filter { $0.catalogID == entry?.id }.count
                        draft = ProviderDraft(adding: entry, name: entry.map { same == 0 ? $0.name : "\($0.name) \(same + 1)" })
                    }
                } else {
                    GatewayDetail(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 700, minHeight: 440)
        .onAppear { if draft == nil && !adding { open(model.activeProvider?.id) } }
        .task { await model.loadProviderCatalog() }
        .onChange(of: model.providers) { providers in
            guard let id = draft?.id, let provider = providers.first(where: { $0.id == id }) else { return }
            draft?.follow(provider)
        }
        .alert("Не получилось", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Закрыть") {}
        } message: { Text(failure ?? "") }
        .confirmationDialog("Сохранить изменения?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { next in
            Button("Сохранить") { if save() { proceed(next) } }
            Button("Не сохранять", role: .destructive) { proceed(next) }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить провайдера?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { provider in
            Button("Удалить", role: .destructive) {
                do { try model.deleteProvider(provider.id); open(nil) }
                catch { failure = error.localizedDescription }
            }
            Button("Отмена", role: .cancel) {}
        } message: { Text("«\($0.name)» и его API-ключ будут удалены с этого Mac.") }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row("Бесплатные модели", detail: "Встроенный шлюз", icon: "gift", selected: draft == nil && !adding,
                        active: model.useFreeModel) { request(.open(nil)) }
                    if !model.providers.isEmpty || draft?.isNew == true {
                        Text("Свои").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 3)
                    }
                    ForEach(model.providers) { provider in
                        row(provider.name, detail: provider.host, icon: "server.rack", selected: draft?.id == provider.id,
                            active: model.activeProvider?.id == provider.id) { request(.open(provider.id)) }
                    }
                    if let draft, draft.isNew {
                        row(draft.name.isEmpty ? "Новый провайдер" : draft.name, detail: "Не сохранён", icon: "plus.circle",
                            selected: true, active: false) {}
                    }
                }
                .padding(10)
            }
            Divider()
            Button { request(.add) } label: {
                Label("Добавить провайдера", systemImage: "plus")
                    .frame(maxWidth: .infinity)
                    .padding(12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .background(Color.primary.opacity(0.03))
    }

    private func row(_ title: String, detail: String, icon: String, selected: Bool, active: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if active {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor)
                        .help("Используется сейчас").accessibilityLabel("Используется сейчас")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func request(_ next: Pending) {
        if case .open(let id) = next, id == draft?.id, !(id == nil && adding) { return }
        if hasChanges { pending = next } else { proceed(next) }
    }

    private func proceed(_ next: Pending) {
        switch next {
        case .open(let id): open(id)
        case .add: draft = nil; adding = true
        }
    }

    private func open(_ id: UUID?) {
        adding = false
        draft = id.flatMap(savedDraft)
    }

    private func savedDraft(_ id: UUID) -> ProviderDraft? {
        model.providers.first { $0.id == id }.map { ProviderDraft($0, apiKey: KeychainStore.read(account: $0.keyAccount)) }
    }

    @discardableResult
    private func save() -> Bool {
        guard let draft else { return true }
        do {
            open(try model.saveProvider(draft).id)
            return true
        } catch {
            failure = error.localizedDescription
            return false
        }
    }
}

private struct ProviderEditor: View {
    @Binding var draft: ProviderDraft
    let doc: URL?
    let hasChanges: Bool
    let isActive: Bool
    let save: () -> Bool
    let use: () -> Void
    let delete: () -> Void
    let cancel: () -> Void
    @State private var checking = false
    @State private var showsDetails = false
    @State private var result: (ok: Bool, text: String)?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if draft.catalogID != nil {
                    Section {
                        SecureField("API-ключ", text: $draft.apiKey, prompt: Text(draft.needsKey ? "Вставьте ключ" : "Не указан"))
                    } header: {
                        HStack {
                            Text(draft.name)
                            Spacer()
                            if let doc { Link("Документация", destination: doc).font(.callout) }
                        }
                    } footer: {
                        Text("Адрес и модели подставятся сами. Ключ хранится только на этом Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section { addressFields; SecureField("API-ключ", text: $draft.apiKey, prompt: Text("Если нужен")) }
                }
                if !draft.address.isEmpty, draft.endpoint == nil {
                    Text("Адрес должен начинаться с http:// или https://").foregroundStyle(.red)
                }
                Section {
                    HStack {
                        Button(checking ? "Проверяю…" : "Проверить подключение", action: check)
                            .disabled(checking || draft.endpoint == nil)
                        Spacer()
                        if let result {
                            Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(result.ok ? Color.green : Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Section {
                    DisclosureGroup("Дополнительно", isExpanded: $showsDetails) {
                        if draft.catalogID != nil { addressFields }
                        TextField("Модель", text: $draft.modelName, prompt: Text("Выберите в панели чата"))
                    }
                } footer: {
                    if showsDetails {
                        Text("Модель вписывайте, только если её нет в списке под полем сообщения.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if draft.isNew {
                    Button("Назад", action: cancel)
                } else {
                    Button("Удалить…", role: .destructive, action: delete)
                }
                Spacer()
                if !draft.isNew && !hasChanges {
                    if isActive { Text("Используется сейчас").foregroundStyle(.secondary) }
                    else { Button("Использовать", action: use) }
                }
                Button(draft.isNew ? "Добавить" : "Сохранить") { _ = save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canSave)
            }
            .padding(14)
        }
        .onChange(of: draft.address) { _ in result = nil }
        .onChange(of: draft.apiKey) { _ in result = nil }
    }

    @ViewBuilder private var addressFields: some View {
        TextField("Название", text: $draft.name, prompt: Text("Например, Рабочий сервер"))
        TextField("Адрес API", text: $draft.address, prompt: Text(verbatim: "https://example.com/v1"))
    }

    private func check() {
        guard let endpoint = draft.endpoint else { return }
        let checked = draft
        checking = true
        result = nil
        Task { @MainActor in
            defer { checking = false }
            let outcome: (Bool, String)
            do {
                let models = try await CatalogModel.load(chatEndpoint: endpoint, apiKey: checked.apiKey)
                if !checked.apiKey.isEmpty, await CatalogModel.listIsPublic(chatEndpoint: endpoint) {
                    outcome = (true, "Сервер отвечает, моделей: \(models.count). Ключ он проверит при первом сообщении.")
                } else {
                    outcome = (true, "Подключено, моделей: \(models.count)")
                }
            } catch { outcome = (false, error.localizedDescription) }
            if draft.address == checked.address, draft.apiKey == checked.apiKey { result = outcome }
        }
    }
}

private struct ProviderPicker: View {
    @ObservedObject var model: AppModel
    /// `nil` means a server that is not in the catalog.
    let choose: (CatalogProvider?) -> Void
    @State private var search = ""
    @FocusState private var focused: Bool

    var body: some View {
        let found = ProviderCatalog.search(search, in: model.knownProviders)
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Найти провайдера", text: $search).textFieldStyle(.plain).focused($focused)
                    .onSubmit { if !search.isEmpty, let first = found.first { choose(first) } }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(14)
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(found) { entry in
                        ProviderPickerRow(title: entry.name, detail: entry.host,
                                          note: entry.modelCount == 0 ? nil : "моделей: \(entry.modelCount)") { choose(entry) }
                    }
                    if model.knownProviders.isEmpty {
                        ProgressView().controlSize(.small).padding(30)
                    } else if found.isEmpty {
                        Text("Такого провайдера в списке нет. Добавьте его по адресу.")
                            .foregroundStyle(.secondary).padding(30)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
            Divider()
            HStack {
                Text("Список провайдеров: models.dev").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Другой сервер…") { choose(nil) }
            }
            .padding(14)
        }
        .onAppear { focused = true }
    }
}

private struct ProviderPickerRow: View {
    let title: String
    let detail: String
    let note: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(hovered ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct GatewayDetail: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "gift").font(.system(size: 30)).foregroundStyle(Color.accentColor)
            Text("Бесплатные модели").font(.title2.weight(.semibold))
            Text("Шлюз FreeLLMAPI встроен в приложение и работает без ключа. Он сам выбирает сервис для каждой модели, поэтому доступность и скорость могут меняться.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.useFreeModel {
                Label("Используется сейчас", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                Button("Использовать") { model.selectProvider(nil) }
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
