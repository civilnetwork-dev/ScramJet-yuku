//! sj-bench: Scramjet's benchmark & Web Platform Tests runner in pure Zig,
//! adapted from STomp's benchmark harness (bench/ in Fracital/powerMouse) and
//! MercuryWorkshop/WPT-diff.
//!
//!   sj-bench corpus     [--dir D]
//!       fetch the pinned script corpus (STomp's ten files, 14.9 MB)
//!   sj-bench rewrite    [--corpus D] [--repeats N]
//!       native Zig JS, CSS (ZSS), and HTML (Rem) rewriter throughput (MB/s)
//!   sj-bench size       [--stomp D]
//!       compare Scramjet runtime bundle bytes vs STomp dist/
//!   sj-bench top1000    [--limit N]
//!       inspect the built-in 1,000-site entertainment & education catalog
//!   sj-bench wpt-fetch  --wpt D [--dirs a,b,...]
//!       sparse checkout of web-platform-tests (optional; micro-WPT is built in)
//!   sj-bench run        --chrome PATH [--node PATH] [--out D] [--repeats N]
//!                       [--concurrency N]
//!                       [--scenarios size,rewrite,fixtures,spa,first-visit,memory,fidelity,wpt,sites]
//!                       [--contenders native,scramjet,stomp] [--stomp D]
//!                       [--wpt D --wpt-dirs a,b] [--sites FILE] [--sites-limit N] [--headed]
//!
//! Run from the repository root, after `bun run build`.

const std = @import("std");
const Io = std.Io;
const js = @import("js_rewriter");
const zss = @import("zss");
const rem = @import("rem");
const codec = @import("codec");
const server = @import("server.zig");
const corpus = @import("corpus.zig");
const wpt = @import("wpt.zig");
const fixtures = @import("fixtures.zig");
const top1000 = @import("top1000.zig");
const fidelity = @import("fidelity.zig");

const default_cache = "zig/packages/bench/.cache";

const default_wpt_dirs = [_][]const u8{
    "domparsing",
    "webstorage",
    "webmessaging",
    "html/webappapis/dynamic-markup-insertion",
    "html/browsers/history/the-location-interface",
    "html/browsers/history/the-history-interface",
    "css/cssom",
    "dom/nodes",
    "url",
};

fn usage() void {
    std.debug.print(
        \\usage:
        \\  sj-bench corpus    [--dir D]
        \\  sj-bench rewrite   [--corpus D] [--repeats N]
        \\  sj-bench size      [--stomp D]
        \\  sj-bench top1000   [--limit N]
        \\  sj-bench wpt-fetch --wpt D [--dirs a,b]
        \\  sj-bench run       --chrome PATH [--node PATH] [--out D] [--repeats N]
        \\                     [--concurrency N] [--scenarios s,...] [--contenders c,...]
        \\                     [--stomp D] [--wpt D --wpt-dirs a,b]
        \\                     [--sites FILE] [--sites-limit N] [--headed]
        \\
    , .{});
}

const Args = struct {
    map: std.StringHashMapUnmanaged([]const u8) = .empty,
    flags: std.StringHashMapUnmanaged(void) = .empty,

    fn get(a: Args, name: []const u8) ?[]const u8 {
        return a.map.get(name);
    }
    fn has(a: Args, name: []const u8) bool {
        return a.flags.contains(name);
    }
};

fn parseArgs(arena: std.mem.Allocator, it: anytype) !Args {
    var a: Args = .{};
    while (it.next()) |arg| {
        if (!std.mem.startsWith(u8, arg, "--")) continue;
        const name = arg[2..];
        if (std.mem.eql(u8, name, "headed") or std.mem.eql(u8, name, "verbose")) {
            try a.flags.put(arena, try arena.dupe(u8, name), {});
            continue;
        }
        const value = it.next() orelse return error.MissingValue;
        try a.map.put(arena, try arena.dupe(u8, name), try arena.dupe(u8, value));
    }
    return a;
}

fn splitList(arena: std.mem.Allocator, value: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, value, ',');
    while (it.next()) |part| {
        const t = std.mem.trim(u8, part, " ");
        if (t.len > 0) try out.append(arena, t);
    }
    return out.toOwnedSlice(arena);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var it = try init.minimal.args.iterateAllocator(arena);
    _ = it.next();
    const command = it.next() orelse return usage();
    const args = try parseArgs(arena, &it);
    const cwd = Io.Dir.cwd();

    if (std.mem.eql(u8, command, "corpus")) {
        const path = args.get("dir") orelse default_cache ++ "/corpus";
        try cwd.createDirPath(io, path);
        var dir = try cwd.openDir(io, path, .{});
        defer dir.close(io);
        try corpus.fetch(std.heap.smp_allocator, io, dir);
        std.debug.print("corpus: {d} files in {s}\n", .{ corpus.entries.len, path });
    } else if (std.mem.eql(u8, command, "rewrite")) {
        const path = args.get("corpus") orelse default_cache ++ "/corpus";
        const repeats = try std.fmt.parseInt(usize, args.get("repeats") orelse "5", 10);
        try rewriteOffline(std.heap.smp_allocator, io, cwd, path, repeats);
    } else if (std.mem.eql(u8, command, "size")) {
        try sizeCommand(std.heap.smp_allocator, io, cwd, args.get("stomp"));
    } else if (std.mem.eql(u8, command, "top1000")) {
        const limit = try std.fmt.parseInt(usize, args.get("limit") orelse "0", 10);
        const json = try top1000.toJson(arena, limit);
        std.debug.print("top1000 catalog: {d} total curated sites ({d} bytes JSON)\n", .{ top1000.totalCount(), json.len });
    } else if (std.mem.eql(u8, command, "wpt-fetch")) {
        const path = args.get("wpt") orelse return usage();
        const dirs = if (args.get("dirs")) |d| try splitList(arena, d) else &default_wpt_dirs;
        try wptFetch(arena, io, path, dirs);
    } else if (std.mem.eql(u8, command, "run")) {
        try runBrowser(arena, io, cwd, args, init.environ_map);
    } else usage();
}

