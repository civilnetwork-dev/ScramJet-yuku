/**
 * Bindings to the rewriters and packages compiled into `dist/scramjet.wasm`.
 * Each call takes a free instance from the pool for as long as it runs (see
 * {@link withRuntime}), so a call made from inside another's callback is
 * safe.
 */
import {
	Error,
	Function_call,
	JSON_parse,
	JSON_stringify,
	Object_create,
	String_fromCharCode,
	TextDecoder_decode,
	TextEncoder_encode,
	TypedArray_prototype_byteLength,
	TypedArray_subarray,
} from "@/shared/snapshot";
import {
	CDATA,
	Comment,
	Document,
	Element,
	type ChildNode,
	type ParentNode,
	ProcessingInstruction,
	Text,
} from "@/shared/htmlparser/dom";
import { withRuntime, type HostCallback } from "./wasm";

// ---------------------------------------------------------------------------
// JavaScript (Yuku)
// ---------------------------------------------------------------------------

export interface ZigJsRewriteOutput {
	js: Uint8Array;
	map: Uint8Array;
	scramtag: string;
	errors: string[];
}

/** what the JS rewriter asks of its import callback */
const enum JsCallbackKind {
	Import = 0,
	ModuleImport = 3,
}

/**
 * Rewrite `js`. `cfgAndFlags` is the rewriter's config (`globals`) and
 * flags in one object; `encodeImport` turns the string literal of an import
 * into the text that replaces it after the prefix.
 */
export function zigRewriteJs(
	cfgAndFlags: Record<string, unknown>,
	js: string | Uint8Array,
	baseHref: string,
	sourceUrl: string,
	isModule: boolean,
	encodeImport: (url: string, isModule: boolean) => string
): ZigJsRewriteOutput {
	return withRuntime((rt) => {
		const [cfgPtr, cfgLen] = rt.writeString(JSON_stringify(cfgAndFlags));
		const [jsPtr, jsLen] = rt.writeBytes(
			typeof js === "string" ? TextEncoder_encode(js) : js
		);
		const [basePtr, baseLen] = rt.writeString(baseHref);
		const [srcPtr, srcLen] = rt.writeString(sourceUrl);
		const cb: HostCallback = (kind, url) =>
			encodeImport(url, kind === JsCallbackKind.ModuleImport);

		try {
			const len = rt.withCallback(cb, () =>
				rt.exports.sj_js_rewrite(
					cfgPtr,
					cfgLen,
					jsPtr,
					jsLen,
					basePtr,
					baseLen,
					srcPtr,
					srcLen,
					isModule ? 1 : 0
				)
			);
			if (len < 0)
				throw new Error("the JS rewriter could not rewrite this script");

			const errors = rt.readString(
				rt.exports.sj_errors_ptr(),
				rt.exports.sj_errors_len()
			);

			return {
				js: rt.readResultBytes(),
				map: rt.readBytesCopy(rt.exports.sj_map_ptr(), rt.exports.sj_map_len()),
				scramtag: rt.readString(
					rt.exports.sj_tag_ptr(),
					rt.exports.sj_tag_len()
				),
				errors: errors.length > 0 ? errors.split("\n") : [],
			};
		} finally {
			rt.free(srcPtr, srcLen);
			rt.free(basePtr, baseLen);
			rt.free(jsPtr, jsLen);
			rt.free(cfgPtr, cfgLen);
		}
	});
}

/** Undo the rewrite of `rewritten`, given the map it was rewritten with. */
export function zigUnrewriteJs(
	rewritten: string | Uint8Array,
	sourcemap: Uint8Array
): Uint8Array {
	return withRuntime((rt) => {
		const bytes =
			typeof rewritten === "string" ? TextEncoder_encode(rewritten) : rewritten;
		const [jsPtr, jsLen] = rt.writeBytes(bytes);
		const [mapPtr, mapLen] = rt.writeBytes(sourcemap);
		try {
			const len = rt.exports.sj_js_unrewrite(jsPtr, jsLen, mapPtr, mapLen);
			if (len < 0)
				throw new Error("the JS rewriter could not undo this rewrite");

			return rt.readResultBytes();
		} finally {
			rt.free(mapPtr, mapLen);
			rt.free(jsPtr, jsLen);
		}
	});
}

// ---------------------------------------------------------------------------
// CSS (zss)
// ---------------------------------------------------------------------------

/** Whether `css` has a `url(` or an `@import` the URL rewrite would touch. */
export function zigCssMayHoldUrl(css: string): boolean {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(css);
		try {
			return rt.exports.sj_css_may_hold_url(ptr, len) !== 0;
		} finally {
			rt.free(ptr, len);
		}
	});
}

