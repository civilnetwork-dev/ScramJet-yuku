//! The bench's HTTP server: the contenders' host pages and bundles, the
//! fixtures, the script corpus, the fidelity & escape-leak suite, and either
//! a full web-platform-tests checkout or the built-in zero-clone Micro-WPT
//! suite. It listens on four loopback ports:
//! - host port (a proxy's own origin)
//! - target port (primary origin for fixtures, corpus, fidelity, and WPT)
//! - target_b port (cross-origin target for 20-iframe memory & fidelity CORS/Worker checks)
//! - leak port (HTTP proxy trap passed via Chrome `--proxy-server` during fidelity)

const std = @import("std");
const Io = std.Io;
const fixtures = @import("fixtures.zig");
const wpt = @import("wpt.zig");
const fidelity = @import("fidelity.zig");

const host_html = @embedFile("assets/host.html");
const runner_js = @embedFile("assets/runner.js");
const sw_js = @embedFile("assets/sw.js");
const testharnessreport_js = @embedFile("assets/testharnessreport.js");

pub const Contender = enum {
    native,
    scramjet,
    stomp,

    /// what the host page loads before the runner
    fn scripts(c: Contender) []const u8 {
        return switch (c) {
            .native => "",
            .scramjet =>
            \\<script src="/scramjet/scramjet.js"></script>
            \\<script src="/scramjet/controller.api.js"></script>
            ,
            .stomp => "",
        };
    }
};

pub const State = struct {
    io: Io,
    alloc: std.mem.Allocator,
    mutex: Io.Mutex = .init,

    /// the repository root, where dist/ and node_modules/ are
    root: Io.Dir,
    /// where the corpus files are cached
    corpus_dir: ?Io.Dir,
    corpus_json: []const u8 = "[]",
    /// a web-platform-tests checkout, served at the target port's root (optional; falls back to Micro-WPT)
    wpt_dir: ?Io.Dir,
    wpt_list_json: []const u8 = "[]",
    sites_json: []const u8 = "[]",
    /// an extracted @sysce/stomp package's dist/
    stomp_dir: ?Io.Dir,

    target_port: u16 = 0,
    target_b_port: u16 = 0,
    leak_port: u16 = 0,
    leak_catcher: ?*fidelity.LeakCatcher = null,

    results: Io.File,
    /// runs the runner has posted `done` for
    done: std.StringHashMapUnmanaged(void) = .empty,
    /// every test's report, by the id the runner gave it
    wpt_results: std.StringHashMapUnmanaged([]const u8) = .empty,
    errors: usize = 0,

    fn lock(s: *State) void {
        s.mutex.lockUncancelable(s.io);
    }
    fn unlock(s: *State) void {
        s.mutex.unlock(s.io);
    }

    pub fn isDone(s: *State, run: []const u8) bool {
        s.lock();
        defer s.unlock();
        return s.done.contains(run);
    }

    fn appendResult(s: *State, line: []const u8) void {
        s.lock();
        defer s.unlock();
        s.results.writeStreamingAll(s.io, line) catch {};
        s.results.writeStreamingAll(s.io, "\n") catch {};
    }
};

pub const Listener = struct {
    server: Io.net.Server,
    port: u16,
};

pub fn listen(io: Io) !Listener {
    const address = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
    const server = try address.listen(io, .{ .reuse_address = true });

    return .{ .server = server, .port = server.socket.address.getPort() };
}

/// Accepts on `listener` until the process ends, a thread per connection.
pub fn serve(state: *State, listener: *Listener) void {
    while (true) {
        const stream = listener.server.accept(state.io) catch continue;
        const thread = std.Thread.spawn(.{}, handleConnection, .{ state, stream }) catch {
            stream.close(state.io);
            continue;
        };
        thread.detach();
    }
}

