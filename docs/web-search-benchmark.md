# Keyless web search comparison

On 8 December 2026 (Bishkek time), four general web providers returned results for all five queries in two passes on one connection. Exa put the primary source first for every query. Parallel produced the most text and also returned the primary source for four topics. Firecrawl refused keyless access from this IP.

## Method

Each service received the same query strings without a key or extra search operators. Requests used the same public endpoints and extraction modes as Commondev, with up to three results assessed per call. The two passes finished 43 seconds apart. Requests to the same provider ran sequentially. The first 403 from Firecrawl ended testing of its search endpoint. Latency includes network, service and response download time. This sample can show repeatability on one connection and may include provider caching. It cannot establish long-term uptime, performance in other regions, or how providers behave under load.

| Topic | Identical query | Primary source sought |
| --- | --- | --- |
| News | latest Python security and maintenance releases November 2026 Python 3.15 Python.org | The official notice or release page for Python 3.15.2, the latest 3.15 security release found during independent verification. It was announced in October, despite the November framing. [Python release team](https://blog.python.org/2026/10/python-3152-31410-31318-31216-31118/) |
| Technical documentation | Apple URLSession async bytes(for:delegate:) documentation | The exact `bytes(for:delegate:)` method reference. [Apple Developer Documentation](https://developer.apple.com/documentation/foundation/urlsession/bytes(for:delegate:)) |
| GitHub repository | Swift Markdown parser commonmark GitHub swift-markdown | The repository root. Source files and documentation are related results. [swiftlang/swift-markdown](https://github.com/swiftlang/swift-markdown) |
| Russian | Киргизский национальный университет имени Жусупа Баласагына официальный сайт Бишкек | The university's current Russian homepage. Contacts and documents are related results. [KNU](https://www.knu.kg/ky/ru/) |
| Specialist | Sainte-Laguë modified divisor 1.4 Norway seat allocation official election | The Norwegian Directorate of Elections' parliamentary guide stating the initial divisor. [Valgdirektoratet](https://www.valgdirektoratet.no/en/elections2/elections-in-norway/elections-to-the-storting--parliamentary-elections/) |

An exact hit means the top three included the specified primary source. A first-place hit means the first result was that source. Known equivalent URLs and the official release announcement qualify. The excerpt column counts returned snippet or excerpt characters after applying Commondev's per-result caps, without double-counting duplicated snippets. Navigational text and other noise can be included, so more characters do not automatically improve the result. A date means that the provider supplied date metadata. The page itself remains the authority on publication or update time.

| Provider | Successful calls | Median latency (range) | Exact hits / first place | Same top three URLs, either order | Median chars / query | Results with a date |
| --- | --- | --- | --- | --- | --- | --- |
| Exa | 10/10 | 0.70 s (0.59–0.85) | 10/10 · 10/10 | 5/5 topics | 5,132 | 4/30 |
| Parallel | 10/10 | 1.00 s (0.85–1.24) | 8/10 · 8/10 | 4/5 topics | 8,484 | 14/30 |
| You.com | 10/10 | 0.95 s (0.76–1.04) | 8/10 · 6/10 | 5/5 topics | 392 | 10/30 |
| Tavily | 10/10 | 0.89 s (0.38–3.76) | 0/10 · 0/10 | 5/5 topics | 2,751 | 0/30 |
| Firecrawl | 0/1 | 0.56 s until refusal | — | — | — | — |

| Topic | Exa | Parallel | You.com | Tavily |
| --- | --- | --- | --- | --- |
| News | 3.15.2 release page first in both passes | 3.15.2 release page, then official announcement first | Official download listing, November third-party recap | November recap, then superseded 3.15.1 release page |
| Technical documentation | Exact Apple reference first | Exact Apple reference first | Exact Apple reference first | Apple's related delegate page and `data(for:delegate:)` |
| GitHub repository | Repository root first | Repository root first, then parser source | Repository root first, then alternative implementations | GitHub topic page first, with a parser source file in the first three |
| Russian | Current KNU homepage first | KNU general information page first, other official material; homepage absent from top three | Current KNU homepage first | Third-party encyclopedia entries |
| Specialist | Directorate parliamentary guide first | Directorate parliamentary guide first | Parliamentary guide third, Wikipedia first | Academic article and related explanation, with no Directorate guide in the first three |

The general Auto order is **Exa, Parallel, You.com, Tavily**. Exa won on source placement and speed within this sample. Parallel and You.com tied on top-three accuracy. Parallel put the expected source first more often and provided longer excerpts, while You.com was faster overall and found the KNU homepage. Tavily remains useful for direct freshness and domain filtering. Its second pass was substantially faster than its first, and both returned the same URLs. Firecrawl remains an optional adapter because its official keyless tier can reject some networks. [Exa MCP](https://exa.ai/mcp) · [Parallel MCP](https://docs.parallel.ai/integrations/mcp/quickstart) · [You.com MCP](https://you.com/docs/agents/mcp-server) · [Tavily keyless](https://docs.tavily.com/documentation/keyless) · [Firecrawl keyless](https://www.firecrawl.dev/agent-onboarding/SKILL.md#path-f-keyless-free-tier-fallback)

The quality comparison covers general web providers and did not apply date or domain options. Separate anonymous requests verified Exa Advanced with bounded publication dates and an explicit domain, and Tavily with its published-date filter enabled. GitHub, Wikipedia, Europe PMC, and OpenAlex use their narrower indexes for eligible requests. Providers requiring personal credentials were not included in the anonymous sample.