// ---------------------------------------------------------------------------
// bundle size comparison (pure Zig, no browser)
// ---------------------------------------------------------------------------

const SizeBreakdown = struct {
    total_bytes: u64 = 0,
    wasm_bytes: u64 = 0,
    js_bytes: u64 = 0,
};

fn scramjetRuntimeFiles() []const []const u8 {
    return &.{
        "scramjet.js",
        "scramjet.wasm",
        "controller.api.js",
        "controller.inject.js",
        "controller.sw.js",
        "rewrite.worker.js",
    };
}

fn measureScramjetSize(io: Io, cwd: Io.Dir) SizeBreakdown {
    var b: SizeBreakdown = .{};
    var dir = cwd.openDir(io, "dist", .{}) catch return b;
    defer dir.close(io);
    for (scramjetRuntimeFiles()) |name| {
        const st = dir.statFile(io, name, .{}) catch continue;
        b.total_bytes += st.size;
        if (std.mem.endsWith(u8, name, ".wasm")) {
            b.wasm_bytes += st.size;
        } else {
            b.js_bytes += st.size;
        }
    }
    return b;
}

fn measureStompSize(io: Io, stomp_dir: Io.Dir) SizeBreakdown {
    var b: SizeBreakdown = .{};
    const files = [_][]const u8{
        "serviceWorker.js",
        "transportWorker.js",
        "rewriterLib.js",
        "rewriteWorker.js",
        "core.wasm",
        "controller.mjs",
        "injectDocument.js",
        "injectWorker.js",
    };
    for (files) |name| {
        const st = stomp_dir.statFile(io, name, .{}) catch continue;
        b.total_bytes += st.size;
        if (std.mem.endsWith(u8, name, ".wasm")) {
            b.wasm_bytes += st.size;
        } else {
            b.js_bytes += st.size;
        }
    }
    return b;
}

fn sizeCommand(_: std.mem.Allocator, io: Io, cwd: Io.Dir, stomp_path: ?[]const u8) !void {
    const sj = measureScramjetSize(io, cwd);
    std.debug.print("scramjet runtime: {d:.1} KiB total ({d:.1} KiB JS + {d:.1} KiB WASM)\n", .{
        @as(f64, @floatFromInt(sj.total_bytes)) / 1024.0,
        @as(f64, @floatFromInt(sj.js_bytes)) / 1024.0,
        @as(f64, @floatFromInt(sj.wasm_bytes)) / 1024.0,
    });
    if (stomp_path) |p| {
        var sd = try cwd.openDir(io, p, .{});
        defer sd.close(io);
        const st = measureStompSize(io, sd);
        const pct = if (st.total_bytes > 0)
            100.0 * (@as(f64, @floatFromInt(st.total_bytes)) - @as(f64, @floatFromInt(sj.total_bytes))) / @as(f64, @floatFromInt(st.total_bytes))
        else
            0.0;
        std.debug.print("stomp runtime:    {d:.1} KiB total ({d:.1} KiB JS + {d:.1} KiB WASM) | scramjet delta: {s}{d:.1}%\n", .{
            @as(f64, @floatFromInt(st.total_bytes)) / 1024.0,
            @as(f64, @floatFromInt(st.js_bytes)) / 1024.0,
            @as(f64, @floatFromInt(st.wasm_bytes)) / 1024.0,
            if (pct >= 0) "+" else "",
            pct,
        });
    }
}

// ---------------------------------------------------------------------------
// the rewriter alone (native Zig throughput: Yuku JS + ZSS CSS + Rem HTML)
// ---------------------------------------------------------------------------

fn encodeUrl(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    _: *const js.Config,
    _: *const js.Flags,
    url: []const u8,
    _: bool,
    out: *std.ArrayList(u8),
) anyerror!void {
    const encoded = try codec.percentEncodeUriComponent(allocator, url);
    defer allocator.free(encoded);
    try out.appendSlice(allocator, encoded);
}

fn encodeCssUrl(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    raw_url: []const u8,
    out: *std.ArrayList(u8),
) anyerror!void {
    try out.appendSlice(allocator, "/~/sj/bench/");
    const encoded = try codec.percentEncodeUriComponent(allocator, raw_url);
    defer allocator.free(encoded);
    try out.appendSlice(allocator, encoded);
}