function cssCall(
	css: string,
	mapUrl: (url: string) => string,
	call: "sj_css_rewrite" | "sj_css_unrewrite"
): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(css);
		try {
			const res = rt.withCallback(
				(_kind, url) => mapUrl(url),
				() => rt.exports[call](ptr, len)
			);
			if (res < 0)
				throw new Error("the CSS rewriter could not parse this stylesheet");

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

/** Every URL in `css` (`url(...)`, `@import`) passed through `rewriteUrl`. */
export function zigRewriteCss(
	css: string,
	rewriteUrl: (url: string) => string
): string {
	return cssCall(css, rewriteUrl, "sj_css_rewrite");
}

/** {@link zigRewriteCss} undone: every URL passed through `unrewriteUrl`. */
export function zigUnrewriteCss(
	css: string,
	unrewriteUrl: (url: string) => string
): string {
	return cssCall(css, unrewriteUrl, "sj_css_unrewrite");
}

export interface ZigCssTransformOptions {
	minify?: boolean;
	css_modules?: boolean;
	module_seed?: string;
	/** browser targets as lightningcss takes them: major << 16 | minor << 8 */
	chrome?: number;
	firefox?: number;
	safari?: number;
}

/** Transform `css` as lightningcss does: minify, lower for targets, modules. */
export function zigTransformCss(
	css: string,
	options: ZigCssTransformOptions = {}
): string {
	return withRuntime((rt) => {
		const [cssPtr, cssLen] = rt.writeString(css);
		const [optPtr, optLen] = rt.writeString(JSON_stringify(options));
		try {
			const res = rt.exports.sj_css_transform(cssPtr, cssLen, optPtr, optLen);
			if (res < 0)
				throw new Error("the CSS transformer could not parse this stylesheet");

			return rt.readResultString();
		} finally {
			rt.free(optPtr, optLen);
			rt.free(cssPtr, cssLen);
		}
	});
}

// ---------------------------------------------------------------------------
// HTML (rem)
// ---------------------------------------------------------------------------

/** The options of the vendored htmlparser2's `parseDocument` rem accepts. */
export interface ZigHtmlParseOptions {
	xmlMode?: boolean;
	decodeEntities?: boolean;
	lowerCaseTags?: boolean;
	lowerCaseAttributeNames?: boolean;
	recognizeCDATA?: boolean;
	recognizeSelfClosing?: boolean;
	startingForeignContext?: "html" | "svg" | "math";
	scriptingEnabled?: boolean;
}

function encodeHtmlFlags(opts: ZigHtmlParseOptions = {}): number {
	let flags = 0;
	if (opts.xmlMode) flags |= 1;
	if (opts.decodeEntities !== false) flags |= 2;
	if (opts.lowerCaseTags !== undefined) {
		flags |= 4;
		if (opts.lowerCaseTags) flags |= 8;
	}
	if (opts.lowerCaseAttributeNames !== undefined) {
		flags |= 16;
		if (opts.lowerCaseAttributeNames) flags |= 32;
	}
	if (opts.recognizeCDATA !== undefined) {
		flags |= 64;
		if (opts.recognizeCDATA) flags |= 128;
	}
	if (opts.recognizeSelfClosing !== undefined) {
		flags |= 256;
		if (opts.recognizeSelfClosing) flags |= 512;
	}
	if (opts.startingForeignContext === "svg") flags |= 1 << 10;
	else if (opts.startingForeignContext === "math") flags |= 2 << 10;
	if (opts.scriptingEnabled !== false) flags |= 4096;

	return flags;
}

/** Parse `html` with rem into its compact binary DOM (see `wasm/root.zig`). */
function zigHtmlParseToBin(
	html: string,
	opts: ZigHtmlParseOptions = {}
): Uint8Array {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(html);
		try {
			const res = rt.exports.sj_html_parse_to_bin(
				ptr,
				len,
				encodeHtmlFlags(opts)
			);
			if (res < 0) throw new Error("rem could not parse this document");

			return rt.readResultBytes();
		} finally {
			rt.free(ptr, len);
		}
	});
}

const enum BinKind {
	Root = 0,
	Text = 1,
	Directive = 2,
	Comment = 3,
	CDATA = 4,
	Tag = 5,
}

/**
 * Builds the htmlparser DOM out of rem's binary encoding. Strings are read
 * straight out of the copied buffer, each decoded once.
 */
class BinDomReader {
	private pos = 0;
	private readonly length: number;

	constructor(private readonly bytes: Uint8Array) {
		this.length = Function_call(
			TypedArray_prototype_byteLength,
			bytes
		) as number;
	}

