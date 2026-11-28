/**
 * The bindings to `dist/scramjet.wasm` (`src/zig`): what goes in and out of
 * the Zig build of every rewriter. Build the binary first with
 * `bun run zig:build`.
 */
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { setWasmBytes } from "../../src/zig/wasm";
import {
	zigBase64Decode,
	zigBase64Encode,
	zigCssMayHoldUrl,
	zigDeepMergeJson,
	zigIsLoopbackHost,
	zigParseDeclarativeRefresh,
	zigParseDocument,
	zigParseDomain,
	zigParseSetCookie,
	zigPercentDecode,
	zigPercentEncode,
	zigRegistrableDomain,
	zigRewriteCss,
	zigRewriteJs,
	zigRewriteSrcset,
	zigSemverCompatible,
	zigSemverSatisfies,
	zigSniffEncoding,
	zigSplitCookiesString,
	zigTransformCss,
	zigUnrewriteCss,
	zigUnrewriteJs,
	zigXorTransform,
} from "../../src/zig/packages";

const config = {
	prefix: "/scrammedjet/",
	wrapfn: "$wrap",
	wrappropertybase: "$sj_",
	wrappropertyfn: "$prop",
	callfn: "$call",
	cleanrestfn: "$clean",
	importfn: "$import",
	rewritefn: "$rewrite",
	metafn: "$meta",
	pushsourcemapfn: "$pushsourcemap",
	registerrealmfn: "$registerrealm",
	trysetfn: "$tryset",
	templocid: "$temploc",
	tempreceiverid: "$tempreceiver",
	tempcalleeid: "$tempcallee",
	tempunusedid: "$tempunused",
};

const flags = {
	sourcemaps: true,
	inlineSourcemap: false,
	destructureRewrites: true,
	disableComputedWrap: false,
	captureErrors: false,
	incumbency: "none",
	scriptId: "0",
	sourcetag: "testtag",
	initiatorOrigin: "https://example.com",
	handlerPrelude: "",
};

const decode = (bytes: Uint8Array) => new TextDecoder().decode(bytes);

function rewrite(
	js: string,
	encode = (url: string) => encodeURIComponent(url)
) {
	return zigRewriteJs(
		{ ...config, ...flags },
		js,
		"https://example.com/app/main.js",
		"https://example.com/app/main.js",
		true,
		encode
	);
}

beforeAll(() => {
	setWasmBytes(readFileSync(resolve("dist/scramjet.wasm")));
});

describe("JS (yuku)", () => {
	it("wraps the unsafe globals and prefixes imports", () => {
		const { js, scramtag, errors } = rewrite(
			'const x = location.href; import foo from "./bar.js"; window["top"];'
		);
		const out = decode(js);
		expect(out).toContain("$wrap(location)");
		expect(out).toContain('"/scrammedjet/.%2Fbar.js"');
		expect(out).toContain('window[$prop(("top"))]');
		expect(scramtag).toBe("testtag");
		expect(errors).toEqual([]);
	});

	it("undoes its own rewrite with the map it returns", () => {
		const src =
			"function f({ ...rest }) { return location = rest; }\nnew top.Thing(eval('1'));";
		const res = rewrite(src);
		expect(decode(res.js)).not.toBe(src);
		expect(decode(zigUnrewriteJs(res.js, res.map))).toBe(src);
	});

	it("wraps computed members unless told not to", () => {
		const off = zigRewriteJs(
			{ ...config, ...flags, disableComputedWrap: true },
			"a[b];",
			"https://example.com/",
			"",
			false,
			(u) => u
		);
		expect(decode(off.js)).toBe("a[b];");
		expect(decode(rewrite("a[b];").js)).toBe("a[$prop((b))];");
	});

	it("rethrows what the import callback threw, after the rewrite returns", () => {
		const error = new Error("bad import");
		expect(() =>
			rewrite('import "./x.js";', () => {
				throw error;
			})
		).toThrow(error);
		// and the instance is still good for the next rewrite
		expect(decode(rewrite("location").js)).toContain("$wrap(location)");
	});

	it("can be called again from inside one of its own callbacks", () => {
		const res = rewrite('import "./a.js";', (url) => {
			const inner = decode(rewrite("location;").js);
			expect(inner).toContain("$wrap(location)");

			return "nested-" + url;
		});
		expect(decode(res.js)).toContain('"/scrammedjet/nested-./a.js"');
	});

	it("rewrites an empty script to an empty script", () => {
		expect(decode(rewrite("").js)).toBe("");
	});
});

describe("CSS (zss)", () => {
	const proxied = (url: string) => `/px/${url}`;
	const unproxied = (url: string) =>
		url.startsWith("/px/") ? url.slice(4) : url;

	it("rewrites the URLs a stylesheet fetches and nothing else", () => {
		const css =
			'@import "a.css"; .hero { background: url(bg.png); filter: url(#glow); content: "url(ignored.png)"; } /* url(c.png) */';
		const out = zigRewriteCss(css, proxied);
		expect(out).toBe(
			'@import "/px/a.css"; .hero { background: url(/px/bg.png); filter: url(#glow); content: "url(ignored.png)"; } /* url(c.png) */'
		);
	});

	it("comes back to what was written once unrewritten", () => {
		for (const css of [
			"a{background:url(x.png)}",
			"a{background:URL('x.png')}",
			'@import url("theme.css") screen;',
			'b{background-image:image-set("hi.avif" 2x, url(lo.png) 1x)}',
		]) {
			expect(zigUnrewriteCss(zigRewriteCss(css, proxied), unproxied)).toBe(css);
		}
	});

	it("rewrites the bare strings of image-set()", () => {
		expect(zigRewriteCss('a{b:image-set("x.png" 1x)}', proxied)).toBe(
			'a{b:image-set("/px/x.png" 1x)}'
		);
	});

	it("knows which stylesheets have nothing to rewrite", () => {
		expect(zigCssMayHoldUrl("color: red; transform: scale(2)")).toBe(false);
		expect(zigCssMayHoldUrl("background: URL(hero.png)")).toBe(true);
	});

	it("transforms as lightningcss does", () => {
		const out = zigTransformCss(
			".card { color: oklch(62.8% 0.257 29.23); & .title { margin: 10px 20px 10px 20px; } }",
			{ minify: true, chrome: 80 << 16 }
		);
		expect(out).toContain(".card .title{margin:10px 20px}");
		expect(out).not.toContain("oklch(");
	});
});

