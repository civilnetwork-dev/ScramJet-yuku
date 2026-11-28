// thnank you node unblocker guy
import {
	JSON_parse,
	JSON_stringify,
	Number_isFinite,
	Object_keys,
	String_endsWith,
	String_startsWith,
	String_substring,
	String_toLowerCase,
	_Date,
	_Map,
} from "@/shared/snapshot";
import parse from "./set-cookie-parser";
import { isWasmReady } from "@zig/wasm";
import { zigParseDomain } from "@zig/packages";

function isIpHostname(host: string): boolean {
	return /^[\d.]+$/.test(host) || host.includes(":");
}

/**
 * RFC 6265bis §5.6 domain validation: the cookie Domain attribute must
 * domain-match `requestHost` and must not be a public suffix.
 */
function isValidCookieDomain(
	rawDomain: string,
	requestHost: string
): string | null {
	let domain = String_toLowerCase(rawDomain.trim());
	while (String_startsWith(domain, ".")) {
		domain = String_substring(domain, 1);
	}
	if (!domain) return null;

	const host = String_toLowerCase(requestHost);
	if (domain === host) return domain;

	// IP addresses can only be host-exact cookies
	if (isIpHostname(host) || isIpHostname(domain)) return null;

	// Must be a proper suffix of the request host
	if (!String_endsWith(host, "." + domain)) return null;

	// Reject public suffixes (e.g. `com`, `co.uk`, `github.io`)
	if (isWasmReady()) {
		const parsed = zigParseDomain(domain, false);
		if (parsed.domain === "" && parsed.publicSuffix !== "") {
			return null;
		}
	} else if (!domain.includes(".")) {
		return null;
	}

	return domain;
}

export type Cookie = {
	name: string;
	value: string;
	path?: string;
	expires?: number;
	maxAge?: number;
	domain?: string;
	hostOnly?: boolean;
	secure?: boolean;
	httpOnly?: boolean;
	sameSite?: string; // "strict"|"lax"|"none" or titlecase variants from parsers
	partitioned?: boolean;
};

export class CookieJar {
	private cookies: Record<string, Cookie> = {};
	// Index by domain (without leading dot)
	private byDomain: _Map<string, Cookie[]> = new _Map();

	private defaultPath(url: URL): string {
		const pathname = url.pathname;
		if (!pathname || !pathname.startsWith("/")) return "/";
		const lastSlash = pathname.lastIndexOf("/");
		if (lastSlash <= 0) return "/";
		return pathname.slice(0, lastSlash);
	}

	private pathMatches(requestPath: string, cookiePath: string): boolean {
		if (requestPath === cookiePath) return true;
		if (!requestPath.startsWith(cookiePath)) return false;
		if (cookiePath.endsWith("/")) return true;
		return requestPath.charAt(cookiePath.length) === "/";
	}

	private indexCookie(c: Cookie) {
		const key = c.domain!.slice(1);
		let bucket = this.byDomain.get(key);
		if (!bucket) {
			bucket = [];
			this.byDomain.set(key, bucket);
		}
		bucket.push(c);
	}

	private unindexCookie(c: Cookie) {
		const key = c.domain!.slice(1);
		const bucket = this.byDomain.get(key);
		if (!bucket) return;
		const i = bucket.indexOf(c);
		if (i >= 0) bucket.splice(i, 1);
		if (bucket.length === 0) this.byDomain.delete(key);
	}

	private removeById(id: string) {
		const prev = this.cookies[id];
		if (prev) this.unindexCookie(prev);
		delete this.cookies[id];
	}

