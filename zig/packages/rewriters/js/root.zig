const std = @import("std");
const yuku = @import("yuku");

pub const cfg = @import("cfg.zig");
pub const changes_mod = @import("changes.zig");
pub const visitor_mod = @import("visitor.zig");

pub const Config = cfg.Config;
pub const Flags = cfg.Flags;
pub const IncumbencyMode = cfg.IncumbencyMode;
pub const UrlRewriter = cfg.UrlRewriter;
pub const escapeJsString = cfg.escapeJsString;

pub const RewriteResult = struct {
    js: []u8,
    sourcemap: []u8,
    errors: [][]u8,
    sourcetag: []const u8,

    pub fn deinit(self: *RewriteResult, allocator: std.mem.Allocator) void {
        allocator.free(self.js);
        allocator.free(self.sourcemap);
        for (self.errors) |e| allocator.free(e);
        allocator.free(self.errors);
    }
};

pub const PreludeBoundary = struct {
    pos: u32,
    lead: []const u8,
};

fn lineTerminatorLen(s: []const u8) usize {
    if (s.len == 0) return 0;
    if (s[0] == '\n') return 1;
    if (s[0] == '\r') {
        return if (s.len >= 2 and s[1] == '\n') 2 else 1;
    }
    if (s[0] == 0xE2 and s.len >= 3 and s[1] == 0x80 and (s[2] == 0xA8 or s[2] == 0xA9)) {
        return 3;
    }
    return 0;
}

fn afterLine(js: []const u8, at: usize) ?usize {
    if (at >= js.len) return null;
    const n = lineTerminatorLen(js[at..]);
    return if (n > 0) at + n else null;
}

fn findLineTerminator(s: []const u8) usize {
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '\n' or s[i] == '\r') return i;
        if (s[i] == 0xE2 and i + 2 < s.len and s[i + 1] == 0x80 and (s[i + 2] == 0xA8 or s[i + 2] == 0xA9)) {
            return i;
        }
    }
    return s.len;
}

fn isNonLineWs(s: []const u8) usize {
    if (s.len == 0) return 0;
    switch (s[0]) {
        ' ', '\t', 0x0B, 0x0C => return 1,
        // UTF-8 NBSP (C2 A0)
        0xC2 => return if (s.len >= 2 and s[1] == 0xA0) 2 else 0,
        // UTF-8 BOM (EF BB BF)
        0xEF => return if (s.len >= 3 and s[1] == 0xBB and s[2] == 0xBF) 3 else 0,
        else => return 0,
    }
}

/// Exact port of V3 `html_close_comment_end`.
fn htmlCloseCommentEnd(js: []const u8, start: usize) ?usize {
    var at = start;
    while (at < js.len) {
        const rest = js[at..];
        if (std.mem.startsWith(u8, rest, "-->")) {
            return at + findLineTerminator(rest);
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            const close_rel = std.mem.find(u8, rest[2..], "*/") orelse return null;
            const close = close_rel + 4;
            if (findLineTerminator(rest[0..close]) < close) {
                return null;
            }
            at += close;
        } else {
            const ws = isNonLineWs(rest);
            if (ws > 0) {
                at += ws;
            } else {
                return null;
            }
        }
    }
    return null;
}

/// Exact port of V3 `prelude_boundary`: keeps directives strict, respects hashbangs and `-->`.
pub fn preludeBoundary(tree: *const yuku.ast.Tree, js: []const u8) PreludeBoundary {
    if (tree.root != .null) {
        const prog = tree.data(tree.root).program;
        const body = tree.extra(prog.body);
        var last_directive_end: ?u32 = null;
        for (body) |stmt| {
            if (tree.data(stmt) == .directive) {
                last_directive_end = tree.span(stmt).end;
            } else {
                break;
            }
        }
        if (last_directive_end) |end| {
            const has_semi = end > 0 and end <= js.len and js[end - 1] == ';';
            return .{ .pos = end, .lead = if (has_semi) "" else ";" };
        }
    }

    var start: usize = 0;
    if (std.mem.startsWith(u8, js, "#!")) {
        const line_end = findLineTerminator(js);
        if (afterLine(js, line_end)) |next| {
            start = next;
        } else {
            return .{ .pos = @intCast(js.len), .lead = "\n" };
        }
    }

    while (htmlCloseCommentEnd(js, start)) |end| {
        if (afterLine(js, end)) |next| {
            start = next;
        } else {
            return .{ .pos = @intCast(js.len), .lead = "\n" };
        }
    }

    return .{ .pos = @intCast(start), .lead = "" };
}

