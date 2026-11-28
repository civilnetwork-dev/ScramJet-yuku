//! Native JS rewriter CLI, with the options and defaults of the Rust
//! rewriter's `native` crate it replaces, so the two can be run side by side
//! on one corpus and their output compared byte for byte.
//!
//!   sj-js-rewrite rewrite <file> [--is-module] [--do-sourcemaps]
//!       [--inline-sourcemap] [--capture-errors] [--disable-computed-wrap]
//!       [--destructure-rewrites] [--incumbency pst|stamp|lazystamp|none]
//!   sj-js-rewrite bench <file> <iterations> [the same options]
//!
//! `rewrite` writes the rewritten JS to stdout, or to `$SJ_JS_OUT`, and the
//! sourcemap to `$SJ_MAP_OUT` when that is set.
const std = @import("std");
const js_rewriter = @import("js_rewriter");

/// The native crate's URL rewriter: the specifier percent-encoded as
/// `urlencoding::encode` does, every byte but `A-Za-z0-9-_.~`.
fn encodeUrl(
    _: *anyopaque,
    allocator: std.mem.Allocator,
    _: *const js_rewriter.Config,
    _: *const js_rewriter.Flags,
    url: []const u8,
    _: bool,
    out: *std.ArrayList(u8),
) anyerror!void {
    const hex = "0123456789ABCDEF";
    for (url) |c| {
        switch (c) {
            'A'...'Z', 'a'...'z', '0'...'9', '-', '_', '.', '~' => try out.append(allocator, c),
            else => {
                try out.append(allocator, '%');
                try out.append(allocator, hex[c >> 4]);
                try out.append(allocator, hex[c & 15]);
            },
        }
    }
}

fn usage() void {
    std.debug.print(
        "usage: sj-js-rewrite rewrite <file> [options]\n" ++
            "       sj-js-rewrite bench <file> <iterations> [options]\n",
        .{},
    );
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(allocator);
    defer args.deinit();
    _ = args.next(); // program name

    const command = args.next() orelse return usage();
    const is_bench = std.mem.eql(u8, command, "bench");
    if (!is_bench and !std.mem.eql(u8, command, "rewrite")) return usage();

    const file_path = args.next() orelse return usage();
    var iterations: u32 = 0;
    if (is_bench) {
        const n = args.next() orelse return usage();
        iterations = try std.fmt.parseInt(u32, n, 10);
    }

    var flags: js_rewriter.Flags = .{
        .base = "https://google.com/glorngle/si.js",
        .sourcetag = "glongle1",
        .script_id = "0",
        .destructure_rewrites = false,
    };
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--is-module")) {
            flags.is_module = true;
        } else if (std.mem.eql(u8, arg, "--do-sourcemaps")) {
            flags.do_sourcemaps = true;
        } else if (std.mem.eql(u8, arg, "--inline-sourcemap")) {
            flags.inline_sourcemap = true;
        } else if (std.mem.eql(u8, arg, "--capture-errors")) {
            flags.capture_errors = true;
        } else if (std.mem.eql(u8, arg, "--disable-computed-wrap")) {
            flags.disable_computed_wrap = true;
        } else if (std.mem.eql(u8, arg, "--destructure-rewrites")) {
            flags.destructure_rewrites = true;
        } else if (std.mem.eql(u8, arg, "--incumbency")) {
            const mode = args.next() orelse return usage();
            flags.incumbency = js_rewriter.IncumbencyMode.fromSlice(mode) orelse return usage();
        } else {
            std.debug.print("unknown option: {s}\n", .{arg});
            return usage();
        }
    }

    const input = try std.Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .limited(256 * 1024 * 1024));
    defer allocator.free(input);

    const cfg: js_rewriter.Config = .{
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
    var dummy: u8 = 0;
    const url_rewriter: js_rewriter.UrlRewriter = .{ .ctx = &dummy, .rewriteFn = encodeUrl };

    var rw = js_rewriter.Rewriter.init(allocator);
    defer rw.deinit();

    if (is_bench) {
        const start = std.Io.Clock.Timestamp.now(io, .awake);
        var total_out: usize = 0;
        for (0..iterations) |_| {
            var res = try rw.rewrite(allocator, input, &cfg, &flags, url_rewriter);
            total_out += res.js.len;
            res.deinit(allocator);
        }
        const ns: f64 = @floatFromInt(start.untilNow(io).raw.nanoseconds);
        const iters: f64 = @floatFromInt(@max(iterations, 1));
        const mb = @as(f64, @floatFromInt(input.len)) * iters / (1024.0 * 1024.0);
        std.debug.print("iterations: {d}\navg time: {d:.3}ms\nthroughput: {d:.1} MB/s\nout bytes: {d}\n", .{
            iterations,
            ns / 1e6 / iters,
            mb / (ns / 1e9),
            total_out / @max(iterations, 1),
        });
        return;
    }

    var res = try rw.rewrite(allocator, input, &cfg, &flags, url_rewriter);
    defer res.deinit(allocator);

    const cwd = std.Io.Dir.cwd();
    if (init.environ_map.get("SJ_MAP_OUT")) |path| {
        try cwd.writeFile(io, .{ .sub_path = path, .data = res.sourcemap });
    }
    if (init.environ_map.get("SJ_JS_OUT")) |path| {
        try cwd.writeFile(io, .{ .sub_path = path, .data = res.js });
    } else {
        var stdout_buf: [65536]u8 = undefined;
        var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
        try stdout_w.interface.writeAll(res.js);
        try stdout_w.interface.flush();
    }
    for (res.errors) |e| std.debug.print("error: {s}\n", .{e});
}