/// Accepts on the leak-catcher proxy port; every request received directly from
/// Chrome outside the proxy host is recorded as a network escape leak.
pub fn serveLeak(state: *State, listener: *Listener) void {
    while (true) {
        const stream = listener.server.accept(state.io) catch continue;
        const thread = std.Thread.spawn(.{}, handleLeakConnection, .{ state, stream }) catch {
            stream.close(state.io);
            continue;
        };
        thread.detach();
    }
}

fn handleLeakConnection(state: *State, stream: Io.net.Stream) void {
    defer stream.close(state.io);
    var recv_buf: [16 * 1024]u8 = undefined;
    var send_buf: [16 * 1024]u8 = undefined;
    var conn_reader = stream.reader(state.io, &recv_buf);
    var conn_writer = stream.writer(state.io, &send_buf);
    var server = std.http.Server.init(&conn_reader.interface, &conn_writer.interface);

    while (true) {
        var request = server.receiveHead() catch return;
        const target = request.head.target;
        if (state.leak_catcher) |lc| {
            lc.record(@tagName(request.head.method), target);
        }
        const q = std.mem.findScalar(u8, target, '?');
        const query = if (q) |i| target[i + 1 ..] else "";
        respondLeakPayload(&request, query, "leaked") catch return;
        if (!request.head.keep_alive) return;
    }
}

fn respondLeakPayload(request: *std.http.Server.Request, query: []const u8, text_body: []const u8) !void {
    const t = queryParam(query, "t") orelse "text";
    if (std.mem.eql(u8, t, "img")) {
        return request.respond(&fidelity.png_1x1, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "image/png" },
                .{ .name = "cache-control", .value = "no-store" },
                .{ .name = "access-control-allow-origin", .value = "*" },
            },
        });
    }
    const ctype: []const u8 = if (std.mem.eql(u8, t, "css"))
        "text/css"
    else if (std.mem.eql(u8, t, "js"))
        "text/javascript"
    else
        "text/plain";
    const body: []const u8 = if (std.mem.eql(u8, t, "css") or std.mem.eql(u8, t, "js")) "" else text_body;
    try request.respond(body, .{
        .status = .ok,
        .extra_headers = &.{
            .{ .name = "content-type", .value = ctype },
            .{ .name = "cache-control", .value = "no-store" },
            .{ .name = "access-control-allow-origin", .value = "*" },
        },
    });
}

fn handleConnection(state: *State, stream: Io.net.Stream) void {
    defer stream.close(state.io);
    var recv_buf: [64 * 1024]u8 = undefined;
    var send_buf: [64 * 1024]u8 = undefined;
    var conn_reader = stream.reader(state.io, &recv_buf);
    var conn_writer = stream.writer(state.io, &send_buf);
    var server = std.http.Server.init(&conn_reader.interface, &conn_writer.interface);

    while (true) {
        var request = server.receiveHead() catch return;
        handleRequest(state, &request) catch return;
        if (!request.head.keep_alive) return;
    }
}

fn contentType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    const types = [_][2][]const u8{
        .{ ".html", "text/html; charset=utf-8" },
        .{ ".htm", "text/html; charset=utf-8" },
        .{ ".xhtml", "application/xhtml+xml" },
        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".mjs", "text/javascript; charset=utf-8" },
        .{ ".css", "text/css; charset=utf-8" },
        .{ ".json", "application/json" },
        .{ ".wasm", "application/wasm" },
        .{ ".svg", "image/svg+xml" },
        .{ ".png", "image/png" },
        .{ ".txt", "text/plain; charset=utf-8" },
        .{ ".xml", "application/xml" },
    };
    for (types) |t| if (std.ascii.eqlIgnoreCase(ext, t[0])) return t[1];
    return "application/octet-stream";
}

fn respondCache(
    request: *std.http.Server.Request,
    status: std.http.Status,
    body: []const u8,
    ctype: []const u8,
    cache_control: []const u8,
) !void {
    try request.respond(body, .{
        .status = status,
        .extra_headers = &.{
            .{ .name = "content-type", .value = ctype },
            .{ .name = "cache-control", .value = cache_control },
        },
    });
}

