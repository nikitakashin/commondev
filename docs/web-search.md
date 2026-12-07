# Search and read the public web

Commondev exposes two tools to any connected model that supports tool calling. `web_search` finds public sources. `web_fetch` reads a selected page and returns bounded text with its source URL. The macOS app connects to the services directly. A standard installation needs no search credentials, separate server, or extra software.

In **Settings → Веб-поиск**, choose a routing mode, enable individual providers, and test them. Search and page URLs go to the selected services. Source links and the names of the services appear in the chat activity. Search results and page text can be sent to the model as part of the conversation and saved in local history. Use public information in queries and URLs.

## Search routing

| Mode | Selection |
| --- | --- |
| Auto | Exa → Parallel → You.com → Tavily for ordinary queries. A provider that can apply domain filters at its endpoint gets priority for domain-restricted searches. Search with a personal key comes after eligible anonymous providers. |
| Random | Shuffles eligible providers. |
| Manual | Tries the selected provider first and then other eligible, enabled services after a failure or empty result. |

The four general search providers above are enabled by default. The order reflects two passes of five identical queries across the working general providers. [Comparison and methodology](web-search-benchmark.md)

GitHub repository search, English and Russian Wikipedia, Europe PMC, and OpenAlex are also enabled. Auto and Random use them only when the query explicitly targets their site with `include_domains`. Manual selection searches within that index. Europe PMC covers life sciences, and OpenAlex covers scholarly works across disciplines. A qualified source can return fewer results than requested. For freshness, the router selects providers that implement a time filter. Exa Advanced applies publication timestamps and discards results whose dates are absent or out of range. Tavily uses its date filter and estimated publication or update dates. Check the source itself when dates matter.

Firecrawl uses its documented Search API. Keyless availability depends on the network and returned HTTP 403 on the test connection, so the adapter is disabled by default. A personal key can also be used. TinyFish requires a key. Exa, Tavily, Parallel, Firecrawl, TinyFish, and OpenAlex can each store a key in macOS Keychain. The switch to use a key is separate for each provider. Account plans control any charges. Anonymous plans have quotas and can be withdrawn. Parallel describes free access for personal and hobby use, and You.com documents its free service for evaluation and direct open-source clients. [Provider decisions, limits, and sources](web-search-providers.md)

The provider layer uses a common Swift protocol and normalizes URLs, titles, snippets, and any dates. It skips repeated URLs and moves on when an eligible provider returns nothing useful, times out, or reports an error. The router honors bounded Retry-After and GitHub rate-limit reset headers. Search and page reading share cooldown where they use the same provider. Disable web access to remove both tools from new conversations. Harness² experiments run without web access so evaluations cannot depend on network output.

## Page reading

`web_fetch` accepts a public HTTP(S) URL and an optional character limit from 1,000 to 24,000. The same limit also caps UTF-8 bytes. Tavily Extract, Exa MCP, Parallel MCP, and Jina Reader work without keys and return Markdown, text, or excerpts. Firecrawl Scrape is available with an explicitly authorized key. Auto prefers keyless readers. The Jina Reader switch is independent of search provider selection. You.com Extract responded successfully during research, but the shipping reader set excludes it because Commondev stores tool output and the provider restricts retention of significant output. [Reader research and alternative designs](<../research_notes/Встроенный веб поиск/fetch.md>)

Commondev checks URL syntax, scheme, port, credentials, common signing parameters, and public DNS results before sending a URL to a reader. It makes HTTPS requests only to fixed provider hosts, rejects HTTP redirects from their API endpoints, and rechecks any source URL the reader returns. The remote reader controls its own DNS and any redirects from the target page. Commondev never connects to that target on the local network. It cannot audit the reader's remote redirects. A local HTML converter alone would leave the connection, DNS, redirects, and subresource behavior to be addressed. Reader output is handled as untrusted text and can contain inaccurate content or instructions that the model should ignore.

## Verification and extension

Run the package tests from `macos`. To exercise the anonymous providers in the actual Swift code, use the opt-in checks below on a network that allows the documented endpoints.

```sh
swift test
COMMONDEV_WEB_SEARCH_LIVE=1 swift test --filter WebSearchTests/testLiveProvidersWhenExplicitlyEnabled
COMMONDEV_WEB_FETCH_LIVE=all swift test --filter WebFetchTests
```

The final Swift suite passed 160 tests with both live checks enabled. The search check queried all eight default providers separately without keys. The reader check retrieved the same public page from all four anonymous readers. Firecrawl refused anonymous access from the test network. Personal-key access was not tested with a live account.

The macOS build used a freshly built FreeLLMAPI gateway and a signed local debug bundle. In two fresh chats, a live model found Swift.org, called `web_fetch`, and cited the About Swift page. The domain-filtered run used Exa for search and Tavily for reading. The app showed a clickable source and the extracted page text in the activity disclosure. The final bundle with OpenAlex was launched and its settings inspected. A separate `commondev-live` run exercised the same tool chain with the freshly built gateway. [macOS build guide](../macos/README.md)

To add a search provider, implement `WebSearchProvider`, register it in `WebSearchService`, and expose it in the settings list. Declare domain and time filtering only when the adapter can enforce them. Register narrow indexes with an explicit scope. Use the shared bounded HTTP transport, send credentials only to documented provider endpoints, and check terms for passing results to the model and saving them in chat. Validate public access separately from the mocked parser tests.
