import { BareResponse } from "@mercuryworkshop/proxy-transports";
import {
	BodyType,
	ScramjetFetchHandler,
	ScramjetFetchParsed,
	ScramjetFetchRequest,
} from ".";
import {
	flagEnabled,
	isHtmlMimeType,
	isJavascriptMimeType,
	rewriteCss,
	rewriteHtml,
	rewriteJs,
	rewriteWorkers,
} from "@/shared";
import { sniffEncoding } from "@/shared/sniffEncoding";
import { documentReferrer } from "./headers";
import {
	TextDecoder_decode,
	_TextDecoder,
	_Uint8Array,
} from "@/shared/snapshot";

export async function rewriteBody(
	handler: ScramjetFetchHandler,
	request: ScramjetFetchRequest,
	parsed: ScramjetFetchParsed,
	response: BareResponse
): Promise<BodyType> {
	switch (parsed.destination) {
		case "iframe":
		case "document":
			if (isHtmlMimeType(response.headers.get("content-type") ?? "")) {
				const buf = await response.arrayBuffer();
				const bytes = new _Uint8Array(buf);
				const encoding = sniffEncoding(
					bytes,
					response.headers.get("content-type")
				);
				const htmlContent = new _TextDecoder(encoding).decode(bytes);

				return rewriteHtml(htmlContent, handler.context, parsed.meta, {
					loadScripts: true,
					inline: true,
					source: parsed.url.href,
					headers: response.rawHeaders,
					referrer: documentReferrer(parsed),
				});
			} else {
				return response.body;
			}
		case "script": {
			// do not attempt to rewrite a 404 response
			if (response.ok) {
				const ct = response.headers.get("content-type");
				// don't rewrite invalid module scripts when the server declares a non-JS type
				if (parsed.isModule && ct && !isJavascriptMimeType(ct)) {
					return response.body;
				}

				const rawBytes = new _Uint8Array(await response.arrayBuffer());
				let rewritten: string | Uint8Array;
				const offloaded = handler.rewriteJsAsync?.(
					rawBytes,
					response.url,
					parsed.meta,
					parsed.isModule
				);
				if (offloaded) {
					try {
						rewritten = await offloaded;
					} catch {
						rewritten = rewriteJs(
							rawBytes,
							response.url,
							handler.context,
							parsed.meta,
							parsed.isModule
						);
					}
				} else {
					rewritten = rewriteJs(
						rawBytes,
						response.url,
						handler.context,
						parsed.meta,
						parsed.isModule
					);
				}

				if (flagEnabled("debugSourceURL", handler.context)) {
					const text =
						typeof rewritten === "string"
							? rewritten
							: TextDecoder_decode(rewritten);
					return `${text}\n//# sourceURL=${parsed.url.href}`;
				}

				if (typeof rewritten === "string") return rewritten;
				// Return an exact ArrayBuffer so Controller -> SW MessagePort transfers zero-copy
				return rewritten.byteOffset === 0 &&
					rewritten.byteLength === rewritten.buffer.byteLength
					? (rewritten.buffer as ArrayBuffer)
					: (rewritten.slice().buffer as ArrayBuffer);
			}
			return response.body;
		}
		case "style": {
			const cssText = await response.text();
			const offloaded = handler.rewriteCssAsync?.(cssText, parsed.meta);
			if (offloaded) {
				try {
					return await offloaded;
				} catch {
					// fall back to inline rewrite
				}
			}
			return rewriteCss(cssText, handler.context, parsed.meta);
		}
		case "sharedworker":
		case "worker":
			return rewriteWorkers(
				new _Uint8Array(await response.arrayBuffer()),
				response.url,
				handler.context,
				parsed.meta,
				parsed.isModule
			);
		default:
			return response.body;
	}
}
