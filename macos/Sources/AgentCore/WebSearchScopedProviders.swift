import Foundation

struct GitHubRepositorySearchProvider: WebSearchProvider {
    let id = "github"
    let requiresKey = false
    let supportsFreshness = false
    let supportsDomainFilters = true
    let isScoped = true

    func matchesScope(_ query: WebSearchQuery) -> Bool {
        query.includeDomains == ["github.com"] && !query.excludeDomains.contains("github.com")
    }

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var components = URLComponents(string: "https://api.github.com/search/repositories")!
        components.queryItems = [URLQueryItem(name: "q", value: query.query),
                                 URLQueryItem(name: "per_page", value: String(query.maxResults))]
        guard let url = components.url else { throw WebSearchError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(commondevSearchUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let data = try await requestData(request)
        return try JSONDecoder().decode(Response.self, from: data).items.map { repository in
            WebSearchResult(title: repository.fullName, url: repository.htmlURL,
                            snippet: repository.description.map { String($0.prefix(500)) }, provider: id)
        }
    }

    private struct Response: Decodable {
        let items: [Repository]
    }

    private struct Repository: Decodable {
        let fullName: String
        let htmlURL: String
        let description: String?

        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
            case htmlURL = "html_url"
            case description
        }
    }
}

struct WikipediaSearchProvider: WebSearchProvider {
    let id = "wikipedia"
    let requiresKey = false
    let supportsFreshness = false
    let supportsDomainFilters = true
    let isScoped = true

    func matchesScope(_ query: WebSearchQuery) -> Bool {
        !query.includeDomains.isEmpty && query.includeDomains.allSatisfy { domain in
            domain == "wikipedia.org" || supportedHosts.contains(domain)
        } && !query.excludeDomains.contains("wikipedia.org")
    }

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        let preferred = query.query.unicodeScalars.contains { (0x0400...0x052F).contains($0.value) }
            ? "ru.wikipedia.org" : "en.wikipedia.org"
        let allowedHosts = supportedHosts.filter { host in
            (query.includeDomains.isEmpty || query.includeDomains.contains("wikipedia.org") || query.includeDomains.contains(host)) &&
            !query.excludeDomains.contains("wikipedia.org") && !query.excludeDomains.contains(host)
        }
        guard let host = allowedHosts.contains(preferred) ? preferred : allowedHosts.first else { return [] }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/w/rest.php/v1/search/page"
        components.queryItems = [URLQueryItem(name: "q", value: query.query),
                                 URLQueryItem(name: "limit", value: String(query.maxResults))]
        guard let url = components.url else { throw WebSearchError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(commondevSearchUserAgent, forHTTPHeaderField: "User-Agent")
        let data = try await requestData(request)
        let response = try JSONDecoder().decode(Response.self, from: data)
        return response.pages.compactMap { page in
            var article = URLComponents()
            article.scheme = "https"
            article.host = host
            article.path = "/wiki/" + page.key
            guard let link = article.url else { return nil }
            // Titles and links locate the article without copying licensed excerpts.
            return WebSearchResult(title: page.title, url: link.absoluteString, provider: id)
        }
    }

    private let supportedHosts = ["en.wikipedia.org", "ru.wikipedia.org"]

    private struct Response: Decodable {
        let pages: [Page]
    }

    private struct Page: Decodable {
        let key: String
        let title: String
    }
}

private let commondevSearchUserAgent = "Commondev/0.1 (https://github.com/nikitakashin/commondev)"

struct EuropePMCSearchProvider: WebSearchProvider {
    let id = "europepmc"
    let requiresKey = false
    let supportsFreshness = true
    let supportsDomainFilters = true
    let isScoped = true

