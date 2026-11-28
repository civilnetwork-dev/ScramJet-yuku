//! Blazing-fast ScramJet CSS URL Rewriter & Unrewriter powered by ZSS Syntax Level 3 Tokenizer.
//!
//! Zero regexes: uses a fast ASCII pre-scan and spec-compliant CSS tokenization so
//! `url(...)`, `@import "..."`, `image-set("..." 1x, ...)`, `-webkit-image-set(...)`,
//! and `@font-face src` are rewritten accurately while comments and non-URL strings
//! (e.g. `content: "url(foo)"`) are NEVER corrupted and `#fragment` local URLs are preserved.

const std = @import("std");
const zss = @import("zss.zig");
const syntax = zss.syntax;
const SourceCode = syntax.SourceCode;
const Tokenizer = syntax.Tokenizer;
const Token = syntax.Token;

pub const UrlRewriteFn = struct {
    ctx: *anyopaque,
    rewrite: *const fn (
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        raw_url: []const u8,
        out: *std.ArrayList(u8),
    ) anyerror!void,
};

/// Fast pre-scan: returns true only if `css` may contain a `url(`, `@import`, or `image-set(`
/// (case-insensitive). Most inline style strings (`transform`, `--var`, colors) exit here in nanoseconds.
pub fn cssMayHoldUrl(css: []const u8) bool {
    if (css.len < 4) return false;
    var i: usize = 0;
    while (i < css.len) : (i += 1) {
        const c = css[i];
        switch (c) {
            'u', 'U' => {
                if (i + 4 <= css.len and
                    (css[i + 1] == 'r' or css[i + 1] == 'R') and
                    (css[i + 2] == 'l' or css[i + 2] == 'L') and
                    css[i + 3] == '(')
                {
                    return true;
                }
            },
            '@' => {
                if (i + 7 <= css.len and std.ascii.eqlIgnoreCase(css[i + 1 .. i + 7], "import")) {
                    return true;
                }
            },
            'i', 'I' => {
                if (i + 10 <= css.len and std.ascii.eqlIgnoreCase(css[i .. i + 10], "image-set(")) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

/// CSS Values 4 §4.5.1: local `#fragment` URLs reference elements in the current document
/// (SVG clip-path, filter, mask, gradient) and MUST NOT be resolved/rewritten.
pub inline fn isFragmentOnly(raw_url: []const u8) bool {
    const trimmed = std.mem.trim(u8, raw_url, " \t\r\n\x0c");
    return trimmed.len > 0 and trimmed[0] == '#';
}

/// Whether `url` can go back into a `url(...)` without quotes: CSS Syntax 3
/// §4.3.6 ends an unquoted URL at whitespace and rejects quotes, `(`,
/// backslashes and non-printables in one.
fn isSafeUnquotedUrl(url: []const u8) bool {
    for (url) |c| {
        switch (c) {
            '"', '\'', '(', ')', '\\', ' ', '\t', '\n', '\r', 0x0c, 0x7f => return false,
            else => if (c < 0x20) return false,
        }
    }
    return true;
}

fn writeQuotedCssString(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8, quote: u8) std.mem.Allocator.Error!void {
    try out.append(allocator, quote);
    for (text) |c| {
        if (c == quote or c == '\\') {
            try out.append(allocator, '\\');
        } else if (c == '\n') {
            try out.appendSlice(allocator, "\\a ");
            continue;
        }
        try out.append(allocator, c);
    }
    try out.append(allocator, quote);
}

/// Rewrites (or unrewrites, depending on the supplied callback) all CSS resource URLs in `css`
/// using ZSS's CSS Syntax Level 3 tokenizer.
pub fn rewriteCss(
    allocator: std.mem.Allocator,
    css: []const u8,
    cb: UrlRewriteFn,
) ![]u8 {
    if (!cssMayHoldUrl(css)) {
        return allocator.dupe(u8, css);
    }

    const source_code = SourceCode.init(css) catch return allocator.dupe(u8, css);
    var tokenizer = Tokenizer.init(source_code);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, css.len + 64);

    var url_scratch: std.ArrayList(u8) = .empty;
    defer url_scratch.deinit(allocator);

    var copy_from: usize = 0;

    // Context tracking:
    // - `expect_import_target`: right after `@import`, rewrite the first `<string-token>`
    // - `image_set_depth`: inside `image-set(...)` / `-webkit-image-set(...)` at paren depth `image_set_depth`
    //   where bare `<string-token>` arguments are image URLs (CSS Images 4 §2.2)
    var expect_import_target = false;
    // `@namespace prefix url(...)` names a namespace, which is never fetched:
    // rewritten, `svg|rect` would no longer match a single SVG element
    var in_namespace_rule = false;
    var paren_depth: u32 = 0;
    var image_set_depth: ?u32 = null;

    while (true) {
        const tok_start = tokenizer.location;
        const pair = tokenizer.next() catch {
            // Invalid UTF-8: copy remainder verbatim so pages with bad bytes never crash
            break;
        } orelse break;
        const token = pair[0];
        const tok_end = tokenizer.location;

        switch (token) {
            .token_whitespace, .token_comments => {},

            .token_at_keyword => |ar| {
                expect_import_target = (ar == .import);
                in_namespace_rule = (ar == .namespace);
            },

            .token_semicolon, .token_left_curly, .token_right_curly => {
                expect_import_target = false;
                in_namespace_rule = false;
            },

            .token_url => {
                // Unquoted `url(foo.png)` -> extract decoded URL and replace
                expect_import_target = false;
                if (in_namespace_rule) continue;
                const raw_url = try source_code.copyUrl(@enumFromInt(tok_start), .{ .allocator = allocator });
                defer allocator.free(raw_url);

                const trimmed = std.mem.trim(u8, raw_url, " \t\r\n\x0c");
                if (trimmed.len > 0 and !isFragmentOnly(trimmed)) {
                    try out.appendSlice(allocator, css[copy_from..tok_start]);
                    url_scratch.clearRetainingCapacity();
                    try cb.rewrite(cb.ctx, allocator, trimmed, &url_scratch);
                    // the function name as written, `URL(` included, unless
                    // it was spelt with escapes
                    const name = css[tok_start..@min(tok_start + 4, css.len)];
                    try out.appendSlice(allocator, if (std.ascii.eqlIgnoreCase(name, "url(")) name else "url(");
                    // unquoted as it came, so CSS text the page reads back is
                    // what it wrote once unrewritten; quoted only when the
                    // rewritten URL can't go without
                    if (isSafeUnquotedUrl(url_scratch.items)) {
                        try out.appendSlice(allocator, url_scratch.items);
                    } else {
                        try writeQuotedCssString(allocator, &out, url_scratch.items, '"');
                    }
                    try out.append(allocator, ')');
                    copy_from = tok_end;
                }
            },

            .token_function => {
                paren_depth += 1;
                const fn_slice = css[tok_start..tok_end]; // includes trailing `(`
                const fn_name = if (fn_slice.len > 0) fn_slice[0 .. fn_slice.len - 1] else "";

                if (std.ascii.eqlIgnoreCase(fn_name, "url")) {
                    expect_import_target = false;
                    // Quoted `url("foo.png")` or `url('foo.png')`: peek next non-space token
                    while (true) {
                        const arg_start = tokenizer.location;
                        const next_pair = (tokenizer.next() catch break) orelse break;
                        const arg_tok = next_pair[0];
                        const arg_end = tokenizer.location;
                        switch (arg_tok) {
                            .token_whitespace, .token_comments => continue,
                            .token_string => {
                                const raw_url = try source_code.copyString(@enumFromInt(arg_start), .{ .allocator = allocator });
                                defer allocator.free(raw_url);
                                const trimmed = std.mem.trim(u8, raw_url, " \t\r\n\x0c");
                                if (trimmed.len > 0 and !isFragmentOnly(trimmed)) {
                                    const quote = css[arg_start];
                                    try out.appendSlice(allocator, css[copy_from..arg_start]);
                                    url_scratch.clearRetainingCapacity();
                                    try cb.rewrite(cb.ctx, allocator, trimmed, &url_scratch);
                                    try writeQuotedCssString(allocator, &out, url_scratch.items, quote);
                                    copy_from = arg_end;
                                }
                                break;
                            },
                            .token_right_paren => {
                                paren_depth -|= 1;
                                break;
                            },
                            else => break,
                        }
                    }
                } else if (std.ascii.eqlIgnoreCase(fn_name, "image-set") or
                    std.ascii.eqlIgnoreCase(fn_name, "-webkit-image-set"))
                {
                    if (image_set_depth == null) image_set_depth = paren_depth;
                } else {
                    expect_import_target = false;
                }
            },

            .token_left_paren => {
                paren_depth += 1;
                expect_import_target = false;
            },

            .token_right_paren => {
                if (image_set_depth) |d| {
                    if (paren_depth == d) image_set_depth = null;
                }
                paren_depth -|= 1;
            },

            .token_string => {
                const in_image_set = (image_set_depth != null and paren_depth == image_set_depth.?);
                if (expect_import_target or in_image_set) {
                    expect_import_target = false;
                    const raw_url = try source_code.copyString(@enumFromInt(tok_start), .{ .allocator = allocator });
                    defer allocator.free(raw_url);
                    const trimmed = std.mem.trim(u8, raw_url, " \t\r\n\x0c");
                    if (trimmed.len > 0 and !isFragmentOnly(trimmed)) {
                        const quote = css[tok_start];
                        try out.appendSlice(allocator, css[copy_from..tok_start]);
                        url_scratch.clearRetainingCapacity();
                        try cb.rewrite(cb.ctx, allocator, trimmed, &url_scratch);
                        try writeQuotedCssString(allocator, &out, url_scratch.items, quote);
                        copy_from = tok_end;
                    }
                }
            },

            else => {
                expect_import_target = false;
            },
        }
    }

    try out.appendSlice(allocator, css[copy_from..]);
    return out.toOwnedSlice(allocator);
}

/// Alias for semantic clarity when reversing proxied CSS URLs back to origin URLs.
pub const unrewriteCss = rewriteCss;

test "ScramJet CSS rewriter handles url(), @import, image-set(), #fragments, and ignores comments/strings" {
    const allocator = std.testing.allocator;
    const Mock = struct {
        fn rw(_: *anyopaque, a: std.mem.Allocator, url: []const u8, out: *std.ArrayList(u8)) anyerror!void {
            try out.appendSlice(a, "/proxy/");
            try out.appendSlice(a, url);
        }
    };
    var dummy: u8 = 0;
    const cb: UrlRewriteFn = .{ .ctx = &dummy, .rewrite = Mock.rw };

    const input =
        \\@import "base.css" layer(base);
        \\@import URL('theme.css') screen;
        \\/* url(commented.png) @import "ignored.css" */
        \\.a {
        \\  background: url(hero.png), URL("bg.webp");
        \\  mask: url(#clip-shape);
        \\  content: "url(literal.png)";
        \\  background-image: image-set("hi.avif" 2x, url("lo.png") 1x);
        \\}
    ;
    const rewritten = try rewriteCss(allocator, input, cb);
    defer allocator.free(rewritten);

    try std.testing.expect(std.mem.find(u8, rewritten, "@import \"/proxy/base.css\" layer(base);") != null);
    try std.testing.expect(std.mem.find(u8, rewritten, "@import URL('/proxy/theme.css') screen;") != null);
    // Comments and content strings untouched
    try std.testing.expect(std.mem.find(u8, rewritten, "/* url(commented.png) @import \"ignored.css\" */") != null);
    try std.testing.expect(std.mem.find(u8, rewritten, "content: \"url(literal.png)\";") != null);
    // Unquoted + quoted urls rewritten, each keeping how it was written
    try std.testing.expect(std.mem.find(u8, rewritten, "url(/proxy/hero.png)") != null);
    try std.testing.expect(std.mem.find(u8, rewritten, "URL(\"/proxy/bg.webp\")") != null);
    // Fragment-only local SVG URL preserved
    try std.testing.expect(std.mem.find(u8, rewritten, "mask: url(#clip-shape);") != null);
    // CSS Images 4 image-set() bare string + url() both rewritten!
    try std.testing.expect(std.mem.find(u8, rewritten, "image-set(\"/proxy/hi.avif\" 2x, url(\"/proxy/lo.png\") 1x)") != null);

    // A namespace is a name, not a fetch
    const ns = try rewriteCss(allocator, "@namespace svg url(http://www.w3.org/2000/svg); a{b:url(c)}", cb);
    defer allocator.free(ns);
    try std.testing.expectEqualStrings("@namespace svg url(http://www.w3.org/2000/svg); a{b:url(/proxy/c)}", ns);

    // A rewritten URL that can't go unquoted is quoted
    const sp = try rewriteCss(allocator, "a{b:url(c%20d)}", .{ .ctx = &dummy, .rewrite = struct {
        fn rw(_: *anyopaque, a: std.mem.Allocator, _: []const u8, out: *std.ArrayList(u8)) anyerror!void {
            try out.appendSlice(a, "/p/a b");
        }
    }.rw });
    defer allocator.free(sp);
    try std.testing.expectEqualStrings("a{b:url(\"/p/a b\")}", sp);

    // Fast path rejects plain CSS with no URLs
    try std.testing.expect(!cssMayHoldUrl("transform: translate3d(10px, 20px, 0); color: red;"));
    try std.testing.expect(cssMayHoldUrl("background: URL(x.png)"));
    try std.testing.expect(cssMayHoldUrl("@IMPORT 'a.css';"));
}
