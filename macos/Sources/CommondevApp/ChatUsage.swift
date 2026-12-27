import AgentCore
import Foundation
import Gateway

/// Everything one chat has sent and received, including subagents, titles and suggestions.
struct ChatUsage: Codable, Equatable {
    var requests = 0
    /// Requests whose answer came without token statistics.
    var unreported = 0
    var promptTokens = 0
    var completionTokens = 0
    var cachedTokens = 0
    /// Input tokens of the requests where the server said how much came from its cache.
    var cacheReportedTokens = 0
    /// US dollars.
    var cost = 0.0
    /// Requests priced from the published rates, because the server did not send the charge.
    var estimated = 0
    /// Requests missing from `cost`: no charge from the server, and no price or token counts to compute it.
    var unpriced = 0
    /// The chat has older requests made before counting started.
    var startedLate: Bool?

    mutating func add(_ usage: TokenUsage?, price: ModelPrice?) {
        requests += 1
        guard let usage else {
            unreported += 1
            if price?.isFree != true { unpriced += 1 }
            return
        }
        promptTokens += usage.promptTokens
        completionTokens += usage.completionTokens
        if let cached = usage.cachedTokens {
            cachedTokens += cached
            cacheReportedTokens += usage.promptTokens
        }
        if let charged = usage.cost {
            cost += charged
        } else if let price {
            cost += price.cost(prompt: usage.promptTokens, completion: usage.completionTokens,
                               cached: usage.cachedTokens ?? 0, cacheWrite: usage.cacheWriteTokens ?? 0)
            estimated += 1
        } else {
            unpriced += 1
        }
    }

    /// `nil` when no server reported anything about its cache.
    var cacheShare: Double? {
        cacheReportedTokens > 0 ? Double(cachedTokens) / Double(cacheReportedTokens) : nil
    }

    /// `nil` when the price of every request is unknown.
    var costTitle: String? {
        guard requests > unpriced else { return nil }
        let amount = Self.dollars(cost)
        if unpriced > 0 { return "от " + amount }
        return estimated > 0 && cost > 0 ? "≈ " + amount : amount
    }

    /// What the total leaves out or guesses.
    var notes: [String] {
        var notes: [String] = []
        if estimated > 0 && cost > 0 { notes.append("Часть суммы посчитана по прайсу модели: сервер не прислал точное списание.") }
        if unpriced > 0 && unpriced < requests { notes.append("Не вошли в сумму запросы с неизвестной ценой: \(unpriced).") }
        if unreported > 0 { notes.append("Нет числа токенов для запросов: \(unreported).") }
        if startedLate == true { notes.append("Запросы до обновления приложения не учтены.") }
        return notes
    }

    static func dollars(_ value: Double) -> String {
        if value == 0 { return "$0" }
        if value < 0.0001 { return "< $0.0001" }
        return String(format: value < 0.01 ? "$%.4f" : value < 1 ? "$%.3f" : "$%.2f", value)
    }

    static func tokens(_ count: Int) -> String {
        switch count {
        case ..<1_000: return "\(count)"
        case ..<100_000: return String(format: "%.1fK", Double(count) / 1_000).replacingOccurrences(of: ".0K", with: "K")
        case ..<1_000_000: return "\(count / 1_000)K"
        default: return String(format: "%.2fM", Double(count) / 1_000_000)
        }
    }
}

/// What is known about the model a provider currently uses.
struct ModelInfo: Codable, Equatable {
    let id: String
    var title: String?
    var contextLength: Int?
    var inputLimit: Int?
    var price: ModelPrice?

    init(_ model: CatalogModel) {
        id = model.id
        title = model.name == model.id ? nil : model.name
        contextLength = model.contextLength
        inputLimit = model.inputLimit
        price = model.price
    }

    /// The server's list arrives before models.dev adds to it, and models.dev can be unreachable.
    func fillingGaps(from old: ModelInfo?) -> ModelInfo {
        guard let old, old.id == id else { return self }
        var info = self
        info.title = title ?? old.title
        info.contextLength = contextLength ?? old.contextLength
        info.inputLimit = inputLimit ?? old.inputLimit
        info.price = price ?? old.price
        return info
    }

    /// `vendor/some-model` → `some-model`, for a model nobody describes.
    static func shortName(_ id: String) -> String {
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return name.isEmpty ? id : name
    }
}

enum ContextLimit {
    static let choices = [400_000, 1_000_000]
    static let range = 10_000...10_000_000
    /// For a model whose window nobody states. Small enough for most models.
    static let unknown = 32_000

    /// The model's window without room for the answer, or less if the user or the server says so.
    static func tokens(window: Int?, input: Int?, chosen: Int?) -> Int {
        guard let window else { return chosen ?? unknown }
        let available = min(window - min(window / 5, 32_000), input ?? .max)
        return min(available, chosen ?? .max)
    }
}

/// The connection a request was sent through. The user can pick another one while it runs.
struct UsageSource {
    let free: Bool
    let provider: UUID?
    let model: String
}

@MainActor
extension AppModel {
    /// The name shown next to the message field.
    var modelTitle: String {
        if useFreeModel { return builtinModelTitle }
        guard hasCustomModel else { return "Выбрать модель" }
        return customModelTitle(modelName)
    }

    func customModelTitle(_ id: String) -> String {
        if let listed = customCatalog.models.first(where: { $0.id == id }), listed.name != id { return listed.name }
        if let info = activeProvider?.modelInfo, info.id == id, let title = info.title { return title }
        return knownModels[id]?.name ?? ModelInfo.shortName(id)
    }

    /// The model's own limit, when the server or models.dev gives one.
    var modelContextLength: Int? {
        if useFreeModel { return gatewayCatalog.models.first { $0.id == builtinModel }?.contextLength ?? builtinModelContext }
        if let listed = customCatalog.models.first(where: { $0.id == modelName })?.contextLength { return listed }
        if let info = activeProvider?.modelInfo, info.id == modelName, let length = info.contextLength { return length }
        return knownModels[modelName]?.contextLength
    }

    private var modelInputLimit: Int? {
        if useFreeModel { return nil }
        if let listed = customCatalog.models.first(where: { $0.id == modelName })?.inputLimit { return listed }
        if let info = activeProvider?.modelInfo, info.id == modelName, let limit = info.inputLimit { return limit }
        return knownModels[modelName]?.inputLimit
    }

    /// The size at which older messages get summarized.
    var contextTokens: Int {
        // Automatic selection can land on any model, so it stays at a size they all take.
        ContextLimit.tokens(window: modelContextLength, input: modelInputLimit,
                            chosen: useFreeModel && modelContextLength == nil ? min(contextLimit ?? .max, ContextLimit.unknown) : contextLimit)
    }

    func price(for source: UsageSource) -> ModelPrice? {
        if source.free { return ModelPrice(input: 0, output: 0) }
        guard let provider = providers.first(where: { $0.id == source.provider }) else { return nil }
        if let info = provider.modelInfo, info.id == source.model, let price = info.price { return price }
        if activeProviderID == provider.id,
           let price = customCatalog.models.first(where: { $0.id == source.model })?.price { return price }
        if ["ollama", "lmstudio"].contains(provider.catalogID) { return ModelPrice(input: 0, output: 0) }
        return knownProvider(for: provider)?.price(of: source.model)
    }
}