fn lessF64(_: void, a: f64, b: f64) bool {
    return a < b;
}

fn median(xs: []f64) f64 {
    std.mem.sort(f64, xs, {}, lessF64);
    const n = xs.len;
    return if (n % 2 == 1) xs[n / 2] else (xs[n / 2 - 1] + xs[n / 2]) / 2;
}

fn rewriteOffline(alloc: std.mem.Allocator, io: Io, cwd: Io.Dir, path: []const u8, repeats: usize) !void {
    var dir = cwd.openDir(io, path, .{}) catch {
        std.debug.print("no corpus in {s}: run `sj-bench corpus` first\n", .{path});
        return error.NoCorpus;
    };
    defer dir.close(io);

    const cfg: js.Config = .{
        .prefix = "/~/sj/bench/",
        .wrapfn = "$scramjet$wrap",
        .wrappropertybase = "$scramjet__",
        .wrappropertyfn = "$scramjet$prop",
        .callfn = "$scramjet$call",
        .cleanrestfn = "$scramjet$clean",
        .importfn = "$scramjet$import",
        .rewritefn = "$scramjet$rewrite",
        .metafn = "$scramjet$meta",
        .pushsourcemapfn = "$scramjet$pushsourcemap",
        .registerrealmfn = "$scramjet$registerrealm",
        .trysetfn = "$scramjet$tryset",
        .templocid = "$scramjet$temploc",
        .tempreceiverid = "$scramjet$tempreceiver",
        .tempcalleeid = "$scramjet$tempcallee",
        .tempunusedid = "$scramjet$tempunused",
    };
    var dummy: u8 = 0;
    const url_rw: js.UrlRewriter = .{ .ctx = &dummy, .rewriteFn = encodeUrl };
    var rw = js.Rewriter.init(alloc);
    defer rw.deinit();

    var total_bytes: f64 = 0;
    var total_ms: f64 = 0;
    std.debug.print("{s:<14} {s:>10} {s:>10} {s:>9}\n", .{ "script", "bytes", "ms", "MB/s" });
    for (corpus.entries) |e| {
        var name_buf: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buf, "{s}.js", .{e.id});
        const source = dir.readFileAlloc(io, name, alloc, .limited(32 * 1024 * 1024)) catch continue;
        defer alloc.free(source);
        const flags: js.Flags = .{
            .base = "https://bench.test/script.js",
            .sourcetag = "benchtag001",
            .script_id = "0",
            .is_module = e.module,
            .do_sourcemaps = true,
            .destructure_rewrites = true,
        };
        const times = try alloc.alloc(f64, repeats);
        defer alloc.free(times);
        var warm = try rw.rewrite(alloc, source, &cfg, &flags, url_rw);
        warm.deinit(alloc);
        for (times) |*t| {
            const start = Io.Clock.Timestamp.now(io, .awake);
            var res = try rw.rewrite(alloc, source, &cfg, &flags, url_rw);
            t.* = @as(f64, @floatFromInt(start.untilNow(io).raw.nanoseconds)) / 1e6;
            res.deinit(alloc);
        }
        const ms = median(times);
        const bytes: f64 = @floatFromInt(source.len);
        total_bytes += bytes;
        total_ms += ms;
        std.debug.print("{s:<14} {d:>10} {d:>10.2} {d:>9.1}\n", .{ e.id, source.len, ms, bytes / 1e3 / ms });
    }
    if (total_ms > 0) std.debug.print("{s:<14} {d:>10.0} {d:>10.2} {d:>9.1}\n", .{ "all-js", total_bytes, total_ms, total_bytes / 1e3 / total_ms });

    // Also benchmark ZSS CSS and Rem HTML on realistic synthetic payloads
    const css_payload = try alloc.alloc(u8, 200 * 1024);
    defer alloc.free(css_payload);
    {
        const rule = ".card:has(> img) { background: url(\"https://cdn.example/img.png\"); color: oklch(62% 0.2 250); }\n";
        var off: usize = 0;
        while (off + rule.len <= css_payload.len) : (off += rule.len) {
            @memcpy(css_payload[off .. off + rule.len], rule);
        }
        @memset(css_payload[off..], ' ');
    }
    const css_cb: zss.UrlRewriteFn = .{ .ctx = &dummy, .rewrite = encodeCssUrl };
    const css_times = try alloc.alloc(f64, repeats);
    defer alloc.free(css_times);
    for (css_times) |*t| {
        const start = Io.Clock.Timestamp.now(io, .awake);
        const out = try zss.rewriteCss(alloc, css_payload, css_cb);
        t.* = @as(f64, @floatFromInt(start.untilNow(io).raw.nanoseconds)) / 1e6;
        alloc.free(out);
    }
    const css_ms = median(css_times);
    std.debug.print("{s:<14} {d:>10} {d:>10.2} {d:>9.1}\n", .{ "zss-css", css_payload.len, css_ms, @as(f64, @floatFromInt(css_payload.len)) / 1e3 / css_ms });

    const html_page = (try fixtures.render(alloc, "article.html", "[]")).?;
    defer alloc.free(html_page);
    const html_times = try alloc.alloc(f64, repeats);
    defer alloc.free(html_times);
    for (html_times) |*t| {
        const start = Io.Clock.Timestamp.now(io, .awake);
        var doc = try rem.parseDocument(alloc, html_page, .{});
        t.* = @as(f64, @floatFromInt(start.untilNow(io).raw.nanoseconds)) / 1e6;
        doc.deinit();
    }
    const html_ms = median(html_times);
    std.debug.print("{s:<14} {d:>10} {d:>10.2} {d:>9.1}\n", .{ "rem-html", html_page.len, html_ms, @as(f64, @floatFromInt(html_page.len)) / 1e3 / html_ms });
}