fn respond(request: *std.http.Server.Request, status: std.http.Status, body: []const u8, ctype: []const u8) !void {
    try respondCache(request, status, body, ctype, "no-store");
}

fn notFound(request: *std.http.Server.Request) !void {
    try respond(request, .not_found, "not found", "text/plain");
}

fn serveFileCache(
    state: *State,
    request: *std.http.Server.Request,
    dir: Io.Dir,
    sub_path: []const u8,
    cache_control: []const u8,
) !void {
    // a loopback server, but never a way out of the directory it serves
    if (sub_path.len == 0 or std.mem.find(u8, sub_path, "..") != null) return notFound(request);
    const data = dir.readFileAlloc(state.io, sub_path, state.alloc, .limited(256 * 1024 * 1024)) catch
        return notFound(request);
    defer state.alloc.free(data);
    try respondCache(request, .ok, data, contentType(sub_path), cache_control);
}

fn serveFile(state: *State, request: *std.http.Server.Request, dir: Io.Dir, sub_path: []const u8) !void {
    try serveFileCache(state, request, dir, sub_path, "no-store");
}

fn queryParam(query: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.findScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) return pair[eq + 1 ..];
    }
    return null;
}

/// `%xx` decoded, in place
fn percentDecode(buf: []u8) []u8 {
    var w: usize = 0;
    var r: usize = 0;
    while (r < buf.len) : (r += 1) {
        if (buf[r] == '%' and r + 2 < buf.len) {
            if (std.fmt.parseInt(u8, buf[r + 1 .. r + 3], 16)) |b| {
                buf[w] = b;
                w += 1;
                r += 2;
                continue;
            } else |_| {}
        }
        buf[w] = if (buf[r] == '+') ' ' else buf[r];
        w += 1;
    }
    return buf[0..w];
}

fn readBody(state: *State, request: *std.http.Server.Request) ![]u8 {
    var body_buf: [16 * 1024]u8 = undefined;
    const reader = try request.readerExpectContinue(&body_buf);
    return reader.allocRemaining(state.alloc, .limited(64 * 1024 * 1024));
}

