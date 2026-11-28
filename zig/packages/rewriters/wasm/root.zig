//! Unified ScramJet-Yuku WebAssembly ABI (`dist/scramjet.wasm`).
//!
//! Zero-overhead raw linear-memory exports bundling:
//!   - Yuku JS rewriter & sourcemap engine (`rewriters/js`)
//!   - ZSS Snapshot 2026 / lightningcss-parity CSS engine & URL rewriter (`rewriters/zss`)
//!   - Rem, the htmlparser2-parity HTML/XML parser (`rewriters/rem`), which
//!     hands the rewriter its DOM in a compact binary encoding
//!   - Zig client packages: `parse-domain`, `set-cookie-parser`, `semver`,
//!     `deepmerge`, and `codec` (SIMD XOR, percent/base64, refresh, srcset,
//!     WHATWG encoding sniffer)

const std = @import("std");
const builtin = @import("builtin");

const js_rewriter = @import("js_rewriter");
const zss = @import("zss");
const rem = @import("rem");
const parse_domain = @import("parse_domain");
const set_cookie = @import("set_cookie");
const semver = @import("semver");
const deepmerge = @import("deepmerge");
const codec = @import("codec");

const is_wasm = builtin.cpu.arch == .wasm32 or builtin.cpu.arch == .wasm64;
const wasm_alloc: std.mem.Allocator = if (is_wasm) std.heap.wasm_allocator else std.heap.page_allocator;

// Host import callback for JS custom codecs / URL resolution
// kind: 0 = codecEncode, 1 = rewriteUrl, 2 = unrewriteUrl
// Returns >= 0 bytes written to `out_ptr`, or negative required capacity (`-need`).
const host_cb = if (is_wasm) struct {
    extern "sj" fn sj_host_callback(
        kind: u32,
        in_ptr: [*]const u8,
        in_len: usize,
        out_ptr: [*]u8,
        out_cap: usize,
    ) i32;

    fn call(kind: u32, alloc: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]const u8 {
        var cap: usize = @max(input.len * 2 + 128, 256);
        var buf = try alloc.alloc(u8, cap);
        var res = sj_host_callback(kind, input.ptr, input.len, buf.ptr, buf.len);
        if (res < 0) {
            alloc.free(buf);
            cap = @intCast(-res);
            buf = try alloc.alloc(u8, cap);
            res = sj_host_callback(kind, input.ptr, input.len, buf.ptr, buf.len);
        }
        if (res < 0) return input;
        return buf[0..@intCast(res)];
    }
} else struct {
    fn call(_: u32, alloc: std.mem.Allocator, input: []const u8) std.mem.Allocator.Error![]const u8 {
        return alloc.dupe(u8, input);
    }
};

// Reusable per-call scratch arena + result slots
var scratch_arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(wasm_alloc);
var js_engine: ?js_rewriter.Rewriter = null;

var last_result: []const u8 = "";
var last_map: []const u8 = "";
var last_tag: []const u8 = "";
var last_errors: []const u8 = "";

fn resetScratch() std.mem.Allocator {
    _ = scratch_arena.reset(.{ .retain_with_limit = 4 * 1024 * 1024 });
    last_result = "";
    last_map = "";
    last_tag = "";
    last_errors = "";
    return scratch_arena.allocator();
}

// ---------------------------------------------------------------------------
// Memory & Result Inspection Exports
// ---------------------------------------------------------------------------

export fn sj_alloc(len: usize) ?[*]u8 {
    if (len == 0) return null;
    const slice = wasm_alloc.alloc(u8, len) catch return null;
    return slice.ptr;
}

export fn sj_free(ptr: ?[*]u8, len: usize) void {
    if (ptr) |p| {
        if (len > 0) wasm_alloc.free(p[0..len]);
    }
}

export fn sj_reset_arena() void {
    _ = scratch_arena.reset(.free_all);
    if (js_engine) |*eng| {
        eng.deinit();
        js_engine = null;
    }
    last_result = "";
    last_map = "";
    last_tag = "";
    last_errors = "";
}

