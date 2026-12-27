import Foundation

/// US dollars per million tokens.
public struct ModelPrice: Codable, Equatable, Sendable {
    public let input: Double
    public let output: Double
    public let cacheRead: Double?
    public let cacheWrite: Double?

    public init(input: Double, output: Double, cacheRead: Double? = nil, cacheWrite: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// OpenRouter's format: dollars per token, usually as strings.
    init?(serverPricing json: [String: Any]?) {
        guard let json, (json["currency"] as? String ?? "USD") == "USD" else { return nil }
        let scale = json["unit"] as? String == "per_million_tokens" ? 1.0 : 1_000_000
        func value(_ key: String) -> Double? {
            let raw = (json[key] as? String).flatMap(Double.init) ?? json[key] as? Double
            return raw.flatMap { $0.isFinite && $0 >= 0 ? $0 * scale : nil }
        }
        guard let input = value("prompt"), let output = value("completion") else { return nil }
        self.init(input: input, output: output, cacheRead: value("input_cache_read"), cacheWrite: value("input_cache_write"))
    }

    /// models.dev format: dollars per million tokens.
    init?(catalogCost json: [String: Any]?) {
        guard let json, let input = json["input"] as? Double, let output = json["output"] as? Double,
              input >= 0, output >= 0 else { return nil }
        self.init(input: input, output: output, cacheRead: json["cache_read"] as? Double, cacheWrite: json["cache_write"] as? Double)
    }

    public var isFree: Bool { input == 0 && output == 0 }

    /// Cached and newly cached tokens are part of `prompt`.
    public func cost(prompt: Int, completion: Int, cached: Int, cacheWrite written: Int) -> Double {
        let plain = max(0, prompt - cached - written)
        return (Double(plain) * input + Double(cached) * (cacheRead ?? input)
            + Double(written) * (cacheWrite ?? input) + Double(completion) * output) / 1_000_000
    }
}

/// A model as described by an OpenAI-compatible `/models` response.
public struct CatalogModel: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let contextLength: Int?
    /// Effort values published by the API, weakest first. Empty when the API does not list them:
    /// a bare `reasoning_effort` in `supported_parameters` does not say which values are valid.
    public let efforts: [String]
    public let defaultEffort: String?
    public let price: ModelPrice?
    /// Set when the server accepts less input than `contextLength`.
    public let inputLimit: Int?
    let available: Bool
    let parameters: [String]?

    public init(id: String, name: String, contextLength: Int? = nil, efforts: [String] = [],
                defaultEffort: String? = nil, price: ModelPrice? = nil, inputLimit: Int? = nil, available: Bool = true, parameters: [String]? = nil) {
        self.id = id
        self.name = name
        self.contextLength = contextLength
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.price = price
        self.inputLimit = inputLimit
        self.available = available
        self.parameters = parameters
    }

    private static let knownOrder = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func orderedEfforts(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        let values = raw.filter { !$0.isEmpty && seen.insert($0).inserted }
        return knownOrder.filter(values.contains) + values.filter { !knownOrder.contains($0) }
    }

    static func sorted(_ models: [CatalogModel]) -> [CatalogModel] {
        models.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        let reasoning = json["reasoning"] as? [String: Any]
        // OpenRouter: reasoning.supported_efforts. Codex catalogs: supported_reasoning_levels.
        let raw = reasoning?["supported_efforts"] as? [Any] ?? json["supported_reasoning_levels"] as? [Any] ?? []
        let values = raw.compactMap { ($0 as? String) ?? ($0 as? [String: Any])?["effort"] as? String }
        let name = (json["name"] as? String) ?? (json["display_name"] as? String) ?? (json["title"] as? String) ?? id
        self.init(id: id, name: name.isEmpty ? id : name,
                  contextLength: (json["context_length"] as? Int ?? json["context_window"] as? Int).flatMap { $0 > 0 ? $0 : nil },
                  efforts: Self.orderedEfforts(values),
                  defaultEffort: (reasoning?["default_effort"] ?? json["default_reasoning_level"]) as? String,
                  price: ModelPrice(serverPricing: json["pricing"] as? [String: Any]),
                  available: json["available"] as? Bool ?? true,
                  parameters: json["supported_parameters"] as? [String])
    }

    static func parse(_ data: Data) throws -> [CatalogModel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = (root["data"] ?? root["models"]) as? [Any] else { throw CatalogError.unreadable }
        var seen = Set<String>()
        return sorted(items.compactMap { ($0 as? [String: Any]).flatMap(CatalogModel.init(json:)) }
            .filter { seen.insert($0.id).inserted })
    }

    /// The embedded gateway always lists parameters, so models that cannot call tools are left out.
    static func ready(from data: Data) throws -> [CatalogModel] {
        try parse(data).filter { $0.available && $0.parameters?.contains("tools") == true }
    }

    /// Other servers often omit parameters. Only a model that says it lacks tools is left out.
    static func usable(from data: Data) throws -> [CatalogModel] {
        try parse(data).filter { $0.available && $0.parameters?.contains("tools") != false }
    }

    /// `https://host/v1/chat/completions` → `https://host/v1/models`
    public static func modelsURL(forChatEndpoint endpoint: String) -> URL? {
        guard let url = URL(string: endpoint), url.host != nil,
              url.path.hasSuffix("/chat/completions") else { return nil }
        return url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models")
    }

    public static func load(chatEndpoint: String, apiKey: String?, session: URLSession = .shared) async throws -> [CatalogModel] {
        guard let url = modelsURL(forChatEndpoint: chatEndpoint) else { throw CatalogError.http(404) }
        return try usable(from: await fetch(url, apiKey: apiKey, session: session))
    }

    /// Some servers list models without checking the key, so a successful `load` does not prove that the key works.
    public static func listIsPublic(chatEndpoint: String, session: URLSession = .shared) async -> Bool {
        guard let url = modelsURL(forChatEndpoint: chatEndpoint) else { return false }
        return (try? await fetch(url, apiKey: nil, session: session)) != nil
    }

    static func fetch(_ url: URL, apiKey: String?, session: URLSession, timeout: TimeInterval = 10) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError where error.code != .cancelled { throw CatalogError.unreachable }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CatalogError.http(status) }
        return data
    }
}

public enum CatalogError: LocalizedError, Equatable {
    case http(Int)
    case unreadable
    case unreachable

    public var errorDescription: String? {
        switch self {
        case .http(401), .http(403): return "Сервер не принял API-ключ. Проверьте его в настройках провайдера."
        case .http(404): return "Сервер не отдаёт список моделей. Укажите модель вручную в настройках провайдера."
        case .http(let status): return "Сервер ответил ошибкой \(status)."
        case .unreachable: return "Не удалось подключиться к серверу. Проверьте адрес и сеть."
        case .unreadable: return "Сервер прислал список моделей в незнакомом формате."
        }
    }
}
