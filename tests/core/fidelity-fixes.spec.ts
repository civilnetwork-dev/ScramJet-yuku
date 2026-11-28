import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { setWasmBytes } from "../../src/zig/wasm";
import { CookieJar } from "@/shared/cookie";
import { rewriteHtml } from "@rewriters/html";
import { rewriteResponseHeaders } from "@/fetch/headers";
import { parseRequest } from "@/fetch/parse";
import { rewriteUrl, type RewriteUrlOptions } from "@rewriters/url";
import { Tap } from "@/Tap";
import type { ScramjetContext } from "@/shared";
import type { ScramjetConfig } from "@/types";

const testConfig: ScramjetConfig = {
	globals: {
		wrapfn: "$scramjet$wrap",
		wrappropertybase: "$scramjet__",
		wrappropertyfn: "$scramjet$prop",
		callfn: "$scramjet$call",
		cleanrestfn: "$scramjet$clean",
		importfn: "$scramjet$import",
		rewritefn: "$scramjet$rewrite",
		metafn: "$scramjet$meta",
		pushsourcemapfn: "$scramjet$pushsourcemap",
		registerrealmfn: "$scramjet$registerrealm",
		standinfn: "$scramjet$standin",
		trysetfn: "$scramjet$tryset",
		templocid: "$scramjet$temploc",
		tempreceiverid: "$scramjet$tempreceiver",
		tempcalleeid: "$scramjet$tempcallee",
		tempunusedid: "$scramjet$tempunused",
	},
	flags: {
		syncxhr: false,
		disableComputedWrap: false,
		rewriterLogs: false,
		captureErrors: false,
		cleanErrors: true,
		sourcemaps: true,
		destructureRewrites: true,
		allowInvalidJs: true,
		debugTrampolines: false,
		encapsulateWorkers: true,
		debugSourceURL: false,
		incumbency: "none",
	},
	maskedfiles: [],
};

const ctx: ScramjetContext = {
	config: testConfig,
	prefix: new URL("http://127.0.0.1:8080/~/sj/t/f/"),
	cookieJar: new CookieJar(),
	hooks: { rewriter: { html: Tap.create() } },
	interface: {
		codecEncode: (s) => encodeURIComponent(s),
		codecDecode: (s) => decodeURIComponent(s),
		getInjectScripts: () => [],
	},
};

beforeAll(() => {
	setWasmBytes(readFileSync(resolve("dist/scramjet.wasm")));
});

describe("Fidelity and leak-prevention fixes", () => {
	it("rewrites <a ping> and <area ping> URL lists", () => {
		const meta = {
			origin: new URL("https://site.example/page"),
			base: new URL("https://site.example/page"),
		} as any;
		const html =
			'<a href="/next" ping="https://leak.example/p1 /p2">go</a><area ping="https://leak.example/a1">';
		const out = rewriteHtml(html, ctx, meta, {
			loadScripts: false,
			inline: true,
			source: "https://site.example/page",
		});
		expect(out).toContain("/~/sj/t/f/https%3A%2F%2Fleak.example%2Fp1");
		expect(out).toContain("/~/sj/t/f/https%3A%2F%2Fsite.example%2Fp2");
		expect(out).toContain("/~/sj/t/f/https%3A%2F%2Fleak.example%2Fa1");
		expect(out).toContain('scramjet-attr-ping="https://leak.example/p1 /p2"');
	});

	it("rewrites HTTP Refresh response header URLs", async () => {
		const meta = {
			origin: new URL("https://site.example/start"),
			base: new URL("https://site.example/start"),
		} as any;
		const headers = await rewriteResponseHeaders(
			{ context: ctx, crossOriginIsolated: false } as any,
			{} as any,
			{ meta, destination: "document" } as any,
			[
				["Content-Type", "text/html"],
				["Refresh", "0; url=https://leak.example/redirected?a=1"],
			]
		);
		const refresh = headers.get("refresh")!;
		expect(refresh).toContain("0; url=");
		expect(refresh).toContain(
			"/~/sj/t/f/https%3A%2F%2Fleak.example%2Fredirected%3Fa%3D1"
		);
	});

	it.each<RewriteUrlOptions>([
		{
			topFrame: "top-name",
			parentFrame: "parent-name",
			isIframe: "1",
			mode: "cors",
			credentials: "include",
			destination: "iframe",
		},
		{ isModule: true },
	])("reads back every query parameter it writes (%o)", (options) => {
		// an unknown name is taken for a GET form's field and replaces the
		// site's query: Google's apps menu iframe lost `origin`
		const site =
			"https://ogs.google.com/widget/app/so?eom=1&origin=https%3A%2F%2Fwww.google.com";
		const meta = {
			origin: new URL("https://www.google.com/"),
			base: new URL("https://www.google.com/"),
			initiatorOrigin: "https://elsewhere.example",
		} as any;
		const rawUrl = new URL(rewriteUrl(site, ctx, meta, options));
		const parsed = parseRequest(
			{ rawUrl, rawDestination: "iframe", mode: "navigate" } as any,
			{ context: ctx } as any
		);
		expect(parsed.hadExtraParams).toBe(false);
		expect(parsed.url.href).toBe(site);
		expect(parsed.meta.topFrameName).toBe(options.topFrame);
		expect(parsed.meta.parentFrameName).toBe(options.parentFrame);
	});

	it("enforces CookieJar SameSite=None+Secure and PSL Domain validation", () => {
		const jar = new CookieJar();
		const url = new URL("https://a.bench.test/fidelity/cookies.html");

		// Reject SameSite=None without Secure
		jar.setCookies("sn=1; SameSite=None; Path=/", url);
		// Accept SameSite=None WITH Secure
		jar.setCookies("sns=1; SameSite=None; Secure; Path=/", url);
		// Reject foreign domain and sibling subdomain and public suffix
		jar.setCookies("foreign=1; Domain=example.com; Path=/", url);
		jar.setCookies("sibling=1; Domain=c.bench.test; Path=/", url);
		jar.setCookies(
			"psl=1; Domain=co.uk; Path=/",
			new URL("https://a.example.co.uk/")
		);
		// Accept valid parent domain
		jar.setCookies("parent=1; Domain=bench.test; Path=/", url);

		const got = jar.getCookies(url, true);
		expect(got).not.toContain("sn=1");
		expect(got).toContain("sns=1");
		expect(got).not.toContain("foreign=1");
		expect(got).not.toContain("sibling=1");
		expect(got).toContain("parent=1");

		const ukGot = jar.getCookies(new URL("https://a.example.co.uk/"), true);
		expect(ukGot).not.toContain("psl=1");
	});
});