// ---------------------------------------------------------------------------
// web-platform-tests
// ---------------------------------------------------------------------------

fn runChecked(arena: std.mem.Allocator, io: Io, argv: []const []const u8) !void {
    const result = try std.process.run(arena, io, .{ .argv = argv });
    if (!result.term.success()) {
        std.debug.print("{s} failed:\n{s}\n", .{ argv[0], result.stderr });
        return error.CommandFailed;
    }
}

fn wptFetch(arena: std.mem.Allocator, io: Io, path: []const u8, dirs: []const []const u8) !void {
    const cwd = Io.Dir.cwd();
    const exists = if (cwd.access(io, path, .{})) true else |_| false;
    if (!exists) {
        try runChecked(arena, io, &.{ "git", "clone", "--depth", "1", "--filter=blob:none", "--sparse", "https://github.com/web-platform-tests/wpt", path });
    }
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ "git", "-C", path, "sparse-checkout", "set", "resources", "common" });
    try argv.appendSlice(arena, dirs);
    try runChecked(arena, io, argv.items);
    std.debug.print("wpt: {s} has resources, common and {d} test directories\n", .{ path, dirs.len });
}

// ---------------------------------------------------------------------------
// the browser scenarios
// ---------------------------------------------------------------------------

const Scenario = struct {
    name: []const u8,
    /// browser launches per contender: first-visit wants a fresh profile each time
    launches: enum { once, per_repeat },
    proxies_only: bool = false,
    use_leak_proxy: bool = false,
    timeout_s: u64,
};

const scenarios = [_]Scenario{
    .{ .name = "rewrite", .launches = .once, .timeout_s = 600 },
    .{ .name = "fixtures", .launches = .once, .timeout_s = 600 },
    .{ .name = "spa", .launches = .once, .timeout_s = 300 },
    .{ .name = "first-visit", .launches = .per_repeat, .timeout_s = 120 },
    .{ .name = "memory", .launches = .once, .timeout_s = 300 },
    .{ .name = "fidelity", .launches = .once, .use_leak_proxy = true, .timeout_s = 300 },
    .{ .name = "wpt", .launches = .once, .timeout_s = 3600 },
    .{ .name = "sites", .launches = .once, .proxies_only = true, .timeout_s = 3600 },
};

fn freePort(io: Io) !u16 {
    var l = try server.listen(io);
    defer l.server.deinit(io);
    return l.port;
}

fn waitForPort(io: Io, port: u16, timeout_ms: u64) !void {
    var waited: u64 = 0;
    while (waited < timeout_ms) : (waited += 100) {
        const address = try Io.net.IpAddress.parseIp4("127.0.0.1", port);
        if (address.connect(io, .{ .mode = .stream })) |stream| {
            stream.close(io);
            return;
        } else |_| {}
        try io.sleep(.fromMilliseconds(100), .awake);
    }
    return error.Timeout;
}

fn readSites(arena: std.mem.Allocator, io: Io, path: []const u8, limit: usize) ![]u8 {
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4 * 1024 * 1024));
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeByte('[');
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    var count: usize = 0;
    while (lines.next()) |raw| {
        if (limit > 0 and count >= limit) break;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        // `category url`
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const category = fields.next() orelse continue;
        const url = fields.next() orelse continue;
        const host_start = if (std.mem.find(u8, url, "://")) |i| i + 3 else 0;
        const host_end = std.mem.findScalarPos(u8, url, host_start, '/') orelse url.len;
        if (!first) try w.writeByte(',');
        first = false;
        count += 1;
        try w.print("{{\"id\":\"{s}\",\"category\":\"{s}\",\"url\":\"{s}\"}}", .{ url[host_start..host_end], category, url });
    }
    try w.writeByte(']');
    return out.toOwnedSlice();
}

