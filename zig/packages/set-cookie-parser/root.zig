//! RFC 6265bis Set-Cookie header parser and comma-aware multi-cookie splitter
//! replacing `set-cookie-parser` in Zig/WASM with zero regexes.

const std = @import("std");

pub const MAX_COOKIE_PAIR_BYTES: usize = 4096;

pub const ParsedCookie = struct {
    name: []const u8,
    value: []const u8,
    expires: ?[]const u8 = null,
    max_age: ?i64 = null,
    domain: ?[]const u8 = null,
    path: ?[]const u8 = null,
    same_site: ?[]const u8 = null,
    secure: bool = false,
    http_only: bool = false,
    partitioned: bool = false,
};

fn trimAsciiWs(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n\x0c\x0b");
}

fn hasCtl(s: []const u8) bool {
    for (s) |b| {
        if (((b <= 0x1F) or b == 0x7F) and b != 0x09) return true;
    }
    return false;
}

pub fn parseNameValuePair(raw: []const u8) ?struct { name: []const u8, value: []const u8 } {
    var name: []const u8 = "";
    var value: []const u8 = "";

    if (std.mem.findScalar(u8, raw, '=')) |eq| {
        name = trimAsciiWs(raw[0..eq]);
        value = trimAsciiWs(raw[eq + 1 ..]);
    } else {
        value = trimAsciiWs(raw);
    }

    if (name.len == 0 and value.len == 0) return null;
    if (name.len == 0) {
        if (std.ascii.startsWithIgnoreCase(value, "__secure-") or
            std.ascii.startsWithIgnoreCase(value, "__host-"))
        {
            return null;
        }
    }
    if (hasCtl(name) or hasCtl(value)) return null;
    if (name.len + value.len > MAX_COOKIE_PAIR_BYTES) return null;

    return .{ .name = name, .value = value };
}

pub fn parseSetCookie(input: []const u8) ?ParsedCookie {
    if (trimAsciiWs(input).len == 0) return null;

    var parts = std.mem.splitScalar(u8, input, ';');
    const first = parts.next() orelse return null;
    if (trimAsciiWs(first).len == 0) return null;

    const pair = parseNameValuePair(first) orelse return null;
    var cookie = ParsedCookie{
        .name = pair.name,
        .value = pair.value,
    };

    while (parts.next()) |raw_part| {
        if (trimAsciiWs(raw_part).len == 0) continue;
        var key: []const u8 = undefined;
        var val: []const u8 = "";
        if (std.mem.findScalar(u8, raw_part, '=')) |eq| {
            key = std.mem.trimStart(u8, raw_part[0..eq], " \t\r\n\x0c\x0b");
            val = raw_part[eq + 1 ..];
        } else {
            key = std.mem.trimStart(u8, raw_part, " \t\r\n\x0c\x0b");
        }

        if (std.ascii.eqlIgnoreCase(key, "expires")) {
            cookie.expires = val;
        } else if (std.ascii.eqlIgnoreCase(key, "max-age")) {
            cookie.max_age = parsePrefixInt(val);
        } else if (std.ascii.eqlIgnoreCase(key, "secure")) {
            cookie.secure = true;
        } else if (std.ascii.eqlIgnoreCase(key, "httponly")) {
            cookie.http_only = true;
        } else if (std.ascii.eqlIgnoreCase(key, "samesite")) {
            cookie.same_site = val;
        } else if (std.ascii.eqlIgnoreCase(key, "partitioned")) {
            cookie.partitioned = true;
        } else if (std.ascii.eqlIgnoreCase(key, "domain")) {
            cookie.domain = val;
        } else if (std.ascii.eqlIgnoreCase(key, "path")) {
            cookie.path = val;
        }
    }

    return cookie;
}

/// JS `parseInt(str, 10)` equivalent for Max-Age parsing.
fn parsePrefixInt(raw: []const u8) ?i64 {
    const s = trimAsciiWs(raw);
    if (s.len == 0) return null;
    var i: usize = 0;
    var neg = false;
    if (s[0] == '-') {
        neg = true;
        i = 1;
    } else if (s[0] == '+') {
        i = 1;
    }
    const start = i;
    var acc: i64 = 0;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) {
        acc = acc *| 10 +| (s[i] - '0');
    }
    if (i == start) return null;
    return if (neg) -acc else acc;
}