/// the `run` field of a report, which the runner puts first
fn runOf(alloc: std.mem.Allocator, body: []const u8) ?[]const u8 {
    const parsed = std.json.parseFromSlice(struct { run: []const u8 }, alloc, body, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    defer parsed.deinit();
    return alloc.dupe(u8, parsed.value.run) catch null;
}

fn handleFidelity(
    state: *State,
    request: *std.http.Server.Request,
    path: []const u8,
    query: []const u8,
    method: std.http.Method,
    req_body: []const u8,
) !void {
    const alloc = state.alloc;
    const sub = path["/fidelity/".len..];

    if (std.mem.eql(u8, sub, "px.png")) {
        return respond(request, .ok, &fidelity.png_1x1, "image/png");
    }
    if (std.mem.eql(u8, sub, "worker.js")) {
        return respond(request, .ok, "self.onmessage=(e)=>postMessage(e.data);", "text/javascript");
    }
    if (std.mem.eql(u8, sub, "sse")) {
        // Deliberately omits Access-Control-Allow-Origin so cross-origin EventSource tests CORS enforcement
        return respond(request, .ok, "event: named\ndata: hi\n\ndata: ok\n\n", "text/event-stream");
    }
    if (std.mem.eql(u8, sub, "echo")) {
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        const w = &out.writer;
        try w.print("{{\"method\":\"{s}\",\"path\":", .{@tagName(method)});
        try std.json.Stringify.value(path, .{}, w);
        try w.writeAll(",\"query\":");
        try std.json.Stringify.value(query, .{}, w);
        try w.writeAll(",\"body\":");
        try std.json.Stringify.value(req_body, .{}, w);
        try w.writeByte('}');
        if (queryParam(query, "hdr") != null) {
            return request.respond(out.written(), .{
                .status = .ok,
                .extra_headers = &.{
                    .{ .name = "content-type", .value = "application/json" },
                    .{ .name = "cache-control", .value = "no-store" },
                    .{ .name = "x-fid", .value = "1" },
                },
            });
        }
        return respond(request, .ok, out.written(), "application/json");
    }
    if (std.mem.eql(u8, sub, "redirect")) {
        const raw = queryParam(query, "to") orelse "/fidelity/echo";
        const buf = try alloc.dupe(u8, raw);
        defer alloc.free(buf);
        const dest = percentDecode(buf);
        return request.respond("", .{
            .status = .found,
            .extra_headers = &.{
                .{ .name = "location", .value = dest },
                .{ .name = "cache-control", .value = "no-store" },
            },
        });
    }
    if (std.mem.eql(u8, sub, "set-cookie")) {
        const raw = queryParam(query, "c") orelse "fid=1; Path=/";
        const buf = try alloc.dupe(u8, raw);
        defer alloc.free(buf);
        const cookie = percentDecode(buf);
        return request.respond("ok", .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "set-cookie", .value = cookie },
                .{ .name = "content-type", .value = "text/plain" },
                .{ .name = "cache-control", .value = "no-store" },
            },
        });
    }

    const run_raw = queryParam(query, "run") orelse "fid";
    const run_buf = try alloc.dupe(u8, run_raw);
    defer alloc.free(run_buf);
    const run = percentDecode(run_buf);

    var target_buf: [64]u8 = undefined;
    const target_origin = try std.fmt.bufPrint(&target_buf, "http://127.0.0.1:{d}", .{state.target_port});
    var other_buf: [64]u8 = undefined;
    const other_origin = try std.fmt.bufPrint(&other_buf, "http://127.0.0.1:{d}", .{
        if (state.target_b_port != 0) state.target_b_port else state.target_port,
    });

    if (std.mem.eql(u8, sub, "leak-refresh.html")) {
        const page = (try fidelity.renderFidelityPage(alloc, sub, target_origin, other_origin, run)) orelse
            return notFound(request);
        defer alloc.free(page);
        const refresh_hdr = try std.fmt.allocPrint(alloc, "0; url={s}/leak/refresh-header?run={s}", .{ target_origin, run });
        defer alloc.free(refresh_hdr);
        return request.respond(page, .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "text/html; charset=utf-8" },
                .{ .name = "cache-control", .value = "no-store" },
                .{ .name = "refresh", .value = refresh_hdr },
            },
        });
    }

    if (try fidelity.renderFidelityPage(alloc, sub, target_origin, other_origin, run)) |page| {
        defer alloc.free(page);
        return respond(request, .ok, page, "text/html; charset=utf-8");
    }
    return notFound(request);
}