fn runBrowser(arena: std.mem.Allocator, io: Io, cwd: Io.Dir, args: Args, environ: *std.process.Environ.Map) !void {
    const chrome = args.get("chrome") orelse environ.get("CHROME") orelse {
        std.debug.print("--chrome or $CHROME: the browser to measure in\n", .{});
        return error.NoChrome;
    };
    const node = args.get("node") orelse "node";
    const out_path = args.get("out") orelse "bench-results";
    const repeats = args.get("repeats") orelse "3";
    const concurrency = args.get("concurrency") orelse "8";
    const sites_limit = try std.fmt.parseInt(usize, args.get("sites-limit") orelse "50", 10);
    const scenario_list = try splitList(arena, args.get("scenarios") orelse "size,rewrite,fixtures,spa,first-visit,memory,fidelity,wpt");
    const contender_list = try splitList(arena, args.get("contenders") orelse "native,scramjet");
    const repeat_count = try std.fmt.parseInt(usize, repeats, 10);

    try cwd.createDirPath(io, out_path);
    const abs_out = try cwd.realPathFileAlloc(io, out_path, arena);
    var out_dir = try cwd.openDir(io, out_path, .{});
    defer out_dir.close(io);
    try out_dir.createDirPath(io, "profiles");
    const results_file = try out_dir.createFile(io, "results.jsonl", .{});
    defer results_file.close(io);

    const alloc = std.heap.smp_allocator;
    var corpus_dir: ?Io.Dir = cwd.openDir(io, default_cache ++ "/corpus", .{}) catch null;
    defer if (corpus_dir) |*d| d.close(io);
    var wpt_dir: ?Io.Dir = if (args.get("wpt")) |p| try cwd.openDir(io, p, .{}) else null;
    defer if (wpt_dir) |*d| d.close(io);
    var stomp_dir: ?Io.Dir = if (args.get("stomp")) |p| try cwd.openDir(io, p, .{}) else null;
    defer if (stomp_dir) |*d| d.close(io);

    // Pure-Zig bundle size scenario (records KiB for each proxy contender)
    if (contains(scenario_list, "size")) {
        if (contains(contender_list, "scramjet")) {
            const sj = measureScramjetSize(io, cwd);
            const line = try std.fmt.allocPrint(
                arena,
                "{{\"scenario\":\"size\",\"contender\":\"scramjet\",\"fixture\":\"runtime\",\"ms\":{d:.2},\"bytes\":{d}}}\n",
                .{ @as(f64, @floatFromInt(sj.total_bytes)) / 1024.0, sj.total_bytes },
            );
            try results_file.writeStreamingAll(io, line);
        }
        if (contains(contender_list, "stomp")) {
            if (stomp_dir) |sd| {
                const st = measureStompSize(io, sd);
                const line = try std.fmt.allocPrint(
                    arena,
                    "{{\"scenario\":\"size\",\"contender\":\"stomp\",\"fixture\":\"runtime\",\"ms\":{d:.2},\"bytes\":{d}}}\n",
                    .{ @as(f64, @floatFromInt(st.total_bytes)) / 1024.0, st.total_bytes },
                );
                try results_file.writeStreamingAll(io, line);
            }
        }
    }

    var leak_catcher: fidelity.LeakCatcher = .{ .io = io, .alloc = alloc };

    var host = try server.listen(io);
    var target = try server.listen(io);
    var target_b = try server.listen(io);
    var leak = try server.listen(io);

    var state: server.State = .{
        .io = io,
        .alloc = alloc,
        .root = cwd,
        .corpus_dir = corpus_dir,
        .wpt_dir = wpt_dir,
        .stomp_dir = stomp_dir,
        .target_port = target.port,
        .target_b_port = target_b.port,
        .leak_port = leak.port,
        .leak_catcher = &leak_catcher,
        .results = results_file,
    };
    state.corpus_json = try corpus.json(alloc, io, corpus_dir);
    const wpt_dirs = if (args.get("wpt-dirs")) |d| try splitList(arena, d) else &default_wpt_dirs;
    if (wpt_dir) |d| {
        state.wpt_list_json = try wpt.list(alloc, io, d, wpt_dirs);
    } else {
        state.wpt_list_json = try fidelity.builtinWptListJson(alloc);
    }
    if (args.get("sites")) |p| {
        state.sites_json = try readSites(arena, io, p, sites_limit);
    } else {
        state.sites_json = try top1000.toJson(alloc, sites_limit);
    }

    (try std.Thread.spawn(.{}, server.serve, .{ &state, &host })).detach();
    (try std.Thread.spawn(.{}, server.serve, .{ &state, &target })).detach();
    (try std.Thread.spawn(.{}, server.serve, .{ &state, &target_b })).detach();
    (try std.Thread.spawn(.{}, server.serveLeak, .{ &state, &leak })).detach();

    // the relay every proxy reaches the network through
    const wisp_port = try freePort(io);
    const wisp_port_str = try std.fmt.allocPrint(arena, "{d}", .{wisp_port});
    var wisp_proc = try std.process.spawn(io, .{
        .argv = &.{
            node,
            "node_modules/@mercuryworkshop/wisp-js/src/bin/server_cli.mjs",
            "--port",
            wisp_port_str,
            "--logging",
            "NONE",
            "--options",
            "{\"allow_loopback_ips\":true,\"allow_private_ips\":true}",
        },
        .stdout = .ignore,
        .stderr = .inherit,
    });
    defer {
        wisp_proc.kill(io);
    }
    try waitForPort(io, wisp_port, 10_000);
    std.debug.print(
        "bench: host :{d}, target :{d}, target_b :{d}, leak :{d}, wisp :{d}\n",
        .{ host.port, target.port, target_b.port, leak.port, wisp_port },
    );

    var run_index: usize = 0;
    for (scenarios) |sc| {
        if (!contains(scenario_list, sc.name)) continue;
        if (std.mem.eql(u8, sc.name, "rewrite") and std.mem.eql(u8, state.corpus_json, "[]")) {
            std.debug.print("bench: skipping rewrite (no corpus cached; run `sj-bench corpus`)\n", .{});
            continue;
        }
        for (contender_list) |contender| {
            if (sc.proxies_only and std.mem.eql(u8, contender, "native")) continue;
            if (std.mem.eql(u8, contender, "stomp") and stomp_dir == null) {
                std.debug.print("bench: skipping stomp (pass --stomp DIR)\n", .{});
                continue;
            }
            const launches: usize = if (sc.launches == .per_repeat) repeat_count else 1;
            for (0..launches) |k| {
                run_index += 1;
                const run = try std.fmt.allocPrint(arena, "{s}-{s}-{d}", .{ sc.name, contender, k });
                const is_native = std.mem.eql(u8, contender, "native");
                const origin_port = if (is_native) target.port else host.port;
                const url = try std.fmt.allocPrint(
                    arena,
                    "http://127.0.0.1:{d}/__bench/host?run={s}&scenario={s}&contender={s}&repeats={s}&concurrency={s}&target=http://127.0.0.1:{d}&target_b=http://127.0.0.1:{d}&wisp=ws://127.0.0.1:{d}/",
                    .{ origin_port, run, sc.name, contender, repeats, concurrency, target.port, target_b.port, wisp_port },
                );
                const profile = try std.fs.path.join(arena, &.{ abs_out, "profiles", run });
                cwd.deleteTree(io, profile) catch {};
                std.debug.print("bench: {s}\n", .{run});
                const leak_trap: ?LeakProxyOpts = if (sc.use_leak_proxy and !is_native)
                    .{ .leak_port = leak.port, .host_port = host.port, .wisp_port = wisp_port }
                else
                    null;
                try launchAndWait(arena, io, chrome, profile, url, args.has("headed"), args.has("verbose"), leak_trap, &state, run, sc.timeout_s);
                cwd.deleteTree(io, profile) catch {};
            }
        }
    }

    try writeWptResults(alloc, io, out_dir, &state);
    try report(arena, io, out_dir, &state, contender_list);
    std.debug.print("bench: results in {s}/results.md ({d} runner errors)\n", .{ out_path, state.errors });
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

const LeakProxyOpts = struct {
    leak_port: u16,
    host_port: u16,
    wisp_port: u16,
};

fn launchAndWait(
    arena: std.mem.Allocator,
    io: Io,
    chrome: []const u8,
    profile: []const u8,
    url: []const u8,
    headed: bool,
    verbose: bool,
    leak_proxy: ?LeakProxyOpts,
    state: *server.State,
    run: []const u8,
    timeout_s: u64,
) !void {
    const user_data = try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile});
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{
        chrome,
        user_data,
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-extensions",
        "--disable-background-networking",
        "--disable-component-update",
        "--disable-sync",
        "--disable-gpu",
        "--autoplay-policy=no-user-gesture-required",
        "--enable-precise-memory-info",
        "--window-size=1280,800",
    });
    if (leak_proxy) |lp| {
        try argv.append(arena, try std.fmt.allocPrint(arena, "--proxy-server=http://127.0.0.1:{d}", .{lp.leak_port}));
        try argv.append(arena, try std.fmt.allocPrint(arena, "--proxy-bypass-list=127.0.0.1:{d};127.0.0.1:{d}", .{ lp.host_port, lp.wisp_port }));
    }
    if (!headed) try argv.append(arena, "--headless=new");
    try argv.append(arena, url);

    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .stdout = if (verbose) .inherit else .ignore,
        .stderr = if (verbose) .inherit else .ignore,
    });
    defer child.kill(io);

    var waited_ms: u64 = 0;
    while (!state.isDone(run)) : (waited_ms += 50) {
        if (waited_ms > timeout_s * 1000) {
            std.debug.print("bench: {s} timed out\n", .{run});
            break;
        }
        try io.sleep(.fromMilliseconds(50), .awake);
    }
}

