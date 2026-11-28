//! Pure-Zig recursive JSON object deep-merge replacing `@fastify/deepmerge`.

const std = @import("std");

pub const ArrayStrategy = enum(u8) {
    concat = 0,
    replace = 1,
};

pub const MergeOptions = struct {
    array_strategy: ArrayStrategy = .concat,
};

/// Deep-merges two JSON documents (`source` overrides `target`) and returns a
/// newly allocated minified JSON slice.
pub fn mergeJson(
    backing: std.mem.Allocator,
    target_json: []const u8,
    source_json: []const u8,
    opts: MergeOptions,
) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed_target = try std.json.parseFromSliceLeaky(std.json.Value, a, target_json, .{});
    const parsed_source = try std.json.parseFromSliceLeaky(std.json.Value, a, source_json, .{});

    const merged = try mergeValues(a, parsed_target, parsed_source, opts);
    return try stringifyValue(backing, merged);
}

fn mergeValues(
    a: std.mem.Allocator,
    target: std.json.Value,
    source: std.json.Value,
    opts: MergeOptions,
) !std.json.Value {
    switch (target) {
        .object => |t_obj| switch (source) {
            .object => |s_obj| {
                var out: std.json.ObjectMap = .empty;
                var t_it = t_obj.iterator();
                while (t_it.next()) |e| {
                    try out.put(a, e.key_ptr.*, e.value_ptr.*);
                }
                var s_it = s_obj.iterator();
                while (s_it.next()) |e| {
                    if (out.get(e.key_ptr.*)) |existing| {
                        const combined = try mergeValues(a, existing, e.value_ptr.*, opts);
                        try out.put(a, e.key_ptr.*, combined);
                    } else {
                        try out.put(a, e.key_ptr.*, e.value_ptr.*);
                    }
                }
                return .{ .object = out };
            },
            else => return source,
        },
        .array => |t_arr| switch (source) {
            .array => |s_arr| {
                if (opts.array_strategy == .replace) return source;
                var out = std.json.Array.init(a);
                try out.appendSlice(t_arr.items);
                try out.appendSlice(s_arr.items);
                return .{ .array = out };
            },
            else => return source,
        },
        else => return source,
    }
}

fn stringifyValue(backing: std.mem.Allocator, val: std.json.Value) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(backing);
    errdefer out.deinit();
    try std.json.Stringify.value(val, .{}, &out.writer);
    return out.toOwnedSlice();
}

test "mergeJson deep-merges nested objects and handles array strategies" {
    const a = std.testing.allocator;
    const t = "{\"flags\":{\"a\":true,\"b\":false},\"list\":[1,2]}";
    const s = "{\"flags\":{\"b\":true,\"c\":1},\"list\":[3]}";

    const m1 = try mergeJson(a, t, s, .{ .array_strategy = .concat });
    defer a.free(m1);
    try std.testing.expect(std.mem.find(u8, m1, "\"a\":true") != null);
    try std.testing.expect(std.mem.find(u8, m1, "\"b\":true") != null);
    try std.testing.expect(std.mem.find(u8, m1, "\"c\":1") != null);
    try std.testing.expect(std.mem.find(u8, m1, "[1,2,3]") != null);

    const m2 = try mergeJson(a, t, s, .{ .array_strategy = .replace });
    defer a.free(m2);
    try std.testing.expect(std.mem.find(u8, m2, "[3]") != null);
}
