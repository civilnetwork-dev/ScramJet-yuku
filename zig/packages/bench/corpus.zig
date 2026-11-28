//! The rewrite corpus: real-world JavaScript, pinned by version and sha256 -
//! the same ten files STomp's benchmark rewrites (bench/lib/scripts.mjs in
//! Fracital/powerMouse), 14.9 MB, so throughput compares across the two.
//! Fetched once from jsDelivr's npm mirror into a cache directory.

const std = @import("std");
const Io = std.Io;

pub const Entry = struct {
    id: []const u8,
    pkg: []const u8,
    version: []const u8,
    path: []const u8,
    bytes: usize,
    sha256: []const u8,
    module: bool,
};

pub const entries = [_]Entry{
    .{ .id = "react-dom", .pkg = "react-dom", .version = "18.3.1", .path = "umd/react-dom.production.min.js", .bytes = 131835, .sha256 = "35f4f974f4b2bcd44da73963347f8952e341f83909e4498227d4e26b98f66f0d", .module = false },
    .{ .id = "vue", .pkg = "vue", .version = "3.5.12", .path = "dist/vue.global.prod.js", .bytes = 159082, .sha256 = "89bc6871c5ebe1f55e65deca4de0c81b37ffea58720f601a9617794c4e9e1e36", .module = false },
    .{ .id = "jquery", .pkg = "jquery", .version = "3.7.1", .path = "dist/jquery.js", .bytes = 285314, .sha256 = "78a85aca2f0b110c29e0d2b137e09f0a1fb7a8e554b499f740d6744dc8962cfe", .module = false },
    .{ .id = "d3", .pkg = "d3", .version = "7.9.0", .path = "dist/d3.min.js", .bytes = 279706, .sha256 = "f2094bbf6141b359722c4fe454eb6c4b0f0e42cc10cc7af921fc158fceb86539", .module = false },
    .{ .id = "lodash", .pkg = "lodash", .version = "4.17.21", .path = "lodash.js", .bytes = 544098, .sha256 = "4c04561befdf653aef017a42ac5addf68ea943cdfca6bdee5ce04e04e8139f54", .module = false },
    .{ .id = "echarts", .pkg = "echarts", .version = "5.5.1", .path = "dist/echarts.min.js", .bytes = 1030855, .sha256 = "e84270bd0cd5bdf60fefc26d00c2a391cb2e81f4d26a7a9ee16185a54773a3cf", .module = false },
    .{ .id = "typescript", .pkg = "typescript", .version = "5.6.3", .path = "lib/typescript.js", .bytes = 8927529, .sha256 = "f316520790d4db220a10d890c5f85310e26a1bd3c104b8d3b5eb62ba0491651b", .module = false },
    .{ .id = "three", .pkg = "three", .version = "0.170.0", .path = "build/three.module.js", .bytes = 1314681, .sha256 = "ce1fa418de16a19495a9f72495580e3015d7745c296d3ce0485897f902ddedfb", .module = true },
    .{ .id = "pdfjs", .pkg = "pdfjs-dist", .version = "4.8.69", .path = "build/pdf.mjs", .bytes = 628531, .sha256 = "f772d1fe04307d5cae6630e1321349e146834060b5368e2416faa2a62b2b7af0", .module = true },
    .{ .id = "angular-core", .pkg = "@angular/core", .version = "18.2.13", .path = "fesm2022/core.mjs", .bytes = 1617165, .sha256 = "66cb2b13c4f52b116fed07b7e46636eb4546621488fa53653fe0ccc29560b7b3", .module = true },
};

fn hexDigest(data: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn fileName(buf: []u8, e: Entry) []const u8 {
    return std.fmt.bufPrint(buf, "{s}.js", .{e.id}) catch unreachable;
}

/// Whether `dir` holds `e`, byte for byte as pinned.
pub fn have(alloc: std.mem.Allocator, io: Io, dir: Io.Dir, e: Entry) bool {
    var name_buf: [64]u8 = undefined;
    const data = dir.readFileAlloc(io, fileName(&name_buf, e), alloc, .limited(32 * 1024 * 1024)) catch return false;
    defer alloc.free(data);
    return std.mem.eql(u8, &hexDigest(data), e.sha256);
}

/// Fetches every entry `dir` is missing, checking each against its pin.
pub fn fetch(alloc: std.mem.Allocator, io: Io, dir: Io.Dir) !void {
    var client: std.http.Client = .{ .allocator = alloc, .io = io };
    defer client.deinit();
    for (entries) |e| {
        if (have(alloc, io, dir, e)) continue;
        const url = try std.fmt.allocPrint(alloc, "https://cdn.jsdelivr.net/npm/{s}@{s}/{s}", .{ e.pkg, e.version, e.path });
        defer alloc.free(url);
        std.debug.print("corpus: fetching {s}\n", .{url});
        var body: std.Io.Writer.Allocating = .init(alloc);
        defer body.deinit();
        const res = try client.fetch(.{ .location = .{ .url = url }, .response_writer = &body.writer });
        if (res.status != .ok) return error.CorpusFetchFailed;
        const data = body.written();
        if (!std.mem.eql(u8, &hexDigest(data), e.sha256)) {
            std.debug.print("corpus: {s} does not match its pinned sha256\n", .{e.id});
            return error.CorpusDigestMismatch;
        }
        var name_buf: [64]u8 = undefined;
        try dir.writeFile(io, .{ .sub_path = fileName(&name_buf, e), .data = data });
    }
}

/// The entries `dir` holds, as the JSON the runner and fixtures read.
pub fn json(alloc: std.mem.Allocator, io: Io, dir: ?Io.Dir) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeByte('[');
    var first = true;
    if (dir) |d| for (entries) |e| {
        if (!have(alloc, io, d, e)) continue;
        if (!first) try w.writeByte(',');
        first = false;
        try w.print("{{\"id\":\"{s}\",\"bytes\":{d},\"module\":{}}}", .{ e.id, e.bytes, e.module });
    };
    try w.writeByte(']');
    return out.toOwnedSlice();
}

test "digests are lowercase hex" {
    const d = hexDigest("abc");
    try std.testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &d);
}