fn appendBase64(allocator: std.mem.Allocator, out: *std.ArrayList(u8), bytes: []const u8) std.mem.Allocator.Error!void {
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    const encoded_len = std.base64.standard.Encoder.calcSize(bytes.len);
    try out.ensureUnusedCapacity(allocator, encoded_len);

    var i: usize = 0;
    while (i < bytes.len) : (i += 3) {
        const b0: u32 = bytes[i];
        const b1: u32 = if (i + 1 < bytes.len) bytes[i + 1] else 0;
        const b2: u32 = if (i + 2 < bytes.len) bytes[i + 2] else 0;
        const n = (b0 << 16) | (b1 << 8) | b2;
        out.appendAssumeCapacity(alphabet[(n >> 18) & 63]);
        out.appendAssumeCapacity(alphabet[(n >> 12) & 63]);
        out.appendAssumeCapacity(if (i + 1 < bytes.len) alphabet[(n >> 6) & 63] else '=');
        out.appendAssumeCapacity(if (i + 2 < bytes.len) alphabet[n & 63] else '=');
    }
}

fn buildPrelude(
    allocator: std.mem.Allocator,
    config: *const Config,
    flags: *const Flags,
    sourcemap: []const u8,
) std.mem.Allocator.Error![]u8 {
    var has_call = false;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    const do_inline = flags.do_sourcemaps and flags.inline_sourcemap;
    const do_pst = flags.incumbency == .pst;
    if (!do_inline and !do_pst) return try out.toOwnedSlice(allocator);

    try out.appendSlice(allocator, "{const $=(");
    if (do_inline) {
        try out.appendSlice(allocator, config.pushsourcemapfn);
        try out.appendSlice(allocator, "(\"");
        try appendBase64(allocator, &out, sourcemap);
        try out.appendSlice(allocator, "\",\"");
        try out.appendSlice(allocator, flags.sourcetag);
        try out.appendSlice(allocator, "\")");
        has_call = true;
    }
    if (do_pst) {
        if (has_call) try out.append(allocator, ',');
        try out.appendSlice(allocator, config.registerrealmfn);
        try out.appendSlice(allocator, "(\"");
        try out.appendSlice(allocator, flags.script_id);
        try out.appendSlice(allocator, "\",\"");
        try out.appendSlice(allocator, flags.sourcetag);
        try out.appendSlice(allocator, "\")");
    }
    try out.appendSlice(allocator, ")}");
    return out.toOwnedSlice(allocator);
}

fn hasTopLevelModuleSyntax(tree: *const yuku.ast.Tree) bool {
    if (tree.root == .null) return false;
    const prog = tree.data(tree.root).program;
    for (tree.extra(prog.body)) |stmt| {
        switch (tree.data(stmt)) {
            .import_declaration,
            .export_named_declaration,
            .export_default_declaration,
            .export_all_declaration,
            => return true,
            else => {},
        }
    }
    return false;
}

