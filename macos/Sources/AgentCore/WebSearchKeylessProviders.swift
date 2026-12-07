import Foundation

/// The verified search servers accept stateless calls over Streamable HTTP and
/// return either a JSON response or SSE containing a JSON-RPC response.
func callSearchMCP(endpoint: URL, tool: String, arguments: [String: Any],
                   timeout: TimeInterval, headers: [String: String] = [:]) async throws -> [String: Any] {
    var request = URLRequest(url: endpoint, timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    request.setValue("Commondev/0.1", forHTTPHeaderField: "User-Agent")
    for (name, value) in headers {
        request.setValue(value, forHTTPHeaderField: name)
    }
    request.httpBody = try JSONSerialization.data(withJSONObject: [
        "jsonrpc": "2.0", "id": 1, "method": "tools/call",
        "params": ["name": tool, "arguments": arguments]
    ])
    return try searchMCPResult(await requestData(request))
}

func searchMCPResult(_ data: Data) throws -> [String: Any] {
    if let envelope = try? object(data) {
        return try response(envelope)
    }
    let body = String(decoding: data, as: UTF8.self)
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    for event in body.components(separatedBy: "\n\n") {
        let payload = event.components(separatedBy: "\n").compactMap { line -> String? in
            guard line.hasPrefix("data:") else { return nil }
            let value = line.dropFirst(5)
            return String(value.first == " " ? value.dropFirst() : value)
        }.joined(separator: "\n")
        guard let envelope = try? object(Data(payload.utf8)), envelope["id"] as? Int == 1 else { continue }
        return try response(envelope)
    }
    throw WebSearchError.invalidResponse
}

private func response(_ envelope: [String: Any]) throws -> [String: Any] {
    guard envelope["id"] as? Int == 1,
          envelope["error"] == nil,
          let result = envelope["result"] as? [String: Any],
          result["isError"] as? Bool != true else {
        throw WebSearchError.invalidResponse
    }
    return result
}

private func searchMCPPayload(_ result: [String: Any], field: String) throws -> [String: Any] {
    if let structured = result["structuredContent"] as? [String: Any], structured[field] != nil {
        return structured
    }
    let content = result["content"] as? [[String: Any]] ?? []
    for item in content where item["type"] as? String == "text" {
        guard let text = item["text"] as? String,
              let payload = try? object(Data(text.utf8)), payload[field] != nil else { continue }
        return payload
    }
    throw WebSearchError.invalidResponse
}

func searchExaAdvanced(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
    var arguments: [String: Any] = [
        "query": query.query, "numResults": query.maxResults,
        "enableHighlights": true, "highlightsMaxCharacters": 1500
    ]
    if !query.includeDomains.isEmpty { arguments["includeDomains"] = query.includeDomains }
    if !query.excludeDomains.isEmpty { arguments["excludeDomains"] = query.excludeDomains }
    var dates: ClosedRange<Date>?
    if let freshness = query.freshness {
        let window: (Calendar.Component, Int)
        switch freshness {
        case "day": window = (.day, -1)
        case "week": window = (.day, -7)
        case "month": window = (.month, -1)
        case "year": window = (.year, -1)
        default: throw WebSearchError.unsupportedFreshness
        }
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let start = calendar.date(byAdding: window.0, value: window.1, to: now) else {
            throw WebSearchError.unsupportedFreshness
        }
        let formatter = ISO8601DateFormatter()
        arguments["startPublishedDate"] = formatter.string(from: start)
        arguments["endPublishedDate"] = formatter.string(from: now)
        dates = start...now
    }
    let headers = key.flatMap { $0.isEmpty ? nil : ["x-api-key": $0] } ?? [:]
    let result = try await callSearchMCP(
        endpoint: URL(string: "https://mcp.exa.ai/mcp?tools=web_search_advanced_exa")!,
        tool: "web_search_advanced_exa", arguments: arguments, timeout: timeout, headers: headers
    )
    return try parseExaAdvanced(result, dates: dates)
}

func parseExaAdvanced(_ result: [String: Any], dates: ClosedRange<Date>? = nil) throws -> [WebSearchResult] {
    let payload = try searchMCPPayload(result, field: "results")
    guard let rows = payload["results"] as? [[String: Any]] else { throw WebSearchError.invalidResponse }
    let dateTime = ISO8601DateFormatter()
    let fractionalDateTime = ISO8601DateFormatter()
    fractionalDateTime.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let dateOnly = ISO8601DateFormatter()
    dateOnly.formatOptions = [.withFullDate]
    return rows.compactMap { item in
        guard let url = item["url"] as? String, let title = item["title"] as? String else { return nil }
        let publishedDate = item["publishedDate"] as? String
        if let dates {
            guard let publishedDate else { return nil }
            let timestamp = publishedDate.count == 10 ? dateOnly.date(from: publishedDate) :
                fractionalDateTime.date(from: publishedDate) ?? dateTime.date(from: publishedDate)
            guard let timestamp, dates.contains(timestamp) else { return nil }
        }
        let excerpts = item["highlights"] as? [String] ?? []
        let content = String(excerpts.joined(separator: "\n\n").prefix(4000))
        return WebSearchResult(title: String(title.prefix(500)), url: url,
                               snippet: excerpts.first.map { String($0.prefix(1000)) },
                               content: content.isEmpty ? nil : content,
                               publishedDate: publishedDate, provider: "exa")
    }
}

struct YouSearchProvider: WebSearchProvider {
    let id = "you"
    let requiresKey = false
    // The free server documents that explicit time terms can override a narrower
    // freshness setting, so it is not eligible for strict date constraints.
    let supportsFreshness = false
    let supportsDomainFilters = false

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var phrase = query.query
        if query.includeDomains.count == 1, let domain = query.includeDomains.first {
            phrase += " site:" + domain
        }
        var arguments: [String: Any] = ["query": phrase, "count": query.maxResults, "extraction": "none"]
        if query.includeDomains.isEmpty, !phrase.localizedCaseInsensitiveContains("site:"), !query.excludeDomains.isEmpty {
            arguments["exclude_domains"] = query.excludeDomains
        }
        let result = try await callSearchMCP(endpoint: URL(string: "https://api.you.com/mcp/free")!,
                                             tool: "you-search", arguments: arguments, timeout: timeout)
        return try parse(result)
    }

    func parse(_ result: [String: Any]) throws -> [WebSearchResult] {
        let payload = try searchMCPPayload(result, field: "results")
        guard let groups = payload["results"] as? [String: Any] else {
            throw WebSearchError.invalidResponse
        }
        let rows = ["web", "news"].flatMap { groups[$0] as? [[String: Any]] ?? [] }
        return rows.compactMap { item in
            guard let url = item["url"] as? String, let title = item["title"] as? String else { return nil }
            return WebSearchResult(title: String(title.prefix(500)), url: url,
                                   snippet: (item["description"] as? String).map { String($0.prefix(1000)) },
                                   publishedDate: item["page_age"] as? String ?? item["published_date"] as? String,
                                   provider: id)
        }
    }
}