fn writeWptResults(alloc: std.mem.Allocator, io: Io, out_dir: Io.Dir, state: *server.State) !void {
    if (state.wpt_results.count() == 0) return;
    const file = try out_dir.createFile(io, "wpt-results.jsonl", .{});
    defer file.close(io);
    var it = state.wpt_results.iterator();
    while (it.next()) |e| {
        try file.writeStreamingAll(io, e.value_ptr.*);
        try file.writeStreamingAll(io, "\n");
    }
    _ = alloc;
}

// ---------------------------------------------------------------------------
// the report
// ---------------------------------------------------------------------------

const Probe = struct {
    title: ?[]const u8 = null,
    text: ?f64 = null,
    elements: ?f64 = null,
    media: ?f64 = null,
    @"error": ?[]const u8 = null,
};

const Result = struct {
    scenario: []const u8 = "",
    contender: []const u8 = "",
    fixture: []const u8 = "",
    category: ?[]const u8 = null,
    ms: ?f64 = null,
    mbps: ?f64 = null,
    bytes: ?f64 = null,
    @"error": ?[]const u8 = null,
    message: ?[]const u8 = null,
    probe: ?Probe = null,
};

fn sitePassed(r: Result) bool {
    const p = r.probe orelse return false;
    if (p.@"error" != null) return false;
    if (p.title) |t| {
        if (std.mem.find(u8, t, "Just a moment") != null or
            std.mem.find(u8, t, "Access Denied") != null or
            std.mem.find(u8, t, "Attention Required") != null)
        {
            return false;
        }
    }
    const text = p.text orelse 0;
    const elems = p.elements orelse 0;
    const media = p.media orelse 0;
    return text >= 120 or (elems >= 80 and (text > 0 or media > 0)) or media > 0;
}