/// Reusable JS rewriter that retains scratch arena capacity across calls
/// (eliminating OS page allocation churn on hot paths and WASM).
pub const Rewriter = struct {
    scratch_arena: std.heap.ArenaAllocator,

    pub fn init(backing_allocator: std.mem.Allocator) Rewriter {
        return .{
            .scratch_arena = std.heap.ArenaAllocator.init(backing_allocator),
        };
    }

    pub fn deinit(self: *Rewriter) void {
        self.scratch_arena.deinit();
    }

    pub fn rewrite(
        self: *Rewriter,
        out_alloc: std.mem.Allocator,
        js: []const u8,
        config: *const Config,
        flags: *const Flags,
        url_rewriter: ?UrlRewriter,
    ) anyerror!RewriteResult {
        defer _ = self.scratch_arena.reset(.{ .retain_with_limit = 8 * 1024 * 1024 });
        const scratch = self.scratch_arena.allocator();

        const initial_source_type: yuku.ast.SourceType = if (flags.is_module) .module else .commonjs;
        var tree = try yuku.parse(scratch, js, .{
            .source_type = initial_source_type,
            .lang = .js,
            .preserve_parens = true,
            .comments = .none,
        });
        if (!flags.is_module and hasTopLevelModuleSyntax(&tree)) {
            tree = try yuku.parse(scratch, js, .{
                .source_type = .module,
                .lang = .js,
                .preserve_parens = true,
                .comments = .none,
            });
        }

        const boundary = preludeBoundary(&tree, js);
        const base_literal = if (flags.base_literal.len > 0)
            flags.base_literal
        else
            try escapeJsString(scratch, flags.base);

        var jschanges = changes_mod.JsChanges.init(scratch);
        var visitor = visitor_mod.Visitor{
            .arena = scratch,
            .tree = &tree,
            .source = js,
            .changes = &jschanges,
            .config = config,
            .flags = flags,
            .url_rewriter = url_rewriter,
        };
        try visitor.visitProgram(tree.root);
        if (visitor.url_error) |err| return err;

        const changed = try jschanges.perform(
            out_alloc,
            js,
            config,
            flags,
            base_literal,
            flags.do_sourcemaps,
        );
        errdefer {
            out_alloc.free(changed.source);
            out_alloc.free(changed.map);
        }

        var final_js = changed.source;
        if (js.len > 0) {
            const base_prelude = try buildPrelude(scratch, config, flags, changed.map);
            const total_prelude_len = base_prelude.len + flags.handler_prelude.len;
            if (total_prelude_len > 0) {
                const at: usize = @min(@as(usize, boundary.pos), changed.source.len);
                const spliced = try out_alloc.alloc(u8, changed.source.len + boundary.lead.len + total_prelude_len);
                var pos: usize = 0;
                @memcpy(spliced[pos..][0..at], changed.source[0..at]);
                pos += at;
                @memcpy(spliced[pos..][0..boundary.lead.len], boundary.lead);
                pos += boundary.lead.len;
                @memcpy(spliced[pos..][0..base_prelude.len], base_prelude);
                pos += base_prelude.len;
                @memcpy(spliced[pos..][0..flags.handler_prelude.len], flags.handler_prelude);
                pos += flags.handler_prelude.len;
                @memcpy(spliced[pos..], changed.source[at..]);
                out_alloc.free(changed.source);
                final_js = spliced;
            }
        }

        var errs = try out_alloc.alloc([]u8, tree.diagnostics.items.len);
        var err_filled: usize = 0;
        errdefer {
            for (errs[0..err_filled]) |e| out_alloc.free(e);
            out_alloc.free(errs);
        }
        for (tree.diagnostics.items, 0..) |diag, i| {
            errs[i] = try std.fmt.allocPrint(out_alloc, "{d}..{d}: {s}", .{
                diag.span.start,
                diag.span.end,
                diag.message,
            });
            err_filled += 1;
        }

        return .{
            .js = final_js,
            .sourcemap = changed.map,
            .errors = errs,
            .sourcetag = flags.sourcetag,
        };
    }
};

/// One-shot convenience wrapper around `Rewriter`.
pub fn rewrite(
    out_alloc: std.mem.Allocator,
    js: []const u8,
    config: *const Config,
    flags: *const Flags,
    url_rewriter: ?UrlRewriter,
) anyerror!RewriteResult {
    var rw = Rewriter.init(out_alloc);
    defer rw.deinit();
    return rw.rewrite(out_alloc, js, config, flags, url_rewriter);
}

/// Reverses a rewritten JS buffer using its binary sourcemap (matches `NativeRewriter::unrewrite`
/// and `sourcemaps.ts` binary layout).
pub fn unrewrite(
    allocator: std.mem.Allocator,
    rewritten: []const u8,
    sourcemap: []const u8,
) ![]u8 {
    if (sourcemap.len < 4) return error.InvalidSourcemap;
    const count = std.mem.readInt(u32, sourcemap[0..4], .little);
    var map_pos: usize = 4;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, rewritten.len);

    var cursor: usize = 0;
    for (0..count) |_| {
        if (map_pos + 9 > sourcemap.len) return error.InvalidSourcemap;
        const pos = std.mem.readInt(u32, sourcemap[map_pos..][0..4], .little);
        const size = std.mem.readInt(u32, sourcemap[map_pos + 4 ..][0..4], .little);
        const ty = sourcemap[map_pos + 8];
        map_pos += 9;

        if (pos < cursor or pos + size > rewritten.len) return error.InvalidSourcemap;
        try out.appendSlice(allocator, rewritten[cursor..pos]);

        if (ty == 0) {
            cursor = pos + size;
        } else if (ty == 1) {
            if (map_pos + 4 > sourcemap.len) return error.InvalidSourcemap;
            const old_len = std.mem.readInt(u32, sourcemap[map_pos..][0..4], .little);
            map_pos += 4;
            if (map_pos + old_len > sourcemap.len) return error.InvalidSourcemap;
            try out.appendSlice(allocator, sourcemap[map_pos..][0..old_len]);
            map_pos += old_len;
            cursor = pos + size;
        } else {
            return error.InvalidSourcemap;
        }
    }

    try out.appendSlice(allocator, rewritten[cursor..]);
    return out.toOwnedSlice(allocator);
}