	setCookies(cookieString: string, url: URL) {
		const parsedCookies = parse(cookieString);

		for (const parsedCookie of parsedCookies) {
			const lowerName = parsedCookie.name.toLowerCase();

			if (lowerName.startsWith("__secure-")) {
				if (!parsedCookie.secure) continue;
			} else if (lowerName.startsWith("__host-")) {
				if (!parsedCookie.secure) continue;
				if (parsedCookie.domain) continue;
				if (parsedCookie.path !== "/") continue;
			}

			// RFC 6265bis: SameSite=None cookies without the Secure attribute are rejected.
			if (
				parsedCookie.sameSite &&
				String_toLowerCase(parsedCookie.sameSite) === "none" &&
				!parsedCookie.secure
			) {
				continue;
			}

			let normalizedDomain: string | undefined;
			if (parsedCookie.domain) {
				const valid = isValidCookieDomain(
					String(parsedCookie.domain),
					url.hostname
				);
				if (valid === null) continue;
				normalizedDomain = valid;
			}

			const hostOnly = !normalizedDomain;
			const expiresTime = parsedCookie.expires?.getTime();
			const expires = Number_isFinite(expiresTime) ? expiresTime : undefined;
			const cookie: Cookie = {
				...parsedCookie,
				domain: normalizedDomain,
				hostOnly,
				expires,
			};

			if (!cookie.domain) cookie.domain = url.hostname;
			if (!cookie.domain.startsWith(".")) cookie.domain = "." + cookie.domain;
			if (!cookie.path || !cookie.path.startsWith("/")) {
				cookie.path = this.defaultPath(url);
			}
			if (!cookie.sameSite) cookie.sameSite = "lax";

			const id = `${cookie.domain}@${cookie.path}@${cookie.name}`;

			if (typeof cookie.maxAge === "number") {
				if (!Number_isFinite(cookie.maxAge)) {
					delete cookie.maxAge;
				} else if (cookie.maxAge <= 0) {
					this.removeById(id);
					continue;
				} else {
					cookie.expires = _Date.now() + cookie.maxAge * 1000;
				}
			}

			const prev = this.cookies[id];
			if (prev) this.unindexCookie(prev);
			this.cookies[id] = cookie;
			this.indexCookie(cookie);
		}
	}

	// SameSite enforcement context passed to getCookieList / getCookies.
	// "strict"     – same-site request; all cookies allowed
	// "lax"        – cross-site top-level GET/HEAD navigation; Strict blocked, Lax+None allowed
	// "cross-site" – cross-site subresource or non-GET navigation; only None allowed
	//
	// The cookies matching `url`, as the stored records. `getCookies` serializes
	// these for a Cookie header or `document.cookie`; the Cookie Store API needs
	// the attributes too, so the matching lives here and the two share it.
	getCookieList(
		url: URL,
		fromJs: boolean,
		sameSiteContext: "strict" | "lax" | "cross-site" = "strict"
	): Cookie[] {
		const now = _Date.now();
		const hostname = url.hostname;
		const pathname = url.pathname;
		const validCookies: Cookie[] = [];

		// Walk the hostname's domain suffix chain
		let key: string | undefined = hostname;
		while (key !== undefined) {
			const bucket = this.byDomain.get(key);
			if (bucket) {
				for (const cookie of bucket) {
					if (cookie.expires !== undefined && cookie.expires < now) continue;

					if (cookie.hostOnly && key !== hostname) continue;

					// Scramjet proxies all origins as HTTPS (including those served over HTTP),
					// so we don't enforce the Secure attribute based on protocol here.
					// if (cookie.secure && url.protocol !== "https:") continue;
					if (cookie.httpOnly && fromJs) continue;
					if (!this.pathMatches(pathname, cookie.path!)) continue;

					// SameSite enforcement — compare case-insensitively since parsers may
					// return "Strict"/"Lax"/"None" (titlecase) or "strict"/"lax"/"none".
					const cs = (cookie.sameSite ?? "lax").toLowerCase();
					if (sameSiteContext === "cross-site") {
						// Only SameSite=None cookies are sent cross-site
						if (cs !== "none") continue;
					} else if (sameSiteContext === "lax") {
						// Lax top-level navigation: block Strict, allow Lax and None
						if (cs === "strict") continue;
					}
					// "strict" context: all cookies allowed (no filtering)

					validCookies.push(cookie);
				}
			}
			const dot = key.indexOf(".");
			key = dot === -1 ? undefined : key.slice(dot + 1);
		}

		return validCookies;
	}

	getCookies(
		url: URL,
		fromJs: boolean,
		sameSiteContext: "strict" | "lax" | "cross-site" = "strict"
	): string {
		return this.getCookieList(url, fromJs, sameSiteContext)
			.map((cookie) =>
				cookie.name ? `${cookie.name}=${cookie.value}` : cookie.value
			)
			.join("; ");
	}

	load(cookies: string | Record<string, Cookie>) {
		if (typeof cookies === "object") {
			dbg.error("CookieJar.load was handed an object, not a serialized jar");
			return;
		}
		const parsed: Record<string, Cookie> = JSON_parse(cookies);
		this.cookies = {};
		this.byDomain.clear();
		const ids = Object_keys(parsed);
		for (let i = 0; i < ids.length; i++) {
			const id = ids[i];
			const c = parsed[id];
			if (typeof c.expires === "string") {
				const t = _Date.parse(c.expires as unknown as string);
				c.expires = Number_isFinite(t) ? t : undefined;
			}
			this.cookies[id] = c;
			this.indexCookie(c);
		}
	}

	clear() {
		this.cookies = {};
		this.byDomain.clear();
	}

	dump(): string {
		return JSON_stringify(this.cookies);
	}
}
