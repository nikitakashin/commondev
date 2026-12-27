import Foundation
import Gateway

/// A user-configured OpenAI-compatible server. The API key is stored separately.
struct ModelProvider: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Full chat completions URL.
    var endpoint: String
    /// The model last used with this provider.
    var modelName = ""
    /// The models.dev entry this provider was added from.
    var catalogID: String?
    var modelInfo: ModelInfo?

    var keyAccount: String { "provider:\(id.uuidString)" }
    var host: String { URL(string: endpoint)?.host ?? endpoint }

    static func load(from defaults: UserDefaults) -> [ModelProvider]? {
        defaults.data(forKey: "modelProviders").flatMap { try? JSONDecoder().decode([ModelProvider].self, from: $0) }
    }

    static func save(_ providers: [ModelProvider], to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(providers), forKey: "modelProviders")
    }

    /// Accepts a base URL, such as `https://host/v1`, or a full chat completions URL.
    static func chatEndpoint(from address: String) -> String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard var url = URLComponents(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return nil }
        if !url.path.hasSuffix("/chat/completions") {
            url.path = (url.path.isEmpty ? "/v1" : url.path) + "/chat/completions"
        }
        return url.string
    }

    static func address(from endpoint: String) -> String {
        let suffix = "/chat/completions"
        return endpoint.hasSuffix(suffix) ? String(endpoint.dropLast(suffix.count)) : endpoint
    }
}

/// Edits stay here until the user saves them.
struct ProviderDraft: Equatable {
    let id: UUID
    let isNew: Bool
    let catalogID: String?
    let needsKey: Bool
    var name: String
    var address: String {
        didSet {
            // Never carry a saved key over to a different server.
            guard address != oldValue, apiKey.isEmpty || apiKey == savedKey else { return }
            apiKey = KeychainStore.account(for: address) == savedOrigin ? savedKey : ""
        }
    }
    var apiKey: String
    var modelName: String
    private let savedName: String
    private var savedModelName: String
    private let savedAddress: String
    private let savedEndpoint: String?
    private let savedOrigin: String?
    private let savedKey: String

    /// Without a catalog entry the user fills in the address.
    init(adding entry: CatalogProvider? = nil, name: String? = nil) {
        id = UUID()
        isNew = true
        catalogID = entry?.id
        needsKey = entry.map { !$0.isLocal } ?? false
        self.name = name ?? entry?.name ?? ""
        address = entry?.address ?? ""
        apiKey = ""
        modelName = ""
        savedName = self.name
        savedModelName = ""
        savedAddress = address
        savedEndpoint = entry?.endpoint
        savedOrigin = nil
        savedKey = ""
    }

    init(_ provider: ModelProvider, apiKey: String) {
        id = provider.id
        isNew = false
        catalogID = provider.catalogID
        needsKey = false
        name = provider.name
        address = ModelProvider.address(from: provider.endpoint)
        self.apiKey = apiKey
        modelName = provider.modelName
        savedName = provider.name
        savedModelName = provider.modelName
        savedAddress = address
        savedEndpoint = provider.endpoint
        savedOrigin = KeychainStore.account(for: provider.endpoint)
        savedKey = apiKey
    }

    var hasChanges: Bool {
        if isNew { return address != savedAddress || !apiKey.isEmpty }
        return name != savedName || address != savedAddress || apiKey != savedKey || modelName != savedModelName
    }

    /// The chat can pick another model while this draft is open. An untouched field follows it.
    mutating func follow(_ provider: ModelProvider) {
        guard provider.id == id, modelName == savedModelName else { return }
        modelName = provider.modelName
        savedModelName = provider.modelName
    }

    /// An address the user did not touch is kept as is, including nonstandard paths.
    var endpoint: String? {
        address == savedAddress ? savedEndpoint : ModelProvider.chatEndpoint(from: address)
    }

    var canSave: Bool {
        endpoint != nil && (isNew ? !needsKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : hasChanges)
    }

    var provider: ModelProvider? {
        guard let endpoint else { return nil }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelProvider(id: id, name: title.isEmpty ? URL(string: endpoint)?.host ?? endpoint : title, endpoint: endpoint,
                             modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
                             catalogID: address == savedAddress ? catalogID : nil)
    }
}

