//! web-platform-tests, run natively and through each proxy, then diffed.
//!
//! The bench serves a WPT checkout's files itself, with its own
//! `testharnessreport.js` in place of WPT's: every test posts its results
//! back. Only what a static server can run is listed - testharness pages,
//! and `.any.js`/`.window.js` tests in the window wrapper wptserve would
//! generate - and a subtest only counts against a proxy if it passed
//! natively, so a test that needs wptserve's Python handlers fails both
//! ways and drops out.

const std = @import("std");
const Io = std.Io;

fn skipped(path: []const u8) bool {
    const parts = [_][]const u8{ "/resources/", "/support/", "/tools/", "/crashtests/", "/reference/" };
    for (parts) |p| if (std.mem.find(u8, path, p) != null) return true;
    const names = [_][]const u8{ "-ref.", "-manual.", ".sub.", ".https.", "-crash.", ".optional." };
    for (names) |n| if (std.mem.find(u8, std.fs.path.basename(path), n) != null) return true;
    return false;
}

/// whether an `.any.js` test runs in a window, from its `// META: global=`
fn anyRunsInWindow(source: []const u8) bool {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var n: usize = 0;
    while (lines.next()) |line| : (n += 1) {
        if (n > 50) break;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        const prefix = "// META: global=";
        if (!std.mem.startsWith(u8, trimmed, prefix)) continue;
        var globals = std.mem.splitScalar(u8, trimmed[prefix.len..], ',');
        while (globals.next()) |g| {
            const name = std.mem.trim(u8, g, " ");
            if (std.mem.eql(u8, name, "window") or std.mem.eql(u8, name, "default")) return true;
        }
        return false;
    }
    return true;
}

/// Every runnable test under `dirs` of the checkout, as a JSON array of paths.
pub fn list(alloc: std.mem.Allocator, io: Io, root: Io.Dir, dirs: []const []const u8) ![]u8 {
    var tests: std.ArrayList([]const u8) = .empty;
    defer {
        for (tests.items) |t| alloc.free(t);
        tests.deinit(alloc);
    }

    for (dirs) |sub| {
        var dir = root.openDir(io, sub, .{ .iterate = true }) catch |err| {
            std.debug.print("wpt: no {s} in the checkout ({t})\n", .{ sub, err });
            continue;
        };
        defer dir.close(io);
        var walker = try dir.walk(alloc);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            const rel = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ sub, entry.path });
            defer alloc.free(rel);
            std.mem.replaceScalar(u8, rel, '\\', '/');
            if (skipped(rel)) continue;

            const name = entry.basename;
            if (std.mem.endsWith(u8, name, ".any.js") or std.mem.endsWith(u8, name, ".window.js")) {
                const source = dir.readFileAlloc(io, entry.path, alloc, .limited(4 * 1024 * 1024)) catch continue;
                defer alloc.free(source);
                if (std.mem.endsWith(u8, name, ".any.js") and !anyRunsInWindow(source)) continue;
                try tests.append(alloc, try std.fmt.allocPrint(alloc, "{s}.html", .{rel[0 .. rel.len - 3]}));
            } else if (std.mem.endsWith(u8, name, ".html") or std.mem.endsWith(u8, name, ".htm")) {
                const source = dir.readFileAlloc(io, entry.path, alloc, .limited(4 * 1024 * 1024)) catch continue;
                defer alloc.free(source);
                // a reftest or a page with no harness never reports
                if (std.mem.find(u8, source, "/resources/testharness.js") == null) continue;
                try tests.append(alloc, try alloc.dupe(u8, rel));
            }
        }
    }

    std.mem.sort([]const u8, tests.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var out: std.Io.Writer.Allocating = .init(alloc);
    try std.json.Stringify.value(tests.items, .{}, &out.writer);
    return out.toOwnedSlice();
}