// ============================================================================
// Unit Tests
// ============================================================================

const test_cfg: Config = .{
    .prefix = "/scrammedjet/",
    .wrapfn = "$wrap",
    .wrappropertybase = "$sj_",
    .wrappropertyfn = "$prop",
    .callfn = "$call",
    .cleanrestfn = "$clean",
    .importfn = "$import",
    .rewritefn = "$rewrite",
    .metafn = "$meta",
    .pushsourcemapfn = "$pushsourcemap",
    .registerrealmfn = "$registerrealm",
    .trysetfn = "$tryset",
    .templocid = "$temploc",
    .tempreceiverid = "$tempreceiver",
    .tempcalleeid = "$tempcallee",
    .tempunusedid = "$tempunused",
};

fn testUrlRewrite(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    _: *const Config,
    flags: *const Flags,
    url: []const u8,
    module: bool,
    out: *std.ArrayList(u8),
) anyerror!void {
    try out.appendSlice(allocator, flags.base);
    try out.appendSlice(allocator, "|");
    try out.appendSlice(allocator, url);
    if (module) try out.appendSlice(allocator, "?$module=module");
}

test "unsafe globals, members, eval, import, import.meta, debugger" {
    const allocator = std.testing.allocator;
    var dummy: u8 = 0;
    const url_rw: UrlRewriter = .{ .ctx = &dummy, .rewriteFn = testUrlRewrite };

    const src =
        \\const a = top;
        \\const b = window.location;
        \\const c = self["loca" + "tion"];
        \\const d = eval("1+1");
        \\const e = { location, top };
        \\debugger;
        \\typeof location;
        \\location++;
        \\import x from "./mod.js";
        \\const u = import.meta.url;
        \\const dyn = import("./dyn.js");
    ;
    var res = try rewrite(allocator, src, &test_cfg, &.{
        .base = "https://example.com/a.js",
        .is_module = true,
        .do_sourcemaps = true,
    }, url_rw);
    defer res.deinit(allocator);

    try std.testing.expect(std.mem.find(u8, res.js, "$wrap(top)") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "window.$sj_location") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "$prop((\"loca\" + \"tion\"))") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "eval($rewrite(\"1+1\"))") != null);
    // Both shorthand properties rewritten (fixes V3 early-return bug!)
    try std.testing.expect(std.mem.find(u8, res.js, "location:$wrap(location)") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "top:$wrap(top)") != null);
    // Debugger stripped to empty statement
    try std.testing.expect(std.mem.find(u8, res.js, "debugger") == null);
    // typeof location and location++ untouched
    try std.testing.expect(std.mem.find(u8, res.js, "typeof location;") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "location++;") != null);
    // Static import URL rewritten
    try std.testing.expect(std.mem.find(u8, res.js, "\"/scrammedjet/https://example.com/a.js|./mod.js?$module=module\"") != null);
    // import.meta and dynamic import()
    try std.testing.expect(std.mem.find(u8, res.js, "$meta(import.meta,\"https://example.com/a.js\").url") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "$import(\"https://example.com/a.js\",\"./dyn.js\")") != null);

    // Sourcemap exact round-trip unrewrite!
    const orig = try unrewrite(allocator, res.js, res.sourcemap);
    defer allocator.free(orig);
    try std.testing.expectEqualStrings(src, orig);
}