export fn sj_result_ptr() usize {
    return @intFromPtr(last_result.ptr);
}
export fn sj_result_len() usize {
    return last_result.len;
}
export fn sj_map_ptr() usize {
    return @intFromPtr(last_map.ptr);
}
export fn sj_map_len() usize {
    return last_map.len;
}
export fn sj_tag_ptr() usize {
    return @intFromPtr(last_tag.ptr);
}
export fn sj_tag_len() usize {
    return last_tag.len;
}
export fn sj_errors_ptr() usize {
    return @intFromPtr(last_errors.ptr);
}
export fn sj_errors_len() usize {
    return last_errors.len;
}

// ---------------------------------------------------------------------------
// 1. JavaScript Rewriter (Yuku)
// ---------------------------------------------------------------------------

const JsConfigJson = struct {
    prefix: []const u8 = "/scramjet/",
    wrapfn: []const u8 = "$scramjet$wrap",
    wrappropertybase: []const u8 = "$sj_",
    wrappropertyfn: []const u8 = "$scramjet$prop",
    callfn: []const u8 = "$scramjet$call",
    cleanrestfn: []const u8 = "$scramjet$clean",
    importfn: []const u8 = "$scramjet$import",
    rewritefn: []const u8 = "$scramjet$rewrite",
    metafn: []const u8 = "$scramjet$meta",
    pushsourcemapfn: []const u8 = "$scramjet$pushsourcemap",
    registerrealmfn: []const u8 = "$scramjet$registerrealm",
    trysetfn: []const u8 = "$scramjet$tryset",
    templocid: []const u8 = "$scramjet$temploc",
    tempreceiverid: []const u8 = "$scramjet$tempreceiver",
    tempcalleeid: []const u8 = "$scramjet$tempcallee",
    tempunusedid: []const u8 = "$scramjet$tempunused",
    // Flags
    sourcemaps: bool = false,
    destructureRewrites: bool = true,
    disableComputedWrap: bool = false,
    captureErrors: bool = false,
    inlineSourcemap: bool = true,
    incumbency: []const u8 = "none",
    sourcetag: []const u8 = "00000000",
    scriptId: []const u8 = "0",
    initiatorOrigin: []const u8 = "",
    handlerPrelude: []const u8 = "",
};

var dummy_ctx: u8 = 0;

fn jsHostUrlRewrite(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    _: *const js_rewriter.Config,
    _: *const js_rewriter.Flags,
    url: []const u8,
    module: bool,
    out: *std.ArrayList(u8),
) anyerror!void {
    // kind 3 = rewriteUrl(module=true), kind 0 = rewriteUrl(module=false)
    const encoded = try host_cb.call(if (module) 3 else 0, allocator, url);
    try out.appendSlice(allocator, encoded);
}