/// Splits a comma-joined `Set-Cookie` header string while preserving commas inside
/// `Expires=Wed, 21 Oct 2015 07:28:00 GMT` attributes.
pub fn splitCookiesString(alloc: std.mem.Allocator, source: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(alloc);

    var pos: usize = 0;
    while (pos < source.len) {
        var start = pos;
        var sep_found = false;

        while (pos < source.len) {
            while (pos < source.len and std.ascii.isWhitespace(source[pos])) pos += 1;
            if (pos >= source.len) break;

            if (source[pos] == ',') {
                const last_comma = pos;
                pos += 1;
                while (pos < source.len and std.ascii.isWhitespace(source[pos])) pos += 1;
                const next_start = pos;

                while (pos < source.len and source[pos] != '=' and source[pos] != ';' and source[pos] != ',') {
                    pos += 1;
                }
                if (pos < source.len and source[pos] == '=') {
                    sep_found = true;
                    pos = next_start;
                    try out.append(alloc, source[start..last_comma]);
                    start = pos;
                } else {
                    pos = last_comma + 1;
                }
            } else {
                pos += 1;
            }
        }

        if (!sep_found or pos >= source.len) {
            try out.append(alloc, source[start..]);
        }
    }

    return out.toOwnedSlice(alloc);
}

pub fn pathMatches(request_path: []const u8, cookie_path: []const u8) bool {
    if (std.mem.eql(u8, request_path, cookie_path)) return true;
    if (!std.mem.startsWith(u8, request_path, cookie_path)) return false;
    if (cookie_path.len > 0 and cookie_path[cookie_path.len - 1] == '/') return true;
    return request_path.len > cookie_path.len and request_path[cookie_path.len] == '/';
}

/// Serializes a `ParsedCookie` to compact JSON for WASM boundary transport.
pub fn cookieToJson(alloc: std.mem.Allocator, c: ParsedCookie) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, "{\"name\":");
    try appendJsonStr(&out, alloc, c.name);
    try out.appendSlice(alloc, ",\"value\":");
    try appendJsonStr(&out, alloc, c.value);
    if (c.expires) |e| {
        try out.appendSlice(alloc, ",\"expires\":");
        try appendJsonStr(&out, alloc, e);
    }
    if (c.max_age) |m| {
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, ",\"maxAge\":{d}", .{m}) catch unreachable;
        try out.appendSlice(alloc, s);
    }
    if (c.domain) |d| {
        try out.appendSlice(alloc, ",\"domain\":");
        try appendJsonStr(&out, alloc, d);
    }
    if (c.path) |p| {
        try out.appendSlice(alloc, ",\"path\":");
        try appendJsonStr(&out, alloc, p);
    }
    if (c.same_site) |ss| {
        try out.appendSlice(alloc, ",\"sameSite\":");
        try appendJsonStr(&out, alloc, ss);
    }
    if (c.secure) try out.appendSlice(alloc, ",\"secure\":true");
    if (c.http_only) try out.appendSlice(alloc, ",\"httpOnly\":true");
    if (c.partitioned) try out.appendSlice(alloc, ",\"partitioned\":true");
    try out.append(alloc, '}');
    return out.toOwnedSlice(alloc);
}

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

test "parseSetCookie and splitCookiesString handle dates, flags, prefixes, and validation" {
    const a = std.testing.allocator;
    const joined = "sid=abc=123; Path=/app; Domain=.example.com; Expires=Wed, 21 Oct 2025 07:28:00 GMT; Max-Age=3600; Secure; HttpOnly; SameSite=None; Partitioned, theme=dark; Path=/";
    const split = try splitCookiesString(a, joined);
    defer a.free(split);
    try std.testing.expectEqual(@as(usize, 2), split.len);

    const c1 = parseSetCookie(split[0]).?;
    try std.testing.expectEqualStrings("sid", c1.name);
    try std.testing.expectEqualStrings("abc=123", c1.value);
    try std.testing.expectEqualStrings("/app", c1.path.?);
    try std.testing.expectEqualStrings(".example.com", c1.domain.?);
    try std.testing.expectEqualStrings("Wed, 21 Oct 2025 07:28:00 GMT", c1.expires.?);
    try std.testing.expectEqual(@as(?i64, 3600), c1.max_age);
    try std.testing.expect(c1.secure and c1.http_only and c1.partitioned);
    try std.testing.expectEqualStrings("None", c1.same_site.?);

    const c2 = parseSetCookie(split[1]).?;
    try std.testing.expectEqualStrings("theme", c2.name);
    try std.testing.expectEqualStrings("dark", c2.value);

    // Reject nameless __Secure- / __Host- and CTL bytes
    try std.testing.expect(parseSetCookie("__Secure-foo") == null);
    try std.testing.expect(parseSetCookie("a=b\x01c") == null);

    // JSON roundtrip check
    const json = try cookieToJson(a, c2);
    defer a.free(json);
    try std.testing.expectEqualStrings("{\"name\":\"theme\",\"value\":\"dark\",\"path\":\"/\"}", json);
}