	private u8(): number {
		if (this.pos >= this.length) throw new Error("truncated HTML DOM");

		return this.bytes[this.pos++];
	}

	private u32(): number {
		const b = this.bytes;
		const p = this.pos;
		if (p + 4 > this.length) throw new Error("truncated HTML DOM");
		this.pos = p + 4;

		return (b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24)) >>> 0;
	}

	private str(): string {
		const len = this.u32();
		if (len === 0) return "";
		const start = this.pos;
		const end = start + len;
		if (end > this.length) throw new Error("truncated HTML DOM");
		this.pos = end;

		// Fast ASCII path avoids TextDecoder C++ boundary overhead on tag/attribute names
		if (len <= 64) {
			const b = this.bytes;
			let ascii = true;
			let out = "";
			for (let i = start; i < end; i++) {
				const c = b[i];
				if (c >= 0x80) {
					ascii = false;
					break;
				}
				out += String_fromCharCode(c);
			}
			if (ascii) return out;
		}

		return TextDecoder_decode(TypedArray_subarray(this.bytes, start, end));
	}

	private children(parent: ParentNode): void {
		const count = this.u32();
		for (let i = 0; i < count; i++) {
			const child = this.node();
			if (child.type === "root") throw new Error("nested root in HTML DOM");
			child.parent = parent;
			parent.children[parent.children.length] = child as ChildNode;
		}
	}

	node(): ChildNode | Document {
		switch (this.u8()) {
			case BinKind.Root: {
				const doc = new Document();
				this.children(doc);

				return doc;
			}
			case BinKind.Text:
				return new Text(this.str());
			case BinKind.Comment:
				return new Comment(this.str());
			case BinKind.Directive: {
				const name = this.str();

				return new ProcessingInstruction(name, this.str());
			}
			case BinKind.CDATA: {
				const cdata = new CDATA();
				this.children(cdata);

				return cdata;
			}
			case BinKind.Tag: {
				const name = this.str();
				// no prototype, so an attribute called `__proto__` is just that
				const attribs: Record<string, string> = Object_create(null);
				const count = this.u32();
				for (let i = 0; i < count; i++) {
					const key = this.str();
					const value = this.str();
					// as htmlparser2: the first of a repeated attribute wins
					if (!(key in attribs)) attribs[key] = value;
				}
				const element = new Element(name, attribs);
				this.children(element);

				return element;
			}
			default:
				throw new Error("unknown node kind in HTML DOM");
		}
	}
}

/** `parseDocument` from the vendored htmlparser2, parsed by rem. */
export function zigParseDocument(
	html: string,
	opts: ZigHtmlParseOptions = {}
): Document {
	const root = new BinDomReader(zigHtmlParseToBin(html, opts)).node();
	if (root.type !== "root")
		throw new Error("HTML DOM does not start at a root");

	return root as Document;
}

// ---------------------------------------------------------------------------
// Zig Client Packages (parse-domain, set-cookie-parser, semver, deepmerge, codec)
// ---------------------------------------------------------------------------

export interface ZigParsedDomain {
	kind: number;
	registrable: string;
	subDomain: string;
	domain: string;
	publicSuffix: string;
}

