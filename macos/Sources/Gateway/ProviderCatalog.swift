import Foundation

/// A provider from the public models.dev catalog that accepts OpenAI-compatible chat requests.
public struct CatalogProvider: Codable, Identifiable, Equatable, Sendable {
    public struct Model: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let contextLength: Int?
        let efforts: [String]
        /// False for models without tool calls and for those served over another protocol.
        let usable: Bool
        let deprecated: Bool
        let price: ModelPrice?
        let inputLimit: Int?
    }

    public let id: String
    public let name: String
    /// Base URL, such as `https://host/v1`.
    public let address: String
    /// The provider's documentation page.
    public let doc: URL?
    public let models: [Model]

    public init(id: String, name: String, address: String, doc: URL? = nil, models: [Model] = []) {
        self.id = id
        self.name = name
        self.address = address
        self.doc = doc
        self.models = models
    }

    public var endpoint: String { address + "/chat/completions" }
    public var host: String { URL(string: address)?.host ?? address }
    /// A server on this Mac needs no key, and only it knows which models are installed.
    public var isLocal: Bool { ["localhost", "127.0.0.1"].contains(host) }

    /// The server's list decides which models exist. The catalog fills in what the server leaves out.
    public func merge(_ server: [CatalogModel]) -> [CatalogModel] {
        let known = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return CatalogModel.sorted(server.compactMap { item in
            let bare = item.id.hasPrefix("models/") ? String(item.id.dropFirst(7)) : item.id // Google
            guard let extra = known[item.id] ?? known[bare] else { return item }
            guard extra.usable else { return nil }
            return CatalogModel(id: item.id, name: item.name == item.id ? extra.name : item.name,
                                contextLength: item.contextLength ?? extra.contextLength,
                                efforts: item.efforts.isEmpty ? extra.efforts : item.efforts,
                                defaultEffort: item.defaultEffort, price: item.price ?? extra.price,
                                inputLimit: item.inputLimit ?? extra.inputLimit, available: item.available, parameters: item.parameters)
        })
    }

    public var modelCount: Int { isLocal ? 0 : models.lazy.filter { $0.usable && !$0.deprecated }.count }

    public func price(of model: String) -> ModelPrice? { models.first { $0.id == model }?.price }

    /// Used when the server does not publish its own list.
    public var fallbackModels: [CatalogModel] {
        guard !isLocal else { return [] }
        return CatalogModel.sorted(models.filter { $0.usable && !$0.deprecated }.map {
            CatalogModel(id: $0.id, name: $0.name, contextLength: $0.contextLength, efforts: $0.efforts, price: $0.price,
                         inputLimit: $0.inputLimit)
        })
    }
}

/// What every catalog entry for a model ID agrees on, whoever serves it.
public struct KnownModel: Equatable, Sendable {
    public let name: String
    /// `nil` when providers offer different sizes.
    public let contextLength: Int?
    /// The smallest one any provider names.
    public let inputLimit: Int?
}

public enum ProviderCatalog {
    /// Prices, efforts and tool support depend on the server, so only the name and the size are shared.
    public static func models(in providers: [CatalogProvider]) async -> [String: KnownModel] {
        var result: [String: KnownModel] = [:]
        for model in providers.lazy.flatMap(\.models) where model.name != model.id {
            guard let seen = result[model.id] else {
                result[model.id] = KnownModel(name: model.name, contextLength: model.contextLength, inputLimit: model.inputLimit)
                continue
            }
            let differs = seen.contextLength != nil && model.contextLength != nil && seen.contextLength != model.contextLength
            result[model.id] = KnownModel(name: seen.name, contextLength: differs ? nil : seen.contextLength,
                                          inputLimit: [seen.inputLimit, model.inputLimit].compactMap { $0 }.min())
        }
        return result
    }

    /// For a server outside the catalog that lists bare IDs.
    public static func describe(_ server: [CatalogModel], using known: [String: KnownModel]) -> [CatalogModel] {
        CatalogModel.sorted(server.map { item in
            guard let extra = known[item.id] else { return item }
            return CatalogModel(id: item.id, name: item.name == item.id ? extra.name : item.name,
                                contextLength: item.contextLength ?? extra.contextLength, efforts: item.efforts,
                                defaultEffort: item.defaultEffort, price: item.price, inputLimit: item.inputLimit ?? extra.inputLimit,
                                available: item.available, parameters: item.parameters)
        })
    }

    static let source = URL(string: "https://models.dev/api.json")!
    private static let maximumAge: TimeInterval = 24 * 60 * 60

    /// Providers the catalog lists with their own SDK and no usable address. They also accept OpenAI-compatible requests.
    private static let addresses = [
        "openai": "https://api.openai.com/v1", "openrouter": "https://openrouter.ai/api/v1",
        "google": "https://generativelanguage.googleapis.com/v1beta/openai", "groq": "https://api.groq.com/openai/v1",
        "mistral": "https://api.mistral.ai/v1", "xai": "https://api.x.ai/v1", "cerebras": "https://api.cerebras.ai/v1",
        "togetherai": "https://api.together.xyz/v1", "deepinfra": "https://api.deepinfra.com/v1/openai",
        "perplexity": "https://api.perplexity.ai", "venice": "https://api.venice.ai/api/v1",
        "cohere": "https://api.cohere.ai/compatibility/v1", "vercel": "https://ai-gateway.vercel.sh/v1"
    ]
    /// GitHub Copilot signs in through a browser, not with a key.
    private static let excluded: Set<String> = ["github-copilot"]
    private static let popular = ["openrouter", "openai", "google", "xai", "deepseek", "groq", "mistral", "nano-gpt", "ollama", "lmstudio"]
    private static let ollama = CatalogProvider(id: "ollama", name: "Ollama", address: "http://localhost:11434/v1",
                                                doc: URL(string: "https://docs.ollama.com"))