fn handleRequest(state: *State, request: *std.http.Server.Request) !void {
    const alloc = state.alloc;
    // the head's strings go when the body is read: copy what is needed
    const target = try alloc.dupe(u8, request.head.target);
    defer alloc.free(target);
    const method = request.head.method;

    const q = std.mem.findScalar(u8, target, '?');
    const path = target[0 .. q orelse target.len];
    const query = if (q) |i| target[i + 1 ..] else "";

    if (method == .POST) {
        const body = try readBody(state, request);
        defer alloc.free(body);
        if (std.mem.startsWith(u8, path, "/fidelity/")) {
            return handleFidelity(state, request, path, query, method, body);
        }
        if (std.mem.startsWith(u8, path, "/leak/")) {
            return respondLeakPayload(request, query, "proxied");
        }
        if (std.mem.eql(u8, path, "/__bench/result")) {
            state.appendResult(body);
        } else if (std.mem.eql(u8, path, "/__bench/error")) {
            state.appendResult(body);
            state.lock();
            state.errors += 1;
            state.unlock();
            std.debug.print("runner error: {s}\n", .{body});
        } else if (std.mem.eql(u8, path, "/__bench/done")) {
            if (runOf(alloc, body)) |run| {
                state.lock();
                defer state.unlock();
                state.done.put(alloc, run, {}) catch {};
            }
        } else if (std.mem.eql(u8, path, "/__bench/wpt-result")) {
            const parsed = std.json.parseFromSlice(struct { id: []const u8 }, alloc, body, .{
                .ignore_unknown_fields = true,
            }) catch return respond(request, .bad_request, "", "text/plain");
            defer parsed.deinit();
            const id = try alloc.dupe(u8, parsed.value.id);
            const copy = try alloc.dupe(u8, body);
            state.lock();
            defer state.unlock();
            state.wpt_results.put(alloc, id, copy) catch {};
        } else return notFound(request);
        return respond(request, .ok, "", "text/plain");
    }

    if (std.mem.eql(u8, path, "/__bench/host")) {
        const contender = std.meta.stringToEnum(Contender, queryParam(query, "contender") orelse "") orelse
            return respond(request, .bad_request, "unknown contender", "text/plain");
        const page = try std.mem.replaceOwned(u8, alloc, host_html, "<!--CONTENDER-->", contender.scripts());
        defer alloc.free(page);
        return respond(request, .ok, page, "text/html; charset=utf-8");
    }
    if (std.mem.eql(u8, path, "/__bench/runner.js")) return respond(request, .ok, runner_js, "text/javascript");
    if (std.mem.eql(u8, path, "/sw.js")) return respondCache(request, .ok, sw_js, "text/javascript", "no-cache");
    if (std.mem.eql(u8, path, "/__bench/corpus")) return respond(request, .ok, state.corpus_json, "application/json");
    if (std.mem.eql(u8, path, "/__bench/wpt-list")) return respond(request, .ok, state.wpt_list_json, "application/json");
    if (std.mem.eql(u8, path, "/__bench/sites")) return respond(request, .ok, state.sites_json, "application/json");
    if (std.mem.eql(u8, path, "/__bench/leaks")) {
        const raw = queryParam(query, "run") orelse "";
        const buf = try alloc.dupe(u8, raw);
        defer alloc.free(buf);
        const run = percentDecode(buf);
        const json = if (state.leak_catcher) |lc| try lc.toJson(alloc, run) else try alloc.dupe(u8, "[]");
        defer alloc.free(json);
        return respond(request, .ok, json, "application/json");
    }
    if (std.mem.eql(u8, path, "/__bench/wpt-done")) {
        var out: std.Io.Writer.Allocating = .init(alloc);
        defer out.deinit();
        const w = &out.writer;
        try w.writeByte('[');
        state.lock();
        defer state.unlock();
        var it = state.wpt_results.keyIterator();
        var first = true;
        while (it.next()) |k| {
            if (!first) try w.writeByte(',');
            first = false;
            try std.json.Stringify.value(k.*, .{}, w);
        }
        try w.writeByte(']');
        return respond(request, .ok, out.written(), "application/json");
    }
    if (std.mem.eql(u8, path, "/__bench/wpt-wait")) {
        const raw = queryParam(query, "id") orelse return respond(request, .bad_request, "", "text/plain");
        const id_buf = try alloc.dupe(u8, raw);
        defer alloc.free(id_buf);
        const id = percentDecode(id_buf);
        // a test that never reports counts as timed out after this
        var waited: usize = 0;
        while (waited < 30_000) : (waited += 25) {
            state.lock();
            const have = state.wpt_results.contains(id);
            state.unlock();
            if (have) break;
            state.io.sleep(.fromMilliseconds(25), .awake) catch break;
        }
        return respond(request, .ok, "", "text/plain");
    }

    const prefixes = [_]struct {
        prefix: []const u8,
        kind: enum { dist, libcurl, epoxy, stomp, corpus },
        cache: []const u8,
    }{
        .{ .prefix = "/scramjet/", .kind = .dist, .cache = "public, max-age=86400" },
        .{ .prefix = "/controller/", .kind = .dist, .cache = "public, max-age=86400" },
        .{ .prefix = "/libcurl/", .kind = .libcurl, .cache = "public, max-age=86400" },
        .{ .prefix = "/epoxy/", .kind = .epoxy, .cache = "public, max-age=86400" },
        .{ .prefix = "/stomp/", .kind = .stomp, .cache = "public, max-age=86400" },
        .{ .prefix = "/corpus/", .kind = .corpus, .cache = "no-store" },
    };
    for (prefixes) |p| {
        if (!std.mem.startsWith(u8, path, p.prefix)) continue;
        const rest = path[p.prefix.len..];
        switch (p.kind) {
            .dist => {
                var dir = state.root.openDir(state.io, "dist", .{}) catch return notFound(request);
                defer dir.close(state.io);
                return serveFileCache(state, request, dir, rest, p.cache);
            },
            .libcurl, .epoxy => {
                const sub = if (p.kind == .libcurl)
                    "node_modules/@mercuryworkshop/libcurl-transport/dist"
                else
                    "node_modules/@mercuryworkshop/epoxy-transport/dist";
                var dir = state.root.openDir(state.io, sub, .{}) catch return notFound(request);
                defer dir.close(state.io);
                return serveFileCache(state, request, dir, rest, p.cache);
            },
            .stomp => return serveFileCache(state, request, state.stomp_dir orelse return notFound(request), rest, p.cache),
            .corpus => return serveFileCache(state, request, state.corpus_dir orelse return notFound(request), rest, p.cache),
        }
    }

    if (std.mem.startsWith(u8, path, "/fixtures/")) {
        const name = path["/fixtures/".len..];
        const page = (try fixtures.render(alloc, name, state.corpus_json)) orelse
            return notFound(request);
        defer alloc.free(page);
        const is_doc = std.mem.endsWith(u8, name, ".html") or std.mem.endsWith(u8, name, ".json");
        const cc: []const u8 = if (is_doc) "no-cache" else "public, max-age=86400";
        return respondCache(request, .ok, page, contentType(path), cc);
    }

    if (std.mem.startsWith(u8, path, "/fidelity/")) {
        return handleFidelity(state, request, path, query, method, "");
    }
    if (std.mem.startsWith(u8, path, "/leak/")) {
        // Reached on target_port via Wisp (properly proxied request)
        return respondLeakPayload(request, query, "proxied");
    }

    // web-platform-tests: full checkout if --wpt was given, else built-in zero-clone Micro-WPT
    if (std.mem.eql(u8, path, "/resources/testharnessreport.js")) {
        return respondCache(request, .ok, testharnessreport_js, "text/javascript", "public, max-age=86400");
    }
    if (state.wpt_dir) |dir| {
        const rel = path[1..];
        if (try wpt.wrapper(alloc, state.io, dir, rel)) |page| {
            defer alloc.free(page);
            return respond(request, .ok, page, "text/html; charset=utf-8");
        }
        return serveFile(state, request, dir, rel);
    } else {
        if (std.mem.eql(u8, path, "/resources/testharness.js")) {
            return respondCache(request, .ok, fidelity.micro_testharness_js, "text/javascript", "public, max-age=86400");
        }
        if (std.mem.startsWith(u8, path, "/micro-wpt/")) {
            var other_buf: [64]u8 = undefined;
            const other_origin = try std.fmt.bufPrint(&other_buf, "http://127.0.0.1:{d}", .{
                if (state.target_b_port != 0) state.target_b_port else state.target_port,
            });
            if (try fidelity.renderBuiltinWpt(alloc, path[1..], other_origin)) |page| {
                defer alloc.free(page);
                return respond(request, .ok, page, "text/html; charset=utf-8");
            }
        }
    }

    return notFound(request);
}