struct ParallelSearchProvider: WebSearchProvider {
    let id = "parallel"
    let requiresKey = false
    let supportsFreshness = false
    let supportsDomainFilters = false

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        let headers = key.flatMap { $0.isEmpty ? nil : ["Authorization": "Bearer " + $0] } ?? [:]
        let result = try await callSearchMCP(endpoint: URL(string: "https://mcp.parallel.ai/mcp")!,
                                             tool: "web_search",
                                             arguments: ["objective": query.query, "search_queries": [query.query]],
                                             timeout: timeout, headers: headers)
        return try parse(result)
    }

    func parse(_ result: [String: Any]) throws -> [WebSearchResult] {
        let payload = try searchMCPPayload(result, field: "results")
        guard let rows = payload["results"] as? [[String: Any]] else { throw WebSearchError.invalidResponse }
        return rows.compactMap { item in
            guard let url = item["url"] as? String, let title = item["title"] as? String else { return nil }
            let excerpts = item["excerpts"] as? [String] ?? []
            let description = String(excerpts.joined(separator: "\n\n").prefix(4000))
            return WebSearchResult(title: String(title.prefix(500)), url: url,
                                   snippet: excerpts.first.map { String($0.prefix(1000)) },
                                   content: description.isEmpty ? nil : description,
                                   publishedDate: item["publish_date"] as? String, provider: id)
        }
    }
}

struct FirecrawlSearchProvider: WebSearchProvider {
    let id = "firecrawl"
    let requiresKey = false
    let supportsFreshness = true
    let supportsDomainFilters = true

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var request = URLRequest(url: URL(string: "https://api.firecrawl.dev/v2/search")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Commondev/0.1", forHTTPHeaderField: "User-Agent")
        if let key, !key.isEmpty {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = ["query": query.query, "limit": query.maxResults]
        // Firecrawl accepts either filter, but not both. The service applies
        // exclusions to returned URLs even when only inclusions are sent.
        if !query.includeDomains.isEmpty {
            body["includeDomains"] = query.includeDomains
        } else if !query.excludeDomains.isEmpty {
            body["excludeDomains"] = query.excludeDomains
        }
        if let freshness = query.freshness, let unit = Self.units[freshness] { body["tbs"] = "qdr:" + unit }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try parse(object(await requestData(request)))
    }

    private static let units = ["day": "d", "week": "w", "month": "m", "year": "y"]

    func parse(_ payload: [String: Any]) throws -> [WebSearchResult] {
        guard payload["success"] as? Bool == true,
              let data = payload["data"] as? [String: Any],
              let results = data["web"] as? [[String: Any]] else { throw WebSearchError.invalidResponse }
        return results.compactMap { item in
            guard let url = item["url"] as? String, let title = item["title"] as? String else { return nil }
            return WebSearchResult(title: String(title.prefix(500)), url: url,
                                   snippet: (item["description"] as? String).map { String($0.prefix(1500)) },
                                   provider: id)
        }
    }
}