    /// Shown until the catalog has been downloaded once.
    public static let offline = ordered([
        ollama,
        CatalogProvider(id: "openrouter", name: "OpenRouter", address: addresses["openrouter"]!),
        CatalogProvider(id: "openai", name: "OpenAI", address: addresses["openai"]!),
        CatalogProvider(id: "google", name: "Google", address: addresses["google"]!),
        CatalogProvider(id: "groq", name: "Groq", address: addresses["groq"]!),
        CatalogProvider(id: "mistral", name: "Mistral", address: addresses["mistral"]!),
        CatalogProvider(id: "xai", name: "xAI", address: addresses["xai"]!),
        CatalogProvider(id: "deepseek", name: "DeepSeek", address: "https://api.deepseek.com"),
        CatalogProvider(id: "nano-gpt", name: "NanoGPT", address: "https://nano-gpt.com/api/v1"),
        CatalogProvider(id: "lmstudio", name: "LM Studio", address: "http://127.0.0.1:1234/v1")
    ])

    static func parse(_ data: Data) throws -> [CatalogProvider] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CatalogError.unreadable }
        let providers = root.compactMap { id, value in (value as? [String: Any]).flatMap { provider(id: id, json: $0) } }
        guard !providers.isEmpty else { throw CatalogError.unreadable }
        return ordered(providers.contains { $0.id == ollama.id } ? providers : providers + [ollama])
    }

    private static func provider(id: String, json: [String: Any]) -> CatalogProvider? {
        let compatible = json["npm"] as? String == "@ai-sdk/openai-compatible"
        guard !excluded.contains(id), var address = addresses[id] ?? (compatible ? json["api"] as? String : nil) else { return nil }
        while address.hasSuffix("/") { address.removeLast() }
        // Skips addresses with placeholders such as `${ACCOUNT_ID}`, which a key alone cannot fill in.
        guard !address.contains("$"), !address.contains("{"), let url = URL(string: address), url.host != nil else { return nil }
        let models = (json["models"] as? [String: Any] ?? [:]).values.compactMap { ($0 as? [String: Any]).flatMap(model(json:)) }
        let provider = CatalogProvider(id: id, name: json["name"] as? String ?? id, address: address,
                                       doc: (json["doc"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
                                       models: models.sorted { $0.id < $1.id })
        // A key must not travel over the network in the clear.
        return url.scheme == "https" || (url.scheme == "http" && provider.isLocal) ? provider : nil
    }

    private static func model(json: [String: Any]) -> CatalogProvider.Model? {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        let efforts = (json["reasoning_options"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "effort" }
            .flatMap { ($0["values"] as? [Any] ?? []).compactMap { $0 as? String } }
        let override = json["provider"] as? [String: Any]
        let otherProtocol = ["@ai-sdk/anthropic", "@ai-sdk/google"].contains(override?["npm"] as? String)
            || override?["shape"] as? String == "responses"
        let limit = json["limit"] as? [String: Any]
        let context = (limit?["context"] as? Int).flatMap { $0 > 0 ? $0 : nil }
        let input = (limit?["input"] as? Int).flatMap { $0 > 0 && $0 < context ?? .max ? $0 : nil }
        return CatalogProvider.Model(id: id, name: json["name"] as? String ?? id,
                                     contextLength: context,
                                     efforts: CatalogModel.orderedEfforts(efforts),
                                     usable: json["tool_call"] as? Bool != false && !otherProtocol,
                                     deprecated: json["status"] as? String == "deprecated",
                                     price: ModelPrice(catalogCost: json["cost"] as? [String: Any]),
                                     inputLimit: input)
    }

    private static func ordered(_ providers: [CatalogProvider]) -> [CatalogProvider] {
        let rank = Dictionary(uniqueKeysWithValues: popular.enumerated().map { ($1, $0) })
        return providers.sorted {
            let left = rank[$0.id] ?? popular.count, right = rank[$1.id] ?? popular.count
            return left == right ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : left < right
        }
    }

    public static func search(_ query: String, in providers: [CatalogProvider]) -> [CatalogProvider] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return providers }
        // "nano gpt", "nano-gpt" and "NanoGPT" are the same name to a person.
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let key = plain(query)
        let found = providers.filter {
            (!key.isEmpty && (plain($0.name).contains(key) || plain($0.id).contains(key))) || $0.host.localizedCaseInsensitiveContains(query)
        }
        return found.filter { plain($0.name).hasPrefix(key) } + found.filter { !plain($0.name).hasPrefix(key) }
    }

    /// The copy saved by `refresh`, and whether it is due for an update.
    public static func cached(at file: URL) async -> (providers: [CatalogProvider], stale: Bool)? {
        guard let data = try? Data(contentsOf: file),
              let providers = try? JSONDecoder().decode([CatalogProvider].self, from: data), !providers.isEmpty else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
        let age = modified.map { Date().timeIntervalSince($0) } ?? .infinity
        // Copies saved by earlier versions lack input limits.
        let complete = providers.contains { $0.models.contains { $0.inputLimit != nil } }
        return (providers, !complete || age < 0 || age > maximumAge)
    }

    public static func refresh(savingTo file: URL, session: URLSession = .shared) async throws -> [CatalogProvider] {
        let providers = try parse(await CatalogModel.fetch(source, apiKey: nil, session: session, timeout: 30))
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(providers).write(to: file, options: .atomic)
        return providers
    }
}
