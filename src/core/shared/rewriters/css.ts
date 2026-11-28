import { URLMeta, rewriteUrl, unrewriteUrl } from "@rewriters/url";
import { ScramjetContext } from "@/shared";
import { RegExp_exec, String } from "@/shared/snapshot";
import {
	zigRewriteCss,
	zigTransformCss,
	zigUnrewriteCss,
	type ZigCssTransformOptions,
} from "@zig/packages";

export function rewriteCss(
	css: string,
	context: ScramjetContext,
	meta: URLMeta
) {
	css = String(css);
	if (!cssMayHoldUrl(css)) return css;

	return zigRewriteCss(css, (url) => rewriteUrl(url, context, meta));
}

export function unrewriteCss(css: string, context: ScramjetContext) {
	css = String(css);
	if (!cssMayHoldUrl(css)) return css;

	return zigUnrewriteCss(css, (url) => unrewriteUrl(url, context));
}

/**
 * Whether `css` has anything the rewrite would change: a `url(`, an
 * `@import`, or an `image-set(`, whose bare strings are image URLs. Most of
 * what goes through here - an animation's `transform`, a `--var` - has none,
 * and this is far cheaper than a call into the rewriter. zss makes the same
 * check before tokenizing.
 *
 * The rewrite itself is zss's (`zig/packages/rewriters/zss/src/rewriter.zig`):
 * it tokenizes the stylesheet, so a `url(` in a comment or in a string like
 * `content: "url(x)"` is left as written, and a fragment-only `url(#clip)` -
 * a reference into the document - is never resolved.
 */
const mayHoldUrl = /url\(|@import|image-set\(/i;

export function cssMayHoldUrl(css: string): boolean {
	return RegExp_exec(mayHoldUrl, css) !== null;
}

export type CssTransformOptions = ZigCssTransformOptions;

/**
 * zss's lightningcss-compatible transform: minify, lower modern syntax
 * (nesting, `oklch()`, ...) for the browser targets given, CSS modules.
 * Not part of the URL rewrite; there for embedders that want the toolchain.
 */
export function transformCss(
	css: string,
	options: CssTransformOptions = {}
): string {
	return zigTransformCss(String(css), options);
}
