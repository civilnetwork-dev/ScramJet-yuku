import { flagEnabled, ScramjetContext } from "@/shared";
import { URLMeta } from "@rewriters/url";

import { zigRewriteJs, type ZigJsRewriteOutput } from "@zig/packages";
import {
	TextDecoder_decode,
	Crypto_getRandomValues,
	_Uint8Array,
	_URL,
	Object_keys,
	Performance_now,
	String_indexOf,
	String_slice,
	encodeURIComponent,
} from "../snapshot";
import { incumbencyMode } from "@/shared/incumbency";
import type { ScramjetClient } from "@client/index";
import { registerRewrites } from "@client/shared/sourcemaps";

// eslint-disable-next-line scramjet-core/no-globals
Error.stackTraceLimit = 50;

/** A private PST registration ID, generated independently for each rewrite. */
const SCRIPT_ID_BYTES = 16;
const HEX = "0123456789abcdef";

function genScriptId(): string {
	const bytes = Crypto_getRandomValues(new _Uint8Array(SCRIPT_ID_BYTES));
	let id = "";
	for (let i = 0; i < SCRIPT_ID_BYTES; i++) {
		id += HEX[bytes[i] >> 4] + HEX[bytes[i] & 0xf];
	}
	return id;
}

/** The tag a rewrite stamps into its functions' scramtags: 11 hex digits. */
function genScramtag(): string {
	const bytes = Crypto_getRandomValues(new _Uint8Array(11));
	let tag = "";
	for (let i = 0; i < 11; i++) tag += HEX[bytes[i] & 0xf];

	return tag;
}

/** `s` escaped to go between the quotes of a JS string literal of either kind. */
function escapeJsString(s: string): string {
	let out = "";
	for (let i = 0; i < s.length; i++) {
		const c = s[i];
		if (c === "\\") out += "\\\\";
		else if (c === '"') out += '\\"';
		else if (c === "'") out += "\\'";
		else if (c === "\n") out += "\\n";
		else if (c === "\r") out += "\\r";
		else if (c === " ") out += "\\u2028";
		else if (c === " ") out += "\\u2029";
		else out += c;
	}

	return out;
}

/**
 * What an import's specifier is rewritten to, after the prefix: the URL it
 * resolves to, encoded, with the module markers `rewriteUrl` puts on a
 * module and the fragment it was written with.
 */
function encodeImport(
	specifier: string,
	module: boolean,
	context: ScramjetContext,
	meta: URLMeta,
	initiatorOrigin: string
): string {
	const url = new _URL(specifier, meta.base.href).href;
	// the fragment goes after the query, as it was written, the same way
	// `rewriteUrl` puts it - so `import "./m.js#a"` and `import("./m.js#a")`
	// load the one module, as they do natively. The serializer percent-encodes
	// every other `#`, so the first is the delimiter
	const hash = String_indexOf(url, "#");
	const withoutFragment = hash < 0 ? url : String_slice(url, 0, hash);
	const fragment = hash < 0 ? "" : String_slice(url, hash);

	let rewritten = context.interface.codecEncode(withoutFragment);
	if (module) {
		// `$io` as `rewriteUrl` stamps it on a module: the document's or
		// worker's origin, whichever module imports it, so a module's URL is
		// the same from every importer and from the import map
		rewritten +=
			"?%24module=module&%24io=" + encodeURIComponent(initiatorOrigin);
	}

	// back inside the string literal it came out of. The fragment
	// percent-encode set covers `"`, line terminators and everything outside
	// ASCII, but leaves `\` and `'`
	return rewritten + escapeJsString(fragment);
}

type RewriterResult = {
	js: string | Uint8Array;
	map: Uint8Array | null;
	tag: string;
	errors: string[];
};
function rewriteJsWasm(
	input: string | Uint8Array,
	source: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule: boolean,
	inlineSourcemap: boolean,
	handlerPrelude = ""
): RewriterResult {
	const flagsobj = {};
	for (const flag of Object_keys(context.config.flags)) {
		flagsobj[flag] = flagEnabled(flag as any, context);
	}
	// the one flag that is not a boolean, and the rewriter wants the mode this
	// engine can actually do rather than the one that was configured
	flagsobj["incumbency"] = incumbencyMode(context);
	flagsobj["inlineSourcemap"] = inlineSourcemap;
	flagsobj["scriptId"] = genScriptId();
	// the module's imports are the document's or worker's requests: its own
	// origin, not that of a <base> it may have, nor of the module itself
	const initiatorOrigin = meta.initiatorOrigin ?? meta.origin.origin;
	flagsobj["initiatorOrigin"] = initiatorOrigin;
	flagsobj["handlerPrelude"] = handlerPrelude;
	flagsobj["sourcetag"] = genScramtag();

	const before = Performance_now();
	// the rewriter takes its config and flags as one object
	const out: ZigJsRewriteOutput = zigRewriteJs(
		{
			...context.config.globals,
			prefix: context.prefix.pathname,
			...flagsobj,
		},
		input,
		meta.base.href,
		source || "(unknown)",
		isModule,
		(specifier, module) =>
			encodeImport(specifier, module, context, meta, initiatorOrigin)
	);
	if (flagEnabled("rewriterLogs", context)) {
		dbg.time(meta, before, `yuku rewrite for "${source || "(unknown)"}"`);
	}

	const { js, map, scramtag, errors } = out;

	return {
		js: typeof input === "string" ? TextDecoder_decode(js) : js,
		tag: scramtag,
		map,
		errors,
	};
}

export function rewriteJsInner(
	js: string | Uint8Array,
	url: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule = false
) {
	return rewriteJsWasm(js, url, context, meta, isModule, true);
}

export function rewriteJs(
	js: string,
	url: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule?: boolean,
	client?: ScramjetClient,
	handlerPrelude?: string
): string;
export function rewriteJs(
	js: Uint8Array,
	url: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule?: boolean,
	client?: ScramjetClient,
	handlerPrelude?: string
): Uint8Array;
export function rewriteJs(
	js: string | Uint8Array,
	url: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule?: boolean,
	client?: ScramjetClient,
	handlerPrelude?: string
): string | Uint8Array;
export function rewriteJs(
	js: string | Uint8Array,
	url: string | null,
	context: ScramjetContext,
	meta: URLMeta,
	isModule = false,
	/**
	 * The client rewriting the script, when a client is. It is handed the
	 * sourcemap directly. Without one - the service worker, or code shared
	 * with it - the map goes in the script's prelude, and the script hands it
	 * to its client itself when it runs.
	 */
	client?: ScramjetClient,
	/** see {@link eventHandlerPrelude} */
	handlerPrelude = ""
): string | Uint8Array {
	try {
		const res = rewriteJsWasm(
			js,
			url,
			context,
			meta,
			isModule,
			!client,
			handlerPrelude
		);

		if (client && flagEnabled("sourcemaps", context)) {
			registerRewrites(client, res.map, res.tag);
		}

		if (flagEnabled("rewriterLogs", context)) {
			for (const error of res.errors) {
				dbg.error("yuku parse error", error);
			}
		}

		return res.js;
	} catch (err) {
		dbg.warn(
			"failed rewriting js for",
			url || "(unknown)",
			err.message,
			typeof js !== "string" ? TextDecoder_decode(js) : js
		);
		if (flagEnabled("allowInvalidJs", context)) {
			return js;
		} else {
			throw err;
		}
	}
}