export function zigRegistrableDomain(hostname: string): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(hostname);
		try {
			const res = rt.exports.sj_registrable_domain(ptr, len);
			if (res < 0) return hostname;

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigParseDomain(
	hostname: string,
	includePrivate = false
): ZigParsedDomain {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(hostname);
		try {
			const res = rt.exports.sj_parse_domain(ptr, len, includePrivate ? 1 : 0);
			if (res < 0) {
				return {
					kind: 0,
					registrable: hostname,
					subDomain: "",
					domain: "",
					publicSuffix: "",
				};
			}

			return JSON_parse(rt.readResultString()) as ZigParsedDomain;
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigIsLoopbackHost(hostname: string): boolean {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(hostname);
		try {
			return rt.exports.sj_is_loopback_host(ptr, len) !== 0;
		} finally {
			rt.free(ptr, len);
		}
	});
}

export interface ZigParsedCookie {
	name: string;
	value: string;
	expires?: string;
	maxAge?: number;
	domain?: string;
	path?: string;
	sameSite?: string;
	secure?: boolean;
	httpOnly?: boolean;
	partitioned?: boolean;
}

export function zigParseSetCookie(header: string): ZigParsedCookie | null {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(header);
		try {
			const res = rt.exports.sj_cookie_parse(ptr, len);
			if (res <= 0) return null;

			return JSON_parse(rt.readResultString()) as ZigParsedCookie;
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigSplitCookiesString(cookiesHeader: string): string[] {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(cookiesHeader);
		try {
			const res = rt.exports.sj_cookie_split(ptr, len);
			if (res <= 0) return [];

			return JSON_parse(rt.readResultString()) as string[];
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigSemverCompatible(expected: string, actual: string): boolean {
	return withRuntime((rt) => {
		const [ePtr, eLen] = rt.writeString(expected);
		const [aPtr, aLen] = rt.writeString(actual);
		try {
			return rt.exports.sj_semver_compatible(ePtr, eLen, aPtr, aLen) !== 0;
		} finally {
			rt.free(aPtr, aLen);
			rt.free(ePtr, eLen);
		}
	});
}

export function zigSemverSatisfies(version: string, range: string): boolean {
	return withRuntime((rt) => {
		const [vPtr, vLen] = rt.writeString(version);
		const [rPtr, rLen] = rt.writeString(range);
		try {
			return rt.exports.sj_semver_satisfies(vPtr, vLen, rPtr, rLen) !== 0;
		} finally {
			rt.free(rPtr, rLen);
			rt.free(vPtr, vLen);
		}
	});
}

export function zigDeepMergeJson(
	targetJson: string,
	sourceJson: string,
	strategy: "concat" | "replace" = "concat"
): string {
	return withRuntime((rt) => {
		const [tPtr, tLen] = rt.writeString(targetJson);
		const [sPtr, sLen] = rt.writeString(sourceJson);
		try {
			const res = rt.exports.sj_deepmerge_json(
				tPtr,
				tLen,
				sPtr,
				sLen,
				strategy === "replace" ? 1 : 0
			);
			if (res < 0) throw new Error("zig deepmerge failed");

			return rt.readResultString();
		} finally {
			rt.free(sPtr, sLen);
			rt.free(tPtr, tLen);
		}
	});
}

export function zigXorTransform(input: string): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(input);
		try {
			const res = rt.exports.sj_xor_transform(ptr, len);
			if (res < 0) return input;

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigPercentEncode(input: string): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(input);
		try {
			const res = rt.exports.sj_percent_encode(ptr, len);
			if (res < 0) return input;

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigPercentDecode(input: string): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(input);
		try {
			const res = rt.exports.sj_percent_decode(ptr, len);
			if (res < 0) return input;

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigBase64Encode(input: Uint8Array | string): string {
	return withRuntime((rt) => {
		const [ptr, len] =
			typeof input === "string" ? rt.writeString(input) : rt.writeBytes(input);
		try {
			const res = rt.exports.sj_base64_encode(ptr, len);
			if (res < 0) return "";

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigBase64Decode(input: string): Uint8Array {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(input);
		try {
			const res = rt.exports.sj_base64_decode(ptr, len);
			if (res < 0) throw new Error("zig base64 decode failed");

			return rt.readResultBytes();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export interface ZigDeclarativeRefresh {
	time: number;
	urlStart: number;
	urlEnd: number;
	url: string | null;
}

export function zigParseDeclarativeRefresh(
	input: string
): ZigDeclarativeRefresh | null {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(input);
		try {
			const res = rt.exports.sj_parse_refresh(ptr, len);
			if (res <= 0) return null;

			return JSON_parse(rt.readResultString()) as ZigDeclarativeRefresh;
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigRewriteSrcset(
	srcset: string,
	rewriteUrl: (url: string) => string
): string {
	return withRuntime((rt) => {
		const [ptr, len] = rt.writeString(srcset);
		try {
			const res = rt.withCallback(
				(_kind, url) => rewriteUrl(url),
				() => rt.exports.sj_rewrite_srcset(ptr, len)
			);
			if (res < 0) return srcset;

			return rt.readResultString();
		} finally {
			rt.free(ptr, len);
		}
	});
}

export function zigSniffEncoding(
	bytes: Uint8Array,
	contentType: string | null
): string {
	return withRuntime((rt) => {
		const sliceLen =
			(Function_call(TypedArray_prototype_byteLength, bytes) as number) > 2048
				? 2048
				: (Function_call(TypedArray_prototype_byteLength, bytes) as number);
		const [bPtr, bLen] = rt.writeBytes(TypedArray_subarray(bytes, 0, sliceLen));
		const [ctPtr, ctLen] = rt.writeString(contentType ?? "");
		try {
			const res = rt.exports.sj_sniff_encoding(bPtr, bLen, ctPtr, ctLen);
			if (res <= 0) return "UTF-8";

			return rt.readResultString();
		} finally {
			rt.free(ctPtr, ctLen);
			rt.free(bPtr, bLen);
		}
	});
}
