import AgentCore
import Foundation
import Security
import SwiftUI

/// Search keys are stored separately from preferences and chat history.
enum WebSearchKeychain {
    private static let service = "dev.commondev.web-search"

    static func read(_ account: String) throws -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = value as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func save(_ value: String, account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { SecCopyErrorMessageString(status, nil) as String? ?? "Ошибка Keychain (\(status))" }
    }
}

struct WebSearchDraft: Equatable {
    static let providers = ["exa", "parallel", "you", "tavily", "firecrawl", "tinyfish", "github", "wikipedia", "europepmc", "openalex"]
    static let providersWithKeys = ["exa", "tavily", "parallel", "firecrawl", "tinyfish", "openalex"]
    static let names = [
        "exa": "Exa", "tavily": "Tavily", "you": "You.com", "parallel": "Parallel",
        "firecrawl": "Firecrawl", "tinyfish": "TinyFish", "github": "GitHub",
        "wikipedia": "Wikipedia", "europepmc": "Europe PMC", "openalex": "OpenAlex", "jinaReader": "Jina Reader"
    ]
    var enabled = true
    var mode: WebSearchMode = .auto
    var manualProvider = "exa"
    var enabledProviders = WebSearchSettings.defaultProviderIDs
    var timeout: Double = 15
    var keys: [String: String] = [:]
    var keyedProviders: Set<String> = []
    var jinaReaderEnabled = true
    var keyReadErrors: [String: String] = [:]
    private var originalKeys: [String: String] = [:]
    var allowPaidRequests: Bool { !keyedProviders.isEmpty }

    static func load(defaults: UserDefaults = .standard,
                     readKey: (String) throws -> String = WebSearchKeychain.read) -> WebSearchDraft {
        var draft = WebSearchDraft()
        draft.enabled = defaults.object(forKey: "webSearch.enabled") as? Bool ?? true
        draft.mode = WebSearchMode(rawValue: defaults.string(forKey: "webSearch.mode") ?? "auto") ?? .auto
        draft.manualProvider = defaults.string(forKey: "webSearch.manualProvider") ?? "exa"
        if let providers = defaults.stringArray(forKey: "webSearch.providers") {
            draft.enabledProviders = Set(providers)
            let known = Set(defaults.stringArray(forKey: "webSearch.knownProviders") ?? ["exa", "tavily"])
            draft.enabledProviders.formUnion(WebSearchSettings.defaultProviderIDs.subtracting(known))
        }
        let timeout = defaults.double(forKey: "webSearch.timeout")
        if timeout > 0 { draft.timeout = timeout }
        draft.keyedProviders = Set(defaults.stringArray(forKey: "webSearch.keyedProviders")
            ?? (defaults.bool(forKey: "webSearch.allowPaidRequests") ? ["tavily"] : []))
        draft.jinaReaderEnabled = defaults.object(forKey: "webSearch.jinaReaderEnabled") as? Bool ?? true
        for id in providersWithKeys {
            do { draft.keys[id] = try readKey(id) }
            catch {
                draft.keyReadErrors[id] = error.localizedDescription
            }
        }
        draft.originalKeys = draft.keys
        return draft
    }

    mutating func markSaved() { originalKeys = keys }

    func save(defaults: UserDefaults = .standard) throws {
        let changed = Self.providersWithKeys.filter { keys[$0] != originalKeys[$0] }
        if !changed.isEmpty {
            // A partial Keychain write must not inherit consent from an older key.
            let previouslyAuthorized = defaults.stringArray(forKey: "webSearch.keyedProviders")
                ?? (defaults.bool(forKey: "webSearch.allowPaidRequests") ? ["tavily"] : [])
            defaults.set(Set(previouslyAuthorized).subtracting(changed).sorted(), forKey: "webSearch.keyedProviders")
        }
        for id in changed {
            try WebSearchKeychain.save(keys[id] ?? "", account: id)
        }
        defaults.set(enabled, forKey: "webSearch.enabled")
        defaults.set(mode.rawValue, forKey: "webSearch.mode")
        defaults.set(manualProvider, forKey: "webSearch.manualProvider")
        defaults.set(Array(enabledProviders).sorted(), forKey: "webSearch.providers")
        defaults.set(Self.providers, forKey: "webSearch.knownProviders")
        defaults.set(timeout, forKey: "webSearch.timeout")
        defaults.set(Array(keyedProviders).sorted(), forKey: "webSearch.keyedProviders")
        defaults.set(jinaReaderEnabled, forKey: "webSearch.jinaReaderEnabled")
    }

    func settings() -> WebSearchSettings {
        let unread = keyedProviders.intersection(keyReadErrors.keys)
        return WebSearchSettings(enabled: enabled, mode: mode, manualProvider: manualProvider,
                          enabledProviders: enabledProviders.subtracting(unread), timeout: timeout, apiKeys: keys,
                          allowPaidRequests: allowPaidRequests, keyedProviders: keyedProviders,
                          jinaReaderEnabled: jinaReaderEnabled)
    }
}

/// Keep provider cooldown state across chat turns until the settings change.
final class WebSearchServiceCache {
    private var service: WebSearchService?
    private var loaded = false

    func resolve(load: () -> WebSearchDraft = { WebSearchDraft.load() },
                 makeService: (WebSearchSettings) -> WebSearchService = { WebSearchService(settings: $0) })
        -> (service: WebSearchService?, notice: String?) {
        guard !loaded else { return (service, nil) }
        let draft = load()
        let settings = draft.settings()
        let unread = draft.enabledProviders.intersection(draft.keyedProviders).intersection(draft.keyReadErrors.keys)
        let names = unread.sorted().map { WebSearchDraft.names[$0] ?? $0 }.joined(separator: ", ")
        let notice = settings.enabled && !unread.isEmpty
            ? "Не удалось прочитать ключи из Keychain для \(names). Для этого запроса доступны остальные сервисы."
            : nil
        service = settings.enabled ? makeService(settings) : nil
        loaded = notice == nil
        return (service, notice)
    }