test "ASI safety and directive prologue preservation" {
    const allocator = std.testing.allocator;
    const src =
        \\"use strict"
        \\var a = 1
        \\location = "x"
        \\var f = () => location
    ;
    var res = try rewrite(allocator, src, &test_cfg, &.{
        .do_sourcemaps = true,
        .inline_sourcemap = true,
        .incumbency = .pst,
        .sourcetag = "tag123",
        .script_id = "sid456",
    }, null);
    defer res.deinit(allocator);

    // Directive stays first, followed by `;` and prelude block
    try std.testing.expect(std.mem.startsWith(u8, res.js, "\"use strict\";{const $=($pushsourcemap(\""));
    try std.testing.expect(std.mem.find(u8, res.js, "$registerrealm(\"sid456\",\"tag123\")") != null);
    // ASI semicolon inserted before `((t)=>$tryset(location,...))`
    try std.testing.expect(std.mem.find(u8, res.js, ";((t)=>$tryset(location,\"=\",t)||(location=t))(\"x\")") != null);
    // Arrow concise body has NO stray semicolon
    try std.testing.expect(std.mem.find(u8, res.js, "=> /*scramtag") != null);
}

test "incumbency stamp and lazystamp with optional chains" {
    const allocator = std.testing.allocator;
    const src =
        \\win.postMessage(1, "*");
        \\win?.postMessage?.(2);
        \\other.foo(3);
        \\(a?.b)();
    ;
    var lazy = try rewrite(allocator, src, &test_cfg, &.{
        .incumbency = .lazystamp,
    }, null);
    defer lazy.deinit(allocator);

    try std.testing.expect(std.mem.find(u8, lazy.js, "$call($tempreceiver,$tempreceiver.postMessage,1, \"*\")") != null);
    try std.testing.expect(std.mem.find(u8, lazy.js, "$tempcallee=[$tempreceiver,$tempreceiver.postMessage]") != null);
    // Non-postMessage calls untouched in lazystamp
    try std.testing.expect(std.mem.find(u8, lazy.js, "other.foo(3);") != null);

    var stamped = try rewrite(allocator, src, &test_cfg, &.{
        .incumbency = .stamp,
        .do_sourcemaps = true,
    }, null);
    defer stamped.deinit(allocator);

    try std.testing.expect(std.mem.find(u8, stamped.js, "$call($tempreceiver,$tempreceiver.foo,3)") != null);
    try std.testing.expect(std.mem.find(u8, stamped.js, "(void 0)()") != null);

    const orig = try unrewrite(allocator, stamped.js, stamped.sourcemap);
    defer allocator.free(orig);
    try std.testing.expectEqualStrings(src, orig);
}

test "destructuring rewrites and var contexts" {
    const allocator = std.testing.allocator;
    const src =
        \\var { location: x } = globalThis;
        \\var { location } = { location: "j" };
        \\if (false) var { location } = sideEffect();
        \\for (var { location } = { location: "j" }; false; ) {}
        \\({ location = parent } = {});
    ;
    var res = try rewrite(allocator, src, &test_cfg, &.{
        .destructure_rewrites = true,
        .do_sourcemaps = true,
    }, null);
    defer res.deinit(allocator);

    // Non-shorthand `var { location: x }` rewrites key to `$sj_location` (fixes V3 bug!)
    try std.testing.expect(std.mem.find(u8, res.js, "var { $sj_location: x } = globalThis;") != null);
    // Shorthand `var { location }` binds to `$temploc` and cleans up inside var declarator list
    try std.testing.expect(std.mem.find(u8, res.js, "$sj_location:$temploc") != null);
    try std.testing.expect(std.mem.find(u8, res.js, "$tempunused=($tryset(location,\"=\",$temploc)||(location=$temploc),0),location") != null);
    // Shorthand default in assignment destructuring wraps `parent` without overlapping `location`
    try std.testing.expect(std.mem.find(u8, res.js, "$sj_location:$temploc = $wrap(parent)") != null);

    const orig = try unrewrite(allocator, res.js, res.sourcemap);
    defer allocator.free(orig);
    try std.testing.expectEqualStrings(src, orig);
}

test "inline event handler top-level return and handlerPrelude" {
    const allocator = std.testing.allocator;
    const src = "if (location.href) return false;";
    var res = try rewrite(allocator, src, &test_cfg, &.{
        .is_module = false,
        .handler_prelude = "with(this){",
    }, null);
    defer res.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 0), res.errors.len);
    try std.testing.expect(std.mem.startsWith(u8, res.js, "with(this){if ($wrap(location).href) return false;"));
}