export fn sj_js_rewrite(
    cfg_ptr: [*]const u8,
    cfg_len: usize,
    js_ptr: [*]const u8,
    js_len: usize,
    base_ptr: [*]const u8,
    base_len: usize,
    src_ptr: [*]const u8,
    src_len: usize,
    is_module: u32,
) i32 {
    _ = src_ptr;
    _ = src_len;
    const alloc = resetScratch();
    const cfg_bytes = cfg_ptr[0..cfg_len];
    const js_bytes = js_ptr[0..js_len];
    const base_bytes = base_ptr[0..base_len];

    const parsed_cfg = std.json.parseFromSliceLeaky(JsConfigJson, alloc, cfg_bytes, .{
        .ignore_unknown_fields = true,
    }) catch JsConfigJson{};

    const cfg = js_rewriter.Config{
        .prefix = parsed_cfg.prefix,
        .wrapfn = parsed_cfg.wrapfn,
        .wrappropertybase = parsed_cfg.wrappropertybase,
        .wrappropertyfn = parsed_cfg.wrappropertyfn,
        .callfn = parsed_cfg.callfn,
        .cleanrestfn = parsed_cfg.cleanrestfn,
        .importfn = parsed_cfg.importfn,
        .rewritefn = parsed_cfg.rewritefn,
        .metafn = parsed_cfg.metafn,
        .pushsourcemapfn = parsed_cfg.pushsourcemapfn,
        .registerrealmfn = parsed_cfg.registerrealmfn,
        .trysetfn = parsed_cfg.trysetfn,
        .templocid = parsed_cfg.templocid,
        .tempreceiverid = parsed_cfg.tempreceiverid,
        .tempcalleeid = parsed_cfg.tempcalleeid,
        .tempunusedid = parsed_cfg.tempunusedid,
    };

    const flags = js_rewriter.Flags{
        .base = base_bytes,
        .sourcetag = parsed_cfg.sourcetag,
        .script_id = parsed_cfg.scriptId,
        .is_module = is_module != 0,
        .capture_errors = parsed_cfg.captureErrors,
        .do_sourcemaps = parsed_cfg.sourcemaps,
        .inline_sourcemap = parsed_cfg.inlineSourcemap,
        .disable_computed_wrap = parsed_cfg.disableComputedWrap,
        .destructure_rewrites = parsed_cfg.destructureRewrites,
        .handler_prelude = parsed_cfg.handlerPrelude,
        .incumbency = js_rewriter.IncumbencyMode.fromSlice(parsed_cfg.incumbency) orelse .none,
        .initiator_origin = parsed_cfg.initiatorOrigin,
    };

    if (js_engine == null) {
        js_engine = js_rewriter.Rewriter.init(wasm_alloc);
    }

    const url_rw = js_rewriter.UrlRewriter{
        .ctx = @ptrCast(&dummy_ctx),
        .rewriteFn = jsHostUrlRewrite,
    };

    const out = js_engine.?.rewrite(
        alloc,
        js_bytes,
        &cfg,
        &flags,
        url_rw,
    ) catch return -1;

    last_result = out.js;
    last_map = out.sourcemap;
    last_tag = out.sourcetag;
    if (out.errors.len > 0) {
        var err_buf: std.ArrayList(u8) = .empty;
        for (out.errors, 0..) |e, idx| {
            if (idx > 0) err_buf.append(alloc, '\n') catch {};
            err_buf.appendSlice(alloc, e) catch {};
        }
        last_errors = err_buf.items;
    }
    return @intCast(last_result.len);
}