    func reset() {
        service = nil
        loaded = false
    }
}

struct WebSearchSettingsPane: View {
    @ObservedObject var model: AppModel
    @State private var draft = WebSearchDraft()
    @State private var saved: WebSearchDraft?
    @State private var testing: String?
    @State private var testResults: [String: String] = [:]
    @State private var editingKey: String?

    var body: some View {
        Group {
            Section {
                SettingToggle(title: "Искать в интернете",
                              detail: "Включённые сервисы получают поисковые запросы и адреса страниц.", isOn: $draft.enabled)
                if draft.enabled {
                    Picker("Какой сервис использовать", selection: $draft.mode) {
                        Text("Автоматически").tag(WebSearchMode.auto)
                        Text("Случайный").tag(WebSearchMode.random)
                        Text("Выбрать самому").tag(WebSearchMode.manual)
                    }
                    if draft.mode == .manual {
                        Picker("Основной сервис", selection: $draft.manualProvider) {
                            ForEach(WebSearchDraft.providers, id: \.self) { Text(name($0)).tag($0) }
                        }
                    }
                }
            }
            if draft.enabled {
                Section("Сервисы") { ForEach(WebSearchDraft.providers, id: \.self, content: service) }
                Section("Чтение страниц") {
                    SettingToggle(title: "Jina Reader", detail: "Запасной способ открыть найденную страницу.", isOn: $draft.jinaReaderEnabled)
                    Stepper("Ждать ответа: \(Int(draft.timeout)) с", value: $draft.timeout, in: 5...60, step: 5)
                }
            }
        }
        .onAppear {
            guard saved == nil else { return }
            draft = WebSearchDraft.load()
            saved = draft
        }
        .task(id: draft) {
            // Wait for a pause so that a key is not written on every keystroke.
            do { try await Task.sleep(nanoseconds: 600_000_000) } catch { return }
            saveIfNeeded()
        }
        .onDisappear(perform: saveIfNeeded)
    }

    private func saveIfNeeded() {
        guard let saved, saved != draft else { return }
        model.saveSearchSettings(draft)
        draft.markSaved()
        self.saved = draft
    }

    private func service(_ id: String) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name(id))
                if let note = testResults[id] ?? draft.keyReadErrors[id] ?? providerDetail(id) {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if WebSearchDraft.providersWithKeys.contains(id) {
                Button((draft.keys[id] ?? "").isEmpty ? "Добавить ключ" : "Ключ") { editingKey = id }
                    .popover(isPresented: Binding(get: { editingKey == id }, set: { if !$0 { editingKey = nil } })) { keyEditor(id) }
            }
            Button(testing == id ? "Проверяю…" : "Проверить") { test(id) }
                .disabled(testing != nil || (draft.keyedProviders.contains(id) && draft.keyReadErrors[id] != nil))
            Toggle(name(id), isOn: Binding(
                get: { draft.enabledProviders.contains(id) },
                set: { if $0 { draft.enabledProviders.insert(id) } else { draft.enabledProviders.remove(id) } }))
                .labelsHidden().toggleStyle(.switch)
        }
        .controlSize(.small)
    }

    private func keyEditor(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ключ \(name(id))").font(.headline)
            SecureField("API-ключ", text: Binding(
                get: { draft.keys[id] ?? "" }, set: {
                    // A new key needs its own consent to spend money.
                    if draft.keys[id] != $0 { draft.keyedProviders.remove(id) }
                    draft.keys[id] = $0
                    draft.keyReadErrors.removeValue(forKey: id)
                    testResults[id] = nil
                }))
                .textFieldStyle(.roundedBorder)
            Toggle("Использовать этот ключ", isOn: Binding(
                get: { draft.keyedProviders.contains(id) },
                set: { if $0 { draft.keyedProviders.insert(id) } else { draft.keyedProviders.remove(id) } }))
                .disabled(!draft.keyedProviders.contains(id) && (draft.keys[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text("Запросы с ключом могут быть платными. Ключ хранится в Keychain.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func name(_ id: String) -> String {
        WebSearchDraft.names[id] ?? id
    }

    private func providerDetail(_ id: String) -> String? {
        switch id {
        case "tinyfish": return "Требует личный ключ. Доступен бесплатный тариф."
        case "firecrawl": return "Доступ без ключа зависит от сети. Сервис ограничивает VPN и прокси."
        case "github": return "Ищет только репозитории. В автоматическом режиме нужен фильтр github.com."
        case "wikipedia": return "Ищет только статьи Wikipedia. В автоматическом режиме нужен фильтр wikipedia.org."
        case "europepmc": return "Ищет научные публикации по биомедицине. В автоматическом режиме нужен фильтр europepmc.org."
        case "openalex": return "Ищет научные публикации. Бесплатный ключ повышает лимиты. Автоматический режим использует фильтр openalex.org."
        default: return nil
        }
    }

    private func test(_ id: String) {
        var settings = draft.settings()
        settings.enabled = true
        settings.mode = .manual
        settings.manualProvider = id
        settings.enabledProviders = [id]
        testing = id
        testResults[id] = nil
        Task {
            do {
                let query = ["europepmc", "openalex"].contains(id) ? "protein structure prediction" : "OpenAI"
                let response = try await WebSearchService(settings: settings).search(query: query, maxResults: 1)
                testResults[id] = "Работает"
            } catch {
                testResults[id] = error.localizedDescription
            }
            testing = nil
        }
    }
}
