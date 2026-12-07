# Web-search providers and agents

Research date: 2026-12-08 (Asia/Bishkek). Prices and product behavior can change; consult the linked primary sources before release. Search quality and speed are not established by a single query.

## Which hosted providers are suitable for an agent without a key?

### Takeaway
Exa, Parallel and Tavily document anonymous search, and all three returned a real result for one test query. Firecrawl documents keyless search, but its documented endpoint returned 401 in our probe. Anonymous allowances have unspecified numeric limits and are intended for light use; commercial distribution and production-scale terms need separate confirmation.

### Cited Findings
- Exa's hosted `https://mcp.exa.ai/mcp` offers `web_search_exa` and `web_fetch_exa` without an account or key, with rate limits; `web_search_advanced_exa` can be explicitly enabled and supports domain and date controls. Exa documents direct IPv4 as a prerequisite for anonymous access; IPv6 or a proxy may return 403. [Exa MCP documentation](https://exa.ai/docs/get-started/exa-mcp)
- Exa's HTML pricing page states $20 on signup; its machine-readable pricing page says $10 on signup plus an additional $10 on completing onboarding. Both describe $10 monthly credits without payment method; Starter lists 10 search QPS. Search pricing depends on mode and result count. [Exa pricing](https://exa.ai/pricing?tab=api)
- Parallel's current hosted MCP is `https://mcp.parallel.ai/mcp`; anonymous `web_search`, `web_fetch`, and `web_decisions` are free at lower, undisclosed rate limits. Search returns ranked URLs and excerpts; the older `https://search.parallel.ai/mcp` remains supported. Anonymous excess is rate-limited, not billed. Authenticated overrides can set domains and modes. [Parallel MCP](https://parallel.ai/mcp)
- Parallel recommends its free Search MCP for personal/hobby use and paid Search for production at scale; this is a recommendation, not proof of an absolute prohibition of commercial use. API Fast/Turbo cost $1 per 1,000 searches; Basic/Advanced $5, and eligible accounts with a card have $5 monthly credits. Its stated Search API latency is 200 ms–3 s, not a measured guarantee. [Parallel original free MCP announcement](https://parallel.ai/blog/free-web-search-mcp); [MCP](https://parallel.ai/mcp); [pricing](https://parallel.ai/pricing); [credit conditions](https://parallel.ai/blog/free-tier-parallel)
- Tavily documents anonymous REST `POST https://api.tavily.com/search` with `X-Tavily-Access-Mode: keyless`; it says all search parameters work and the response schema matches keyed access. Its MCP requires the same header for anonymous use. Anonymous quota is not numerically published. [Tavily keyless docs](https://docs.tavily.com/documentation/keyless); [search API](https://docs.tavily.com/documentation/api-reference/endpoint/search)
- Tavily's registered free account includes 1,000 credits/month, no card; pay-as-you-go costs $0.008/credit. A basic search consumes one credit and advanced search two; credit consumption depends on options. [Tavily pricing](https://www.tavily.com/pricing); [search API](https://docs.tavily.com/documentation/api-reference/endpoint/search)
- Firecrawl documents keyless Search, Scrape and Parse at daily limits via hosted MCP; its registered free plan advertises 1,000 monthly credits, 2 credits per 10 search results, and 10 search requests/minute. Paid integration is possible with a user's API key; its partner program requires separate approval. [MCP docs](https://docs.firecrawl.dev/mcp-server); [pricing](https://www.firecrawl.dev/pricing); [partner program](https://www.firecrawl.dev/partner-program)
- TinyFish says all products use an API key; TinySearch is free at 30 requests/minute and 500/hour, returns ranked structured URLs and snippets, and no credit card is required. Other services and higher limits may cost money. [TinyFish pricing](https://www.tinyfish.ai/pricing)
- Brave requires account, card and key. Its Search plan costs $5/1,000 calls with $5 monthly credit. Its FAQ says API data may not be retained without contacting Brave, which conflicts with persisting tool transcripts by default. [Brave FAQ](https://api-dashboard.search.brave.com/documentation/resources/help-feedback); [pricing](https://api-dashboard.search.brave.com/app/plans?tab=normal)
- In local single-request probes outside the sandbox on 2026-12-08: Exa MCP returned HTTP 200 in 0.70 s and two relevant swift.org results; Parallel MCP returned HTTP 200 in 1.14 s with `results` containing URLs, titles, excerpts and nullable dates; Tavily REST returned HTTP 200 in 1.59 s with two results, neither an official Swift URL. Firecrawl `https://mcp.firecrawl.dev/v2/mcp-search` `tools/list` returned HTTP 401 asking for an OAuth token, contrary to the keyless description. These are observed tests, not vendor claims or reproducible benchmarks.

### Inferences
- An anonymous default and another independently hosted anonymous fallback avoid requiring a shared credential or application backend. Users still transmit their query and network metadata to the search provider.
- Brave should not be integrated into persistent chat history without resolving retention terms. Firecrawl needs investigation of the mismatch before being offered as an anonymous default.

### Gaps
- Numerical anonymous quotas, commercial redistribution rights, independent relevance scores, service SLAs and sustained latency were not verified. Quoted trial intent is not a license determination. No live authenticated or paid requests were made. Firecrawl may have an alternate anonymous path; not established by the failed probe.

## What about self-hosted and other search options?

### Takeaway
SearXNG can expose a JSON API on an instance but does not itself provide a dependable no-setup public API. DuckDuckGo's consumer search is not shown by the sources to be a general-purpose API available for unbranded automated embedding.

### Cited Findings
- SearXNG exposes GET or POST `/search` with `q` and `format=json` when the administrator enables JSON; many public servers disable it and return 403. Its time filter only applies to underlying engines that support it. [SearXNG search API](https://docs.searxng.org/dev/search_api.html); [installation](https://docs.searxng.org/admin/installation.html)
- DuckDuckGo documents ordinary links separately from Instant Answers and explains that most traditional links derive from Bing. Its parameters page says applications should not remove DuckDuckGo branding or advertisements, and refers integrators to partnerships. [Result sources](https://duckduckgo.com/duckduckgo-help-pages/results/sources); [integration guidance](https://duckduckgo.com/duckduckgo-help-pages/settings/params)
- Google Gemini CLI provides model-integrated `google_web_search`, returning a Gemini-generated grounding summary with cited titles and URIs; it also documents `web_fetch` and checks outbound URLs against private and reserved ranges. [Gemini search](https://github.com/google-gemini/gemini-cli/blob/main/docs/tools/web-search.md); [tools reference](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/tools.md)

### Inferences
- SearXNG is an optional operator-provided service, not a centrally guaranteed free fallback. Parsing DuckDuckGo's consumer HTML would add breakage and unconfirmed integration rights, so a documented provider API is preferable.

### Gaps
- Public instance capacity, terms, privacy and operator reliability vary. We did not test or seek permission from specific SearXNG operators. We found no verified general-purpose, keyless DuckDuckGo search API with rights matching this app's UI.

## How do open-source agents expose web search?

### Takeaway
Agents use both provider-specific tool calls and configurable MCP servers. Search is not necessarily model-independent: Gemini's built-in grounding is coupled to the Gemini API.

### Cited Findings
- OpenCode's MCP helper declares Exa and Parallel hosted endpoints and parses MCP result content. A historical report documented a temporary Exa 402 incident resolved by the provider, demonstrating upstream availability can change. [OpenCode MCP search source](https://github.com/anomalyco/opencode/blob/dev/packages/opencode/src/tool/mcp-websearch.ts); [incident](https://github.com/anomalyco/opencode/issues/11982)
- OpenCode source has evolved; an issue describes Exa/Parallel configuration, so this research does not infer its current default routing or fallback without inspecting a pinned revision. [Provider configuration discussion](https://github.com/anomalyco/opencode/issues/40028)
- Cline publishes an example plugin registering an Exa-backed `web_search` independently from model provider credentials. It maps query, domains, recency, URL, snippet, and publication date, and uses a 30-second timeout and one retry. [Cline plugin source](https://github.com/cline/cline/blob/main/sdk/examples/plugins/web-search.ts)
- Roo Code documents connecting remote MCP servers and an issue shows an Exa MCP configuration with an optional key. This verifies the integration route, not a claim that every Roo installation has built-in independent search. [Roo MCP documentation](https://github.com/RooCodeInc/Roo-Code/blob/main/apps/docs/docs/features/mcp/using-mcp-in-roo.mdx); [issue](https://github.com/RooCodeInc/Roo-Code/issues/11734)
- Gemini CLI's built-in tool processes Google search grounding through the Gemini API; its documentation also supports MCP and custom tool registration. [Gemini CLI search](https://github.com/google-gemini/gemini-cli/blob/main/docs/tools/web-search.md); [tool registry](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/tools.md)

### Inferences
- Keep an app-owned normalized result type and tool schema independent of the inference provider. A provider response is untrusted data, not instructions; limits, link validation, and safe error handling remain necessary.

### Gaps
- Full OpenCode default-selection and failure-routing behavior is unverified for a pinned current release. Search vendor marketing comparisons are not independent quality evidence. We did not conduct a systematic corpus or latency benchmark.
