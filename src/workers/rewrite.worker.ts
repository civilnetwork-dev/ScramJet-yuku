/// <reference lib="WebWorker" />
/**
 * Dedicated off-main-thread rewrite worker.
 *
 * Receives the single pre-compiled `WebAssembly.Module` from `Controller`
 * once, instantiates its own linear memory lazily, and processes large JS/CSS
 * rewrites concurrently across CPU cores with zero-copy ArrayBuffer transfer.
 */
import { setWasmModule } from "@zig/wasm";
import { zigRewriteCss, zigRewriteJs } from "@zig/packages";

type InitMessage = {
	type: "init";
	module: WebAssembly.Module;
};

type JsRewriteMessage = {
	type: "js";
	id: number;
	cfgJson: Record<string, unknown>;
	js: ArrayBuffer;
	baseHref: string;
	sourceUrl: string;
	isModule: boolean;
	initiatorOrigin: string;
	codecKind: "encodeURIComponent" | "xor";
};

type CssRewriteMessage = {
	type: "css";
	id: number;
	css: string;
	baseHref: string;
	originHref: string;
	initiatorOrigin: string;
	prefixHref: string;
	codecKind: "encodeURIComponent" | "xor";
};

type WorkerMessage = InitMessage | JsRewriteMessage | CssRewriteMessage;

function escapeJsString(s: string): string {
	let out = "";
	for (let i = 0; i < s.length; i++) {
		const c = s[i];
		if (c === "\\") out += "\\\\";
		else if (c === '"') out += '\\"';
		else if (c === "'") out += "\\'";
		else if (c === "\n") out += "\\n";
		else if (c === "\r") out += "\\r";
		else if (c === "\u2028") out += "\\u2028";
		else if (c === "\u2029") out += "\\u2029";
		else out += c;
	}
	return out;
}

function xorEncode(str: string): string {
	let out = "";
	for (let i = 0; i < str.length; i++) {
		out += (i & 1) === 1 ? String.fromCharCode(str.charCodeAt(i) ^ 2) : str[i];
	}
	return encodeURIComponent(out);
}

function encodeCodec(url: string, kind: "encodeURIComponent" | "xor"): string {
	if (!url) return url;
	return kind === "xor" ? xorEncode(url) : encodeURIComponent(url);
}

function encodeImport(
	specifier: string,
	isModule: boolean,
	baseHref: string,
	initiatorOrigin: string,
	codecKind: "encodeURIComponent" | "xor"
): string {
	const url = new URL(specifier, baseHref).href;
	const hash = url.indexOf("#");
	const withoutFragment = hash < 0 ? url : url.slice(0, hash);
	const fragment = hash < 0 ? "" : url.slice(hash);

	let rewritten = encodeCodec(withoutFragment, codecKind);
	if (isModule) {
		rewritten +=
			"?%24module=module&%24io=" + encodeURIComponent(initiatorOrigin);
	}
	return rewritten + escapeJsString(fragment);
}

function rewriteCssUrl(
	raw: string,
	baseHref: string,
	originHref: string,
	initiatorOrigin: string,
	prefixHref: string,
	codecKind: "encodeURIComponent" | "xor"
): string {
	if (
		raw.startsWith("data:") ||
		raw.startsWith("blob:") ||
		raw.startsWith("mailto:") ||
		raw.startsWith("about:") ||
		raw.startsWith("javascript:")
	) {
		return raw.startsWith("data:") || raw.startsWith("blob:")
			? prefixHref + raw
			: raw;
	}
	let resolved: URL;
	try {
		resolved = new URL(raw, baseHref);
	} catch {
		return raw;
	}
	if (resolved.protocol !== "http:" && resolved.protocol !== "https:") {
		return raw;
	}
	const hashIdx = resolved.href.indexOf("#");
	const withoutHash =
		hashIdx < 0 ? resolved.href : resolved.href.slice(0, hashIdx);
	const fragment = hashIdx < 0 ? "" : resolved.href.slice(hashIdx);
	const sourceOrigin = new URL(originHref).origin;
	const init = initiatorOrigin || sourceOrigin;
	let params = "";
	if (init && init !== new URL(prefixHref).origin) {
		params = "?%24io=" + encodeURIComponent(init);
		if (sourceOrigin !== init) {
			params += "&%24ro=" + encodeURIComponent(sourceOrigin);
		}
	}
	return prefixHref + encodeCodec(withoutHash, codecKind) + params + fragment;
}

self.onmessage = (ev: MessageEvent<WorkerMessage>) => {
	const msg = ev.data;
	if (msg.type === "init") {
		setWasmModule(msg.module);
		self.postMessage({ type: "ready" });
		return;
	}

	if (msg.type === "js") {
		try {
			const input = new Uint8Array(msg.js);
			const out = zigRewriteJs(
				msg.cfgJson,
				input,
				msg.baseHref,
				msg.sourceUrl,
				msg.isModule,
				(specifier, mod) =>
					encodeImport(
						specifier,
						mod,
						msg.baseHref,
						msg.initiatorOrigin,
						msg.codecKind
					)
			);
			const buf =
				out.js.byteOffset === 0 &&
				out.js.byteLength === out.js.buffer.byteLength
					? (out.js.buffer as ArrayBuffer)
					: out.js.slice().buffer;
			self.postMessage(
				{ type: "result", id: msg.id, ok: true, js: buf, errors: out.errors },
				[buf]
			);
		} catch (err) {
			self.postMessage({
				type: "result",
				id: msg.id,
				ok: false,
				error: err instanceof Error ? err.message : String(err),
			});
		}
		return;
	}

	if (msg.type === "css") {
		try {
			const css = zigRewriteCss(msg.css, (url) =>
				rewriteCssUrl(
					url,
					msg.baseHref,
					msg.originHref,
					msg.initiatorOrigin,
					msg.prefixHref,
					msg.codecKind
				)
			);
			self.postMessage({ type: "result", id: msg.id, ok: true, css });
		} catch (err) {
			self.postMessage({
				type: "result",
				id: msg.id,
				ok: false,
				error: err instanceof Error ? err.message : String(err),
			});
		}
	}
};