describe("HTML (rem)", () => {
	it("builds the htmlparser DOM", () => {
		const doc = zigParseDocument(
			'<!doctype html><p class="a" __proto__="x" class="dup">a &lt; b<!--c--></p>'
		);
		expect(doc.type).toBe("root");
		const p = doc.children[1] as any;
		expect(p.name).toBe("p");
		expect(Object.getPrototypeOf(p.attribs)).toBe(null);
		// the first `class` wins, and `__proto__` is an attribute like any other
		expect(Object.keys(p.attribs)).toEqual(["class", "__proto__"]);
		expect(p.attribs.class).toBe("a");
		expect(p.attribs["__proto__"]).toBe("x");
		expect(p.children[0].data).toBe("a < b");
		expect(p.children[1].type).toBe("comment");
		expect(p.children[0].parent).toBe(p);
	});
});

describe("Zig client packages in scramjet.wasm", () => {
	it("parse-domain: resolves ICANN PSL, private suffixes, wildcards, and loopback hosts", () => {
		expect(zigRegistrableDomain("a.b.example.co.uk")).toBe("example.co.uk");
		expect(zigRegistrableDomain("sub.localhost")).toBe("localhost");
		expect(zigRegistrableDomain("127.0.0.1")).toBe("127.0.0.1");
		const gh = zigParseDomain("user.github.io", true);
		expect(gh.registrable).toBe("user.github.io");
		expect(gh.publicSuffix).toBe("github.io");
		expect(zigIsLoopbackHost("127.0.0.42")).toBe(true);
		expect(zigIsLoopbackHost("example.com")).toBe(false);
	});

	it("set-cookie-parser: parses Set-Cookie and splits comma-joined cookies with Expires dates", () => {
		const joined =
			"sid=abc=123; Path=/app; Domain=.example.com; Expires=Wed, 21 Oct 2025 07:28:00 GMT; Max-Age=3600; Secure; HttpOnly; SameSite=None; Partitioned, theme=dark; Path=/";
		const parts = zigSplitCookiesString(joined);
		expect(parts).toHaveLength(2);
		const c = zigParseSetCookie(parts[0])!;
		expect(c.name).toBe("sid");
		expect(c.value).toBe("abc=123");
		expect(c.maxAge).toBe(3600);
		expect(c.secure).toBe(true);
		expect(c.httpOnly).toBe(true);
		expect(c.partitioned).toBe(true);
		expect(c.sameSite).toBe("None");
		expect(zigParseSetCookie("__Secure-noval")).toBe(null);
	});

	it("semver: validates runtime compatibility and ranges", () => {
		expect(zigSemverCompatible("3.0.0-yuku.1", "3.0.0-yuku.1")).toBe(true);
		expect(zigSemverCompatible("3.0.0-yuku.1", "3.0.0-yuku.2")).toBe(false);
		expect(zigSemverCompatible("2.4.0", "2.4.99")).toBe(true);
		expect(zigSemverSatisfies("3.2.1", "^3.0.0")).toBe(true);
		expect(zigSemverSatisfies("4.0.0", "^3.0.0")).toBe(false);
	});

	it("deepmerge: merges nested JSON objects and arrays", () => {
		const merged = JSON.parse(
			zigDeepMergeJson(
				'{"flags":{"a":true,"b":false},"list":[1,2]}',
				'{"flags":{"b":true,"c":1},"list":[3]}',
				"concat"
			)
		);
		expect(merged).toEqual({
			flags: { a: true, b: true, c: 1 },
			list: [1, 2, 3],
		});
	});

	it("codec: SIMD XOR, percent, base64, declarative refresh, srcset, and encoding sniffer", () => {
		const url = "https://example.com/watch?v=dQw4w9WgXcQ&list=PL12345";
		expect(zigXorTransform(zigXorTransform(url))).toBe(url);
		expect(zigPercentDecode(zigPercentEncode(url))).toBe(url);
		expect(decode(zigBase64Decode(zigBase64Encode("hello scramjet")))).toBe(
			"hello scramjet"
		);

		const ref = zigParseDeclarativeRefresh(
			" 5 ; URL='https://example.org/next'"
		)!;
		expect(ref.time).toBe(5);
		expect(ref.url).toBe("https://example.org/next");

		expect(
			zigRewriteSrcset(
				"https://cdn.example/img_SX300,QL70_.jpg 2x, /hero.png 1x",
				(u) => `/px/${u}`
			)
		).toBe("/px/https://cdn.example/img_SX300,QL70_.jpg 2x, /px//hero.png 1x");

		expect(
			zigSniffEncoding(new TextEncoder().encode("<meta charset=latin1>"), null)
		).toBe("windows-1252");
		expect(
			zigSniffEncoding(
				new TextEncoder().encode("<html>"),
				"text/html; charset=sjis"
			)
		).toBe("Shift_JIS");
	});
});