export fn sj_js_unrewrite(
    js_ptr: [*]const u8,
    js_len: usize,
    map_ptr: [*]const u8,
    map_len: usize,
) i32 {
    const alloc = resetScratch();
    const res = js_rewriter.unrewrite(alloc, js_ptr[0..js_len], map_ptr[0..map_len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

// ---------------------------------------------------------------------------
// 2. CSS Rewriter & Snapshot 2026 Toolchain (ZSS)
// ---------------------------------------------------------------------------

fn cssHostRewriteCb(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    raw_url: []const u8,
    out: *std.ArrayList(u8),
) anyerror!void {
    const res = try host_cb.call(1, allocator, raw_url);
    try out.appendSlice(allocator, res);
}

fn cssHostUnrewriteCb(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    raw_url: []const u8,
    out: *std.ArrayList(u8),
) anyerror!void {
    const res = try host_cb.call(2, allocator, raw_url);
    try out.appendSlice(allocator, res);
}

export fn sj_css_may_hold_url(css_ptr: [*]const u8, css_len: usize) u32 {
    return if (zss.cssMayHoldUrl(css_ptr[0..css_len])) 1 else 0;
}

export fn sj_css_rewrite(css_ptr: [*]const u8, css_len: usize) i32 {
    const alloc = resetScratch();
    const cb = zss.UrlRewriteFn{ .ctx = @ptrCast(&dummy_ctx), .rewrite = cssHostRewriteCb };
    const out = zss.rewriteCss(alloc, css_ptr[0..css_len], cb) catch return -1;
    last_result = out;
    return @intCast(out.len);
}

export fn sj_css_unrewrite(css_ptr: [*]const u8, css_len: usize) i32 {
    const alloc = resetScratch();
    const cb = zss.UrlRewriteFn{ .ctx = @ptrCast(&dummy_ctx), .rewrite = cssHostUnrewriteCb };
    const out = zss.unrewriteCss(alloc, css_ptr[0..css_len], cb) catch return -1;
    last_result = out;
    return @intCast(out.len);
}

const CssTransformJson = struct {
    minify: bool = false,
    css_modules: bool = false,
    module_seed: []const u8 = "module.css",
    chrome: ?u32 = null,
    firefox: ?u32 = null,
    safari: ?u32 = null,
};

export fn sj_css_transform(css_ptr: [*]const u8, css_len: usize, opts_ptr: [*]const u8, opts_len: usize) i32 {
    const alloc = resetScratch();
    const parsed = if (opts_len > 0)
        std.json.parseFromSliceLeaky(CssTransformJson, alloc, opts_ptr[0..opts_len], .{ .ignore_unknown_fields = true }) catch CssTransformJson{}
    else
        CssTransformJson{};

    const opts = zss.TransformOptions{
        .minify = parsed.minify,
        .targets = .{
            .chrome = parsed.chrome,
            .firefox = parsed.firefox,
            .safari = parsed.safari,
        },
        .css_modules = .{
            .enabled = parsed.css_modules,
            .seed = parsed.module_seed,
        },
    };
    const res = zss.transformCss(alloc, css_ptr[0..css_len], opts) catch return -1;
    last_result = res.code;
    return @intCast(res.code.len);
}

// ---------------------------------------------------------------------------
// 3. HTML Parser & Serializer (Rem + htmlparser2 parity)
// ---------------------------------------------------------------------------
//
// Flags bitmask for HTML parsing:
//   bit 0 (1): xml_mode
//   bit 1 (2): decode_entities (1 = true, 0 = false)
//   bit 2 (4): lower_case_tags_set (bit 3 = value)
//   bit 4 (16): lower_case_attrs_set (bit 5 = value)
//   bit 6 (64): recognize_cdata_set (bit 7 = value)
//   bit 8 (256): recognize_self_closing_set (bit 9 = value)
//   bits 10..11: starting_foreign_context (0=html, 1=svg, 2=math)
//   bit 12 (4096): scripting_enabled (1 = true, 0 = false)

fn decodeHtmlFlags(flags: u32) rem.ParserOptions {
    const fc: rem.ForeignContext = switch ((flags >> 10) & 3) {
        1 => .svg,
        2 => .math,
        else => .html,
    };
    return .{
        .xml_mode = (flags & 1) != 0,
        .decode_entities = (flags & 2) != 0,
        .lower_case_tags = if ((flags & 4) != 0) ((flags & 8) != 0) else null,
        .lower_case_attribute_names = if ((flags & 16) != 0) ((flags & 32) != 0) else null,
        .recognize_cdata = if ((flags & 64) != 0) ((flags & 128) != 0) else null,
        .recognize_self_closing = if ((flags & 256) != 0) ((flags & 512) != 0) else null,
        .starting_foreign_context = fc,
        .scripting_enabled = (flags & 4096) != 0,
    };
}

// Compact binary DOM encoding:
//   u8 kind (0=root, 1=text, 2=directive, 3=comment, 4=cdata, 5=tag)
//   if text/comment: u32 len, [len]u8 data
//   if directive: u32 name_len, [name_len]u8 name, u32 data_len, [data_len]u8 data
//   if root/cdata: u32 child_count, [child_count]Node
//   if tag: u32 name_len, [name_len]u8 name, u32 attr_count, [attr_count](u32 klen, k, u32 vlen, v), u32 child_count, [child_count]Node

fn writeU32(out: *std.ArrayList(u8), alloc: std.mem.Allocator, v: u32) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, v, .little);
    try out.appendSlice(alloc, &buf);
}

fn writeStr(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try writeU32(out, alloc, @intCast(s.len));
    try out.appendSlice(alloc, s);
}

fn encodeDomNode(out: *std.ArrayList(u8), alloc: std.mem.Allocator, node: *const rem.Node) std.mem.Allocator.Error!void {
    try out.append(alloc, @intFromEnum(node.kind));
    switch (node.kind) {
        .text, .comment => try writeStr(out, alloc, node.data.items),
        .directive => {
            try writeStr(out, alloc, node.name);
            try writeStr(out, alloc, node.data.items);
        },
        .root, .cdata => {
            try writeU32(out, alloc, @intCast(node.children.items.len));
            for (node.children.items) |ch| try encodeDomNode(out, alloc, ch);
        },
        .tag => {
            try writeStr(out, alloc, node.name);
            try writeU32(out, alloc, @intCast(node.attrs.items.len));
            for (node.attrs.items) |a| {
                try writeStr(out, alloc, a.name);
                try writeStr(out, alloc, a.value);
            }
            try writeU32(out, alloc, @intCast(node.children.items.len));
            for (node.children.items) |ch| try encodeDomNode(out, alloc, ch);
        },
    }
}

export fn sj_html_parse_to_bin(html_ptr: [*]const u8, html_len: usize, flags: u32) i32 {
    const alloc = resetScratch();
    const opts = decodeHtmlFlags(flags);
    var doc = rem.parseDocument(alloc, html_ptr[0..html_len], opts) catch return -1;
    defer doc.deinit();

    var out: std.ArrayList(u8) = .empty;
    encodeDomNode(&out, alloc, doc.root) catch return -1;
    last_result = out.items;
    return @intCast(last_result.len);
}

// ---------------------------------------------------------------------------
// 4. Zig Client Packages (parse-domain, set-cookie-parser, semver, deepmerge, codec)
// ---------------------------------------------------------------------------

fn appendJsonStr(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try out.append(alloc, '"');
    for (s) |b| {
        switch (b) {
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F => {
                var buf: [6]u8 = undefined;
                const esc = std.fmt.bufPrint(&buf, "\\u{x:0>4}", .{b}) catch unreachable;
                try out.appendSlice(alloc, esc);
            },
            else => try out.append(alloc, b),
        }
    }
    try out.append(alloc, '"');
}

fn utf16Offset(utf8: []const u8, byte_idx: usize) usize {
    const limit = @min(byte_idx, utf8.len);
    var i: usize = 0;
    var units: usize = 0;
    while (i < limit) {
        const b = utf8[i];
        if (b < 0x80) {
            i += 1;
            units += 1;
        } else if ((b & 0xE0) == 0xC0) {
            i += 2;
            units += 1;
        } else if ((b & 0xF0) == 0xE0) {
            i += 3;
            units += 1;
        } else if ((b & 0xF8) == 0xF0) {
            i += 4;
            units += 2;
        } else {
            i += 1;
            units += 1;
        }
    }
    return units;
}

export fn sj_registrable_domain(host_ptr: [*]const u8, host_len: usize) i32 {
    const alloc = resetScratch();
    const reg = parse_domain.registrableDomain(host_ptr[0..host_len]);
    const dup = alloc.dupe(u8, reg) catch return -1;
    last_result = dup;
    return @intCast(dup.len);
}

export fn sj_parse_domain(host_ptr: [*]const u8, host_len: usize, include_private: u32) i32 {
    const alloc = resetScratch();
    const p = parse_domain.parseDomain(host_ptr[0..host_len], include_private != 0);
    var out: std.ArrayList(u8) = .empty;
    var kbuf: [16]u8 = undefined;
    const kind_str = std.fmt.bufPrint(&kbuf, "{d}", .{@intFromEnum(p.kind)}) catch unreachable;
    out.appendSlice(alloc, "{\"kind\":") catch return -1;
    out.appendSlice(alloc, kind_str) catch return -1;
    out.appendSlice(alloc, ",\"registrable\":") catch return -1;
    appendJsonStr(&out, alloc, p.registrable) catch return -1;
    out.appendSlice(alloc, ",\"subDomain\":") catch return -1;
    appendJsonStr(&out, alloc, p.sub_domain) catch return -1;
    out.appendSlice(alloc, ",\"domain\":") catch return -1;
    appendJsonStr(&out, alloc, p.domain) catch return -1;
    out.appendSlice(alloc, ",\"publicSuffix\":") catch return -1;
    appendJsonStr(&out, alloc, p.public_suffix) catch return -1;
    out.append(alloc, '}') catch return -1;
    last_result = out.items;
    return @intCast(last_result.len);
}

export fn sj_is_loopback_host(host_ptr: [*]const u8, host_len: usize) u32 {
    return if (parse_domain.isLoopbackHost(host_ptr[0..host_len])) 1 else 0;
}

export fn sj_cookie_parse(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const parsed = set_cookie.parseSetCookie(ptr[0..len]) orelse {
        last_result = "";
        return 0;
    };
    const json = set_cookie.cookieToJson(alloc, parsed) catch return -1;
    last_result = json;
    return @intCast(json.len);
}

export fn sj_cookie_split(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const parts = set_cookie.splitCookiesString(alloc, ptr[0..len]) catch return -1;
    var out: std.ArrayList(u8) = .empty;
    out.append(alloc, '[') catch return -1;
    for (parts, 0..) |part, i| {
        if (i > 0) out.append(alloc, ',') catch return -1;
        appendJsonStr(&out, alloc, part) catch return -1;
    }
    out.append(alloc, ']') catch return -1;
    last_result = out.items;
    return @intCast(last_result.len);
}

export fn sj_semver_compatible(
    exp_ptr: [*]const u8,
    exp_len: usize,
    act_ptr: [*]const u8,
    act_len: usize,
) u32 {
    const e = semver.SemVer.parse(exp_ptr[0..exp_len]) orelse return 0;
    const a = semver.SemVer.parse(act_ptr[0..act_len]) orelse return 0;
    return if (semver.SemVer.isRuntimeCompatible(e, a)) 1 else 0;
}

export fn sj_semver_satisfies(
    ver_ptr: [*]const u8,
    ver_len: usize,
    range_ptr: [*]const u8,
    range_len: usize,
) u32 {
    return if (semver.satisfies(ver_ptr[0..ver_len], range_ptr[0..range_len])) 1 else 0;
}

export fn sj_deepmerge_json(
    tgt_ptr: [*]const u8,
    tgt_len: usize,
    src_ptr: [*]const u8,
    src_len: usize,
    strategy: u32,
) i32 {
    const alloc = resetScratch();
    const strat: deepmerge.ArrayStrategy = if (strategy == 1) .replace else .concat;
    const res = deepmerge.mergeJson(alloc, tgt_ptr[0..tgt_len], src_ptr[0..src_len], .{ .array_strategy = strat }) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_xor_transform(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.xorTransform(alloc, ptr[0..len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_percent_encode(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.percentEncodeUriComponent(alloc, ptr[0..len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_percent_decode(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.percentDecode(alloc, ptr[0..len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_base64_encode(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.base64Encode(alloc, ptr[0..len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_base64_decode(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.base64Decode(alloc, ptr[0..len]) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_parse_refresh(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const input = ptr[0..len];
    const parsed = codec.parseDeclarativeRefresh(input) orelse {
        last_result = "";
        return 0;
    };
    var out: std.ArrayList(u8) = .empty;
    var nbuf: [96]u8 = undefined;
    const u_start: i64 = if (parsed.url_start >= 0) @intCast(utf16Offset(input, @intCast(parsed.url_start))) else -1;
    const u_end: i64 = if (parsed.url_end >= 0) @intCast(utf16Offset(input, @intCast(parsed.url_end))) else -1;
    const head = std.fmt.bufPrint(&nbuf, "{{\"time\":{d},\"urlStart\":{d},\"urlEnd\":{d},\"url\":", .{
        parsed.time,
        u_start,
        u_end,
    }) catch return -1;
    out.appendSlice(alloc, head) catch return -1;
    if (parsed.url) |u| {
        appendJsonStr(&out, alloc, u) catch return -1;
    } else {
        out.appendSlice(alloc, "null") catch return -1;
    }
    out.append(alloc, '}') catch return -1;
    last_result = out.items;
    return @intCast(last_result.len);
}

fn srcsetHostRewriteCb(_: ?*anyopaque, alloc: std.mem.Allocator, raw_url: []const u8) std.mem.Allocator.Error![]const u8 {
    return host_cb.call(1, alloc, raw_url);
}

export fn sj_rewrite_srcset(ptr: [*]const u8, len: usize) i32 {
    const alloc = resetScratch();
    const res = codec.rewriteSrcset(alloc, ptr[0..len], null, srcsetHostRewriteCb) catch return -1;
    last_result = res;
    return @intCast(res.len);
}

export fn sj_sniff_encoding(
    bytes_ptr: [*]const u8,
    bytes_len: usize,
    ct_ptr: [*]const u8,
    ct_len: usize,
) i32 {
    const alloc = resetScratch();
    const ct: ?[]const u8 = if (ct_len > 0) ct_ptr[0..ct_len] else null;
    const enc = codec.sniffEncoding(bytes_ptr[0..bytes_len], ct);
    const dup = alloc.dupe(u8, enc) catch return -1;
    last_result = dup;
    return @intCast(dup.len);
}

test "the binary DOM encodes what rem parsed" {
    const sample = "<svg viewBox=\"0 0 8 8\"><radialGradient/></svg><p>hello &amp; world</p>";
    const bin_len = sj_html_parse_to_bin(sample.ptr, sample.len, 2 | 4096);
    try std.testing.expect(bin_len > 0);
    // a root with two children: <svg> and <p>
    try std.testing.expectEqual(@as(u8, 0), last_result[0]);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, last_result[1..5], .little));
    sj_reset_arena();
}

test "wasm ABI exports all 5 Zig client packages" {
    const host = "sub.example.co.uk";
    try std.testing.expect(sj_registrable_domain(host.ptr, host.len) > 0);
    try std.testing.expectEqualStrings("example.co.uk", last_result);

    try std.testing.expectEqual(@as(u32, 1), sj_is_loopback_host("127.0.0.1", 9));
    try std.testing.expectEqual(@as(u32, 0), sj_is_loopback_host("example.com", 11));

    const ck = "sid=abc; Path=/; HttpOnly; Secure";
    try std.testing.expect(sj_cookie_parse(ck.ptr, ck.len) > 0);
    try std.testing.expect(std.mem.find(u8, last_result, "\"httpOnly\":true") != null);

    try std.testing.expectEqual(@as(u32, 1), sj_semver_compatible("3.0.0-yuku.1", 12, "3.0.0-yuku.1", 12));
    try std.testing.expectEqual(@as(u32, 0), sj_semver_compatible("3.0.0-yuku.1", 12, "3.0.0-yuku.2", 12));

    const t = "{\"a\":1,\"b\":{\"x\":1}}";
    const s = "{\"b\":{\"y\":2}}";
    try std.testing.expect(sj_deepmerge_json(t.ptr, t.len, s.ptr, s.len, 0) > 0);
    try std.testing.expect(std.mem.find(u8, last_result, "\"y\":2") != null);

    const ref = "5; url='https://example.com/a'";
    try std.testing.expect(sj_parse_refresh(ref.ptr, ref.len) > 0);
    try std.testing.expect(std.mem.find(u8, last_result, "\"time\":5") != null);

    const html = "<meta charset=latin1>";
    try std.testing.expect(sj_sniff_encoding(html.ptr, html.len, "", 0) > 0);
    try std.testing.expectEqualStrings("windows-1252", last_result);

    sj_reset_arena();
}