fn medianFor(
    arena: std.mem.Allocator,
    results: []const Result,
    sc: []const u8,
    contender: []const u8,
    fx: []const u8,
    use_mbps: bool,
) !?f64 {
    var values: std.ArrayList(f64) = .empty;
    for (results) |r| {
        if (!std.mem.eql(u8, r.scenario, sc) or !std.mem.eql(u8, r.contender, contender) or !std.mem.eql(u8, r.fixture, fx)) continue;
        const v = if (use_mbps) r.mbps else r.ms;
        if (v) |x| try values.append(arena, x);
    }
    if (values.items.len == 0) return null;
    return median(values.items);
}

fn report(arena: std.mem.Allocator, io: Io, out_dir: Io.Dir, state: *server.State, contenders: []const []const u8) !void {
    const lines_text = try out_dir.readFileAlloc(io, "results.jsonl", arena, .limited(256 * 1024 * 1024));
    var results: std.ArrayList(Result) = .empty;
    var lines = std.mem.splitScalar(u8, lines_text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSliceLeaky(Result, arena, line, .{ .ignore_unknown_fields = true }) catch continue;
        try results.append(arena, parsed);
    }

    const compare_stomp = contains(contenders, "scramjet") and contains(contenders, "stomp");

    var md: std.Io.Writer.Allocating = .init(arena);
    const w = &md.writer;
    try w.writeAll("# sj-bench results\n\nMedians of the repeats. Each contender ran in a fresh browser profile.\n");

    const tables = [_]struct { name: []const u8, unit: []const u8, higher_is_better: bool }{
        .{ .name = "size", .unit = "KiB, lower is better", .higher_is_better = false },
        .{ .name = "fixtures", .unit = "ms, lower is better", .higher_is_better = false },
        .{ .name = "spa", .unit = "ms/nav, lower is better", .higher_is_better = false },
        .{ .name = "first-visit", .unit = "ms, lower is better", .higher_is_better = false },
        .{ .name = "memory", .unit = "ms (20 cross-origin frames), lower is better", .higher_is_better = false },
        .{ .name = "rewrite", .unit = "MB/s, higher is better", .higher_is_better = true },
    };

    for (tables) |t| {
        var fixtures_seen: std.ArrayList([]const u8) = .empty;
        for (results.items) |r| {
            if (!std.mem.eql(u8, r.scenario, t.name) or r.ms == null) continue;
            if (!contains(fixtures_seen.items, r.fixture)) try fixtures_seen.append(arena, r.fixture);
        }
        if (fixtures_seen.items.len == 0) continue;

        try w.print("\n## {s} ({s})\n\n| fixture |", .{ t.name, t.unit });
        for (contenders) |c| try w.print(" {s} |", .{c});
        if (compare_stomp) try w.writeAll(" vs STomp | >=25% gate |");
        try w.writeAll("\n|---|");
        for (contenders) |_| try w.writeAll("---|");
        if (compare_stomp) try w.writeAll("---|---|");
        try w.writeByte('\n');

        for (fixtures_seen.items) |fx| {
            try w.print("| {s} |", .{fx});
            for (contenders) |c| {
                const v = try medianFor(arena, results.items, t.name, c, fx, t.higher_is_better);
                if (v) |x| try w.print(" {d:.1} |", .{x}) else try w.writeAll(" - |");
            }
            if (compare_stomp) {
                const sj_v = try medianFor(arena, results.items, t.name, "scramjet", fx, t.higher_is_better);
                const st_v = try medianFor(arena, results.items, t.name, "stomp", fx, t.higher_is_better);
                if (sj_v != null and st_v != null and st_v.? > 0) {
                    const gain = if (t.higher_is_better)
                        100.0 * (sj_v.? - st_v.?) / st_v.?
                    else
                        100.0 * (st_v.? - sj_v.?) / st_v.?;
                    try w.print(" {s}{d:.1}% | {s} |", .{ if (gain >= 0) "+" else "", gain, if (gain >= 25.0) "PASS" else "BELOW 25%" });
                } else {
                    try w.writeAll(" - | - |");
                }
            }
            try w.writeByte('\n');
        }
    }

    // fidelity + escape-leak battery
    var any_fidelity = false;
    for (results.items) |r| any_fidelity = any_fidelity or std.mem.eql(u8, r.scenario, "fidelity");
    if (any_fidelity) {
        try w.writeAll("\n## fidelity & escape-leak battery\n\n| contender | core checks | network leaks | details |\n|---|---|---|---|\n");
        for (contenders) |c| {
            var core_pass: f64 = 0;
            var core_total: f64 = 0;
            var leaks: f64 = 0;
            var core_err: ?[]const u8 = null;
            var leak_err: ?[]const u8 = null;
            var seen = false;
            for (results.items) |r| {
                if (!std.mem.eql(u8, r.scenario, "fidelity") or !std.mem.eql(u8, r.contender, c)) continue;
                seen = true;
                if (std.mem.eql(u8, r.fixture, "core")) {
                    core_pass = r.ms orelse 0;
                    core_total = r.bytes orelse 0;
                    core_err = r.@"error";
                } else if (std.mem.eql(u8, r.fixture, "leaks")) {
                    leaks = r.ms orelse 0;
                    leak_err = r.@"error";
                }
            }
            if (!seen) continue;
            try w.print("| {s} | {d:.0}/{d:.0} | {d:.0} | {s} |\n", .{
                c,
                core_pass,
                core_total,
                leaks,
                core_err orelse leak_err orelse "ok",
            });
        }
    }

    // sites: whether each loads through the proxy with content in it
    var any_sites = false;
    for (results.items) |r| any_sites = any_sites or std.mem.eql(u8, r.scenario, "sites");
    if (any_sites) {
        try w.writeAll("\n## sites (loaded through the proxy with content: text or media)\n\n| contender | passed | of | load ms (median) |\n|---|---|---|---|\n");
        for (contenders) |c| {
            var passed: usize = 0;
            var total: usize = 0;
            var times: std.ArrayList(f64) = .empty;
            for (results.items) |r| {
                if (!std.mem.eql(u8, r.scenario, "sites") or !std.mem.eql(u8, r.contender, c)) continue;
                total += 1;
                if (sitePassed(r)) passed += 1;
                if (r.ms) |ms| try times.append(arena, ms);
            }
            if (total == 0) continue;
            try w.print("| {s} | {d} | {d} | {d:.0} |\n", .{ c, passed, total, if (times.items.len > 0) median(times.items) else 0 });
        }
        try w.writeAll("\nFailed:\n\n");
        for (results.items) |r| {
            if (!std.mem.eql(u8, r.scenario, "sites") or sitePassed(r)) continue;
            try w.print("- {s} {s}: {s}\n", .{ r.contender, r.fixture, r.@"error" orelse "no content" });
        }
    }

    try wptReport(arena, w, state, contenders);

    var errors_any = false;
    for (results.items) |r| {
        if (r.message) |m| {
            if (!errors_any) try w.writeAll("\n## runner errors\n\n");
            errors_any = true;
            try w.print("- {s} {s}: `{s}`\n", .{ r.scenario, r.contender, m[0..@min(m.len, 300)] });
        }
    }

    try out_dir.writeFile(io, .{ .sub_path = "results.md", .data = md.written() });
}