/// The window wrapper of `X.any.js` or `X.window.js` when `rel` is its
/// `X.any.html` or `X.window.html`, as wptserve builds it; else null.
pub fn wrapper(alloc: std.mem.Allocator, io: Io, root: Io.Dir, rel: []const u8) !?[]u8 {
    const kinds = [_][]const u8{ ".any.html", ".window.html" };
    for (kinds) |kind| {
        if (!std.mem.endsWith(u8, rel, kind)) continue;
        const js_rel = try std.fmt.allocPrint(alloc, "{s}.js", .{rel[0 .. rel.len - ".html".len]});
        defer alloc.free(js_rel);
        if (std.mem.find(u8, js_rel, "..") != null) return null;
        const source = root.readFileAlloc(io, js_rel, alloc, .limited(4 * 1024 * 1024)) catch return null;
        defer alloc.free(source);

        var out: std.Io.Writer.Allocating = .init(alloc);
        const w = &out.writer;
        try w.writeAll("<!doctype html>\n<meta charset=utf-8>\n");
        var scripts: std.ArrayList([]const u8) = .empty;
        defer scripts.deinit(alloc);
        var lines = std.mem.splitScalar(u8, source, '\n');
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (!std.mem.startsWith(u8, trimmed, "// META:")) {
                if (trimmed.len == 0) continue;
                break;
            }
            const meta = std.mem.trim(u8, trimmed["// META:".len..], " ");
            if (std.mem.startsWith(u8, meta, "script=")) {
                try scripts.append(alloc, meta["script=".len..]);
            } else if (std.mem.startsWith(u8, meta, "title=")) {
                try w.print("<title>{s}</title>\n", .{meta["title=".len..]});
            } else if (std.mem.eql(u8, meta, "timeout=long")) {
                try w.writeAll("<meta name=timeout content=long>\n");
            }
        }
        try w.writeAll(
            \\<script>
            \\self.GLOBAL = { isWindow: () => true, isWorker: () => false, isShadowRealm: () => false };
            \\</script>
            \\<script src="/resources/testharness.js"></script>
            \\<script src="/resources/testharnessreport.js"></script>
            \\
        );
        for (scripts.items) |s| try w.print("<script src=\"{s}\"></script>\n", .{s});
        try w.print("<div id=log></div>\n<script src=\"{s}\"></script>\n", .{std.fs.path.basename(js_rel)});
        return try out.toOwnedSlice();
    }
    return null;
}

pub const Subtest = struct { name: []const u8, status: i64, message: ?[]const u8 = null };
pub const Report = struct {
    id: []const u8,
    status: i64,
    message: ?[]const u8 = null,
    tests: []const Subtest = &.{},
};

pub const PASS = 0;

pub const Divergence = struct { test_path: []const u8, subtest: []const u8, native: i64, proxied: ?i64, message: ?[]const u8 };

pub const Diff = struct {
    /// subtests that passed natively
    native_pass: usize = 0,
    /// of those, the ones that passed through the proxy too
    proxied_pass: usize = 0,
    /// tests that reported natively and never through the proxy
    proxied_missing: usize = 0,
    divergences: std.ArrayList(Divergence) = .empty,
};

/// What `proxied` did differently from `native`, test by test, for the
/// subtests that passed natively.
pub fn diff(
    alloc: std.mem.Allocator,
    tests: []const []const u8,
    native: *const std.StringHashMapUnmanaged(Report),
    proxied: *const std.StringHashMapUnmanaged(Report),
    native_prefix: []const u8,
    proxied_prefix: []const u8,
) !Diff {
    var d: Diff = .{};
    for (tests, 0..) |test_path, index| {
        const nid = try std.fmt.allocPrint(alloc, "{s}:{d}", .{ native_prefix, index });
        defer alloc.free(nid);
        const pid = try std.fmt.allocPrint(alloc, "{s}:{d}", .{ proxied_prefix, index });
        defer alloc.free(pid);
        const n = native.get(nid) orelse continue;
        const p = proxied.get(pid);
        if (p == null) d.proxied_missing += 1;
        for (n.tests) |st| {
            if (st.status != PASS) continue;
            d.native_pass += 1;
            const proxied_status: ?i64 = if (p) |pr| blk: {
                for (pr.tests) |pst| if (std.mem.eql(u8, pst.name, st.name)) break :blk pst.status;
                break :blk null;
            } else null;
            if (proxied_status == PASS) {
                d.proxied_pass += 1;
                continue;
            }
            const message: ?[]const u8 = if (p) |pr| blk: {
                for (pr.tests) |pst| if (std.mem.eql(u8, pst.name, st.name)) break :blk pst.message;
                break :blk pr.message;
            } else null;
            try d.divergences.append(alloc, .{
                .test_path = test_path,
                .subtest = st.name,
                .native = st.status,
                .proxied = proxied_status,
                .message = message,
            });
        }
    }
    return d;
}

test "META globals" {
    try std.testing.expect(anyRunsInWindow("// META: global=window,worker\ntest(()=>{});"));
    try std.testing.expect(!anyRunsInWindow("// META: global=worker\n"));
    try std.testing.expect(anyRunsInWindow("test(() => {});"));
    try std.testing.expect(skipped("dom/nodes/resources/x.html"));
    try std.testing.expect(skipped("url/a.sub.html"));
    try std.testing.expect(!skipped("dom/nodes/Node-cloneNode.html"));
}