@MainActor
extension AppModel {
    var activeProvider: ModelProvider? { useFreeModel ? nil : providers.first { $0.id == activeProviderID } }

    /// `nil` selects the bundled gateway.
    func selectProvider(_ id: UUID?, defaults: UserDefaults = .standard, readKey: (String) -> String = KeychainStore.read) {
        guard let id else {
            selectModel(useFree: true, defaults: defaults)
            return
        }
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        activate(provider, apiKey: readKey(provider.keyAccount), defaults: defaults)
    }

    @discardableResult
    func saveProvider(_ draft: ProviderDraft, defaults: UserDefaults = .standard,
                      saveKey: (String, String) throws -> Void = KeychainStore.save) throws -> ModelProvider {
        guard var provider = draft.provider else { throw ProviderError.invalidAddress }
        if let old = providers.first(where: { $0.id == provider.id }), old.endpoint == provider.endpoint { provider.modelInfo = old.modelInfo }
        let key = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        try saveKey(key, provider.keyAccount)
        if let index = providers.firstIndex(where: { $0.id == provider.id }) { providers[index] = provider }
        else { providers.append(provider) }
        ModelProvider.save(providers, to: defaults)
        if draft.isNew || activeProvider?.id == provider.id { activate(provider, apiKey: key, defaults: defaults) }
        return provider
    }

    func deleteProvider(_ id: UUID, defaults: UserDefaults = .standard,
                        saveKey: (String, String) throws -> Void = KeychainStore.save) throws {
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        try saveKey("", provider.keyAccount)
        // The copy left by an earlier version, unless another provider still points at that server.
        if let origin = KeychainStore.account(for: provider.endpoint),
           !providers.contains(where: { $0.id != id && KeychainStore.account(for: $0.endpoint) == origin }) {
            try saveKey("", origin)
        }
        providers.removeAll { $0.id == id }
        ModelProvider.save(providers, to: defaults)
        guard activeProviderID == id else { return }
        selectModel(useFree: true, defaults: defaults)
        activeProviderID = nil
        endpoint = ""
        modelName = ""
        apiKey = ""
        for key in ["activeProvider", "endpoint", "model"] { defaults.removeObject(forKey: key) }
    }

    private func activate(_ provider: ModelProvider, apiKey key: String, defaults: UserDefaults) {
        activeProviderID = provider.id
        endpoint = provider.endpoint
        modelName = provider.modelName
        apiKey = key
        useFreeModel = false
        customCatalog = ModelCatalogState()
        defaults.set(provider.id.uuidString, forKey: "activeProvider")
        defaults.set(provider.endpoint, forKey: "endpoint")
        defaults.set(provider.modelName, forKey: "model")
        defaults.set(false, forKey: "useFreeModel")
    }

    /// Earlier versions kept a single endpoint, with its key filed under the server's origin.
    func loadProviders(defaults: UserDefaults = .standard, readKey: (String) -> String = KeychainStore.read,
                       saveKey: (String, String) throws -> Void = KeychainStore.save) {
        if let saved = ModelProvider.load(from: defaults) {
            providers = saved
            activeProviderID = defaults.string(forKey: "activeProvider").flatMap(UUID.init(uuidString:))
            apiKey = providers.first { $0.id == activeProviderID }.map { readKey($0.keyAccount) } ?? ""
            return
        }
        guard let origin = KeychainStore.account(for: endpoint) else { return }
        let provider = ModelProvider(name: URL(string: endpoint)?.host ?? endpoint, endpoint: endpoint, modelName: modelName)
        apiKey = readKey(origin)
        if !apiKey.isEmpty {
            do { try saveKey(apiKey, provider.keyAccount) }
            catch { return } // Keep the old settings and try again on the next launch.
        }
        providers = [provider]
        activeProviderID = provider.id
        ModelProvider.save(providers, to: defaults)
        defaults.set(provider.id.uuidString, forKey: "activeProvider")
    }
}

enum ProviderError: LocalizedError {
    case invalidAddress
    var errorDescription: String? { "Укажите адрес полностью, например https://openrouter.ai/api/v1" }
}
