
// Appended to pi-config's web-search/index.ts by nixos/apps/pi/pi.nix: swaps the
// Google Custom Search backend for the local SearXNG (services/searxng.nix).
// No credentials; SEARXNG_URL overrides the address.
const SEARXNG_URL = process.env.SEARXNG_URL ?? "http://127.0.0.1:8888";

const loadSearxngCredentials = () => ({ apiKey: "", cseId: "" });

async function searxngSearch(
	query: string,
	count: number,
	_apiKey: string,
	_cseId: string,
	signal?: AbortSignal,
): Promise<SearchResult[]> {
	const url = new URL("/search", SEARXNG_URL);
	url.searchParams.set("q", query);
	url.searchParams.set("format", "json");

	let resp: Response;
	try {
		resp = await fetch(url.toString(), { signal });
	} catch (e) {
		throw new Error(
			`SearXNG unreachable at ${SEARXNG_URL} (systemctl --user status searxng): ${(e as Error).message}`,
		);
	}
	if (!resp.ok) {
		const body = await resp.text();
		throw new Error(`SearXNG ${resp.status}: ${body.slice(0, 200)}`);
	}

	const data = (await resp.json()) as {
		results?: Array<{ title: string; url: string; content?: string }>;
	};
	return (data.results ?? []).slice(0, count).map((r) => ({
		title: r.title,
		url: r.url,
		snippet: (r.content ?? "").replace(/\n/g, " "),
	}));
}