    func matchesScope(_ query: WebSearchQuery) -> Bool {
        query.includeDomains == ["europepmc.org"] && !query.excludeDomains.contains("europepmc.org")
    }

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var components = URLComponents(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")!
        var searchText = query.query
        if let freshness = query.freshness {
            let days = ["day": 1, "week": 7, "month": 30, "year": 365]
            guard let window = days[freshness] else { throw WebSearchError.unsupportedFreshness }
            let cutoff = Date().addingTimeInterval(-Double(window) * 86_400)
            let dates = ISO8601DateFormatter()
            dates.formatOptions = [.withFullDate]
            searchText = "(\(searchText)) FIRST_PDATE:[\(dates.string(from: cutoff)) TO \(dates.string(from: Date()))]"
        }
        components.queryItems = [URLQueryItem(name: "query", value: searchText),
                                 URLQueryItem(name: "format", value: "json"),
                                 URLQueryItem(name: "resultType", value: "lite"),
                                 URLQueryItem(name: "pageSize", value: String(query.maxResults))]
        guard let url = components.url else { throw WebSearchError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(commondevSearchUserAgent, forHTTPHeaderField: "User-Agent")
        let data = try await requestData(request)
        return try JSONDecoder().decode(Response.self, from: data).resultList.result.compactMap { record in
            guard let title = record.title else { return nil }
            var article = URLComponents()
            article.scheme = "https"
            article.host = "europepmc.org"
            article.path = "/article/\(record.source)/\(record.id)"
            guard let link = article.url else { return nil }
            let citation = [record.authorString, record.journalTitle, record.doi.map { "DOI: \($0)" }]
                .compactMap { $0 }
                .joined(separator: " · ")
            return WebSearchResult(title: String(title.prefix(500)), url: link.absoluteString,
                                   snippet: citation.isEmpty ? nil : String(citation.prefix(500)),
                                   publishedDate: record.firstPublicationDate, provider: id)
        }
    }

    private struct Response: Decodable {
        let resultList: Results
    }

    private struct Results: Decodable {
        let result: [Record]
    }

    private struct Record: Decodable {
        let id: String
        let source: String
        let title: String?
        let authorString: String?
        let journalTitle: String?
        let doi: String?
        let firstPublicationDate: String?
    }
}

struct OpenAlexSearchProvider: WebSearchProvider {
    let id = "openalex"
    let requiresKey = false
    let supportsFreshness = true
    let supportsDomainFilters = true
    let isScoped = true

    func matchesScope(_ query: WebSearchQuery) -> Bool {
        query.includeDomains == ["openalex.org"] && !query.excludeDomains.contains("openalex.org")
    }

    func search(_ query: WebSearchQuery, key: String?, timeout: TimeInterval) async throws -> [WebSearchResult] {
        var components = URLComponents(string: "https://api.openalex.org/works")!
        var parameters = [URLQueryItem(name: "search", value: query.query),
                          URLQueryItem(name: "per_page", value: String(query.maxResults)),
                          URLQueryItem(name: "select", value: "id,title,publication_date,doi,biblio")]
        if let freshness = query.freshness {
            let days = ["day": 1, "week": 7, "month": 30, "year": 365]
            guard let window = days[freshness] else { throw WebSearchError.unsupportedFreshness }
            let cutoff = Date().addingTimeInterval(-Double(window) * 86_400)
            let dates = ISO8601DateFormatter()
            dates.formatOptions = [.withFullDate]
            let filter = "from_publication_date:\(dates.string(from: cutoff)),to_publication_date:\(dates.string(from: Date()))"
            parameters.append(URLQueryItem(name: "filter", value: filter))
        }
        components.queryItems = parameters
        guard let url = components.url else { throw WebSearchError.invalidQuery }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(commondevSearchUserAgent, forHTTPHeaderField: "User-Agent")
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let data = try await requestData(request)
        return try JSONDecoder().decode(Response.self, from: data).results.compactMap { work in
            guard let title = work.title, let link = URL(string: work.id), link.scheme == "https",
                  link.host == "openalex.org" else { return nil }
            let citation = [work.doi, work.biblio?.volume.map { "Vol. \($0)" }, work.biblio?.issue.map { "No. \($0)" }]
                .compactMap { $0 }
                .joined(separator: " · ")
            return WebSearchResult(title: String(title.prefix(500)), url: link.absoluteString,
                                   snippet: citation.isEmpty ? nil : String(citation.prefix(500)),
                                   publishedDate: work.publicationDate, provider: id)
        }
    }

    private struct Response: Decodable {
        let results: [Work]
    }

    private struct Work: Decodable {
        let id: String
        let title: String?
        let doi: String?
        let biblio: Bibliography?
        let publicationDate: String?

        enum CodingKeys: String, CodingKey {
            case id, title, doi, biblio
            case publicationDate = "publication_date"
        }
    }

    private struct Bibliography: Decodable {
        let volume: String?
        let issue: String?
    }
}