fn wptReport(arena: std.mem.Allocator, w: *std.Io.Writer, state: *server.State, contenders: []const []const u8) !void {
    if (state.wpt_results.count() == 0) return;
    const tests = try std.json.parseFromSliceLeaky([]const []const u8, arena, state.wpt_list_json, .{});

    var by_contender: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(wpt.Report)) = .empty;
    var it = state.wpt_results.iterator();
    while (it.next()) |e| {
        const rep = std.json.parseFromSliceLeaky(wpt.Report, arena, e.value_ptr.*, .{ .ignore_unknown_fields = true }) catch continue;
        const colon = std.mem.findScalar(u8, rep.id, ':') orelse continue;
        const gop = try by_contender.getOrPut(arena, rep.id[0..colon]);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.put(arena, rep.id, rep);
    }
    const native = by_contender.getPtr("native") orelse return;

    try w.print("\n## web-platform-tests ({d} tests)\n\nOf the subtests that pass natively, how many pass through the proxy.\n\n| contender | pass natively | pass proxied | score | tests never reported |\n|---|---|---|---|---|\n", .{tests.len});
    for (contenders) |c| {
        if (std.mem.eql(u8, c, "native")) continue;
        const proxied = by_contender.getPtr(c) orelse continue;
        const d = try wpt.diff(arena, tests, native, proxied, "native", c);
        const score: f64 = if (d.native_pass == 0) 0 else 100 * @as(f64, @floatFromInt(d.proxied_pass)) / @as(f64, @floatFromInt(d.native_pass));
        try w.print("| {s} | {d} | {d} | {d:.1}% | {d} |\n", .{ c, d.native_pass, d.proxied_pass, score, d.proxied_missing });
    }
    for (contenders) |c| {
        if (std.mem.eql(u8, c, "native")) continue;
        const proxied = by_contender.getPtr(c) orelse continue;
        const d = try wpt.diff(arena, tests, native, proxied, "native", c);
        if (d.divergences.items.len == 0) continue;
        try w.print("\n### {s}: subtests that pass natively and not through it\n\n", .{c});
        for (d.divergences.items[0..@min(d.divergences.items.len, 400)]) |dv| {
            try w.print("- `{s}` {s}: {s}\n", .{
                dv.test_path,
                dv.subtest[0..@min(dv.subtest.len, 160)],
                if (dv.proxied == null) "did not run" else if (dv.message) |m| m[0..@min(m.len, 160)] else "failed",
            });
        }
    }
}

test "sj-bench submodules compile and pass" {
    _ = fixtures;
    _ = corpus;
    _ = wpt;
    _ = top1000;
    _ = fidelity;
}
