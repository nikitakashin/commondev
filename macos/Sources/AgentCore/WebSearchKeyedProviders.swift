import Foundation

/// TinySearch uses the end user's key. The documented free plan has fixed request limits.
struct TinyFishSearchProvider: WebSearchProvider {
    let id = "tinyfish"
    let requiresKey = true
    let supportsFreshness = true
    let supportsDomainFilters = true

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        guard let key, !key.isEmpty else { throw WebSearchError.noProviders }
        var components = URLComponents(string: "https://api.search.tinyfish.ai/")!
        var parameters = [URLQueryItem(name: "query", value: query.query)]
        if !query.includeDomains.isEmpty {
            parameters.append(URLQueryItem(name: "include_domains", value: query.includeDomains.joined(separator: ",")))
        }
        if !query.excludeDomains.isEmpty {
            parameters.append(URLQueryItem(name: "exclude_domains", value: query.excludeDomains.joined(separator: ",")))
        }
        if let freshness = query.freshness {
            let window = ["day": 1440, "week": 10_080, "month": 43_200, "year": 525_600]
            guard let minutes = window[freshness] else { throw WebSearchError.unsupportedFreshness }
            parameters.append(URLQueryItem(name: "recency_minutes", value: String(minutes)))
        }
        components.queryItems = parameters
        guard let url = components.url else { throw WebSearchError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        return try parseResults(await requestData(request), maxResults: query.maxResults)
    }

    func parseResults(_ data: Data, maxResults: Int) throws -> [WebSearchResult] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        return response.results.prefix(maxResults).map { item in
            WebSearchResult(title: String(item.title.prefix(500)), url: item.url,
                            snippet: item.snippet.map { String($0.prefix(1500)) },
                            publishedDate: item.date.map { String($0.prefix(100)) }, provider: id)
        }
    }

    private struct Response: Decodable {
        let results: [Item]
    }

    private struct Item: Decodable {
        let title: String
        let url: String
        let snippet: String?
        let date: String?
    }
}
