//! High-speed Zig/SIMD codecs and WHATWG micro-parsers:
//! - SIMD XOR URL codec, base64, percent-encoding
//! - WHATWG declarative `<meta http-equiv="refresh">` parser (`refresh.ts`)
//! - WHATWG `srcset` parser & URL rewriter (`html.ts:rewriteSrcset`)
//! - WHATWG Encoding Standard §4.2 label resolution + HTML §13.2.3.2 byte-stream prescan (`sniffEncoding.ts`)

const std = @import("std");

// ---------------------------------------------------------------------------
// 1. SIMD XOR URL Codec & Base64 / Percent Codecs
// ---------------------------------------------------------------------------

/// XORs odd-indexed bytes by `2` (classic UV/ScramJet XOR codec) using 16-byte SIMD vectors.
pub fn xorTransform(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, input.len);
    const Vec = @Vector(16, u8);
    const mask: Vec = .{ 0, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 2 };
    var i: usize = 0;
    while (i + 16 <= input.len) : (i += 16) {
        const chunk: Vec = input[i..][0..16].*;
        out[i..][0..16].* = chunk ^ mask;
    }
    while (i < input.len) : (i += 1) {
        out[i] = if ((i & 1) == 1) input[i] ^ 2 else input[i];
    }
    return out;
}

pub fn percentEncodeUriComponent(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, input.len);
    const hex = "0123456789ABCDEF";
    for (input) |b| {
        const unescaped = std.ascii.isAlphanumeric(b) or
            b == '-' or b == '_' or b == '.' or b == '!' or
            b == '~' or b == '*' or b == '\'' or b == '(' or b == ')';
        if (unescaped) {
            try out.append(alloc, b);
        } else {
            try out.appendSlice(alloc, &.{ '%', hex[b >> 4], hex[b & 0x0F] });
        }
    }
    return out.toOwnedSlice(alloc);
}

pub fn percentDecode(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, input.len);
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '%' and i + 2 < input.len) {
            if (hexVal(input[i + 1])) |hi| {
                if (hexVal(input[i + 2])) |lo| {
                    try out.append(alloc, (hi << 4) | lo);
                    i += 3;
                    continue;
                }
            }
        }
        try out.append(alloc, input[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn hexVal(b: u8) ?u8 {
    return switch (b) {
        '0'...'9' => b - '0',
        'a'...'f' => b - 'a' + 10,
        'A'...'F' => b - 'A' + 10,
        else => null,
    };
}

pub fn base64Encode(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    const len = std.base64.standard.Encoder.calcSize(input.len);
    const out = try alloc.alloc(u8, len);
    _ = std.base64.standard.Encoder.encode(out, input);
    return out;
}

pub fn base64Decode(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    const len = try std.base64.standard.Decoder.calcSizeForSlice(input);
    const out = try alloc.alloc(u8, len);
    errdefer alloc.free(out);
    try std.base64.standard.Decoder.decode(out, input);
    return out;
}

// ---------------------------------------------------------------------------
// 2. WHATWG Declarative Meta Refresh Parser (`refresh.ts`)
// ---------------------------------------------------------------------------

pub const DeclarativeRefresh = struct {
    time: u64,
    url_start: i32,
    url_end: i32,
    url: ?[]const u8,
};

fn isAsciiSpace(b: u8) bool {
    return b == 0x09 or b == 0x0A or b == 0x0C or b == 0x0D or b == 0x20;
}

pub fn parseDeclarativeRefresh(input: []const u8) ?DeclarativeRefresh {
    if (input.len == 0) return null;
    var pos: usize = 0;
    while (pos < input.len and isAsciiSpace(input[pos])) pos += 1;

    const time_start = pos;
    while (pos < input.len and input[pos] >= '0' and input[pos] <= '9') pos += 1;
    const time_slice = input[time_start..pos];

    if (time_slice.len == 0) {
        if (pos >= input.len or input[pos] != '.') return null;
    }

    var time: u64 = 0;
    for (time_slice) |d| time = time *| 10 +| (d - '0');

    while (pos < input.len and ((input[pos] >= '0' and input[pos] <= '9') or input[pos] == '.')) pos += 1;
    if (pos >= input.len) {
        return .{ .time = time, .url_start = -1, .url_end = -1, .url = null };
    }

    const sep = input[pos];
    if (sep != ';' and sep != ',' and !isAsciiSpace(sep)) return null;

    while (pos < input.len and isAsciiSpace(input[pos])) pos += 1;
    if (pos < input.len and (input[pos] == ';' or input[pos] == ',')) pos += 1;
    while (pos < input.len and isAsciiSpace(input[pos])) pos += 1;

    if (pos >= input.len) {
        return .{ .time = time, .url_start = -1, .url_end = -1, .url = null };
    }

    var url_pos = pos;
    if (pos + 3 <= input.len and std.ascii.eqlIgnoreCase(input[pos .. pos + 3], "url")) {
        var next = pos + 3;
        while (next < input.len and isAsciiSpace(input[next])) next += 1;
        if (next < input.len and input[next] == '=') {
            next += 1;
            while (next < input.len and isAsciiSpace(input[next])) next += 1;
            url_pos = next;
        }
    }

    var quote: u8 = 0;
    if (url_pos < input.len and (input[url_pos] == '"' or input[url_pos] == '\'')) {
        quote = input[url_pos];
        url_pos += 1;
    }

    var url_end = input.len;
    if (quote != 0) {
        if (std.mem.findScalarPos(u8, input, url_pos, quote)) |close| {
            url_end = close;
        }
    }

    return .{
        .time = time,
        .url_start = @intCast(url_pos),
        .url_end = @intCast(url_end),
        .url = input[url_pos..url_end],
    };
}

// ---------------------------------------------------------------------------
// 3. WHATWG `srcset` Parser & URL Rewriter
// ---------------------------------------------------------------------------

pub const RewriteUrlCallback = *const fn (ctx: ?*anyopaque, alloc: std.mem.Allocator, url: []const u8) std.mem.Allocator.Error![]const u8;

pub fn rewriteSrcset(
    alloc: std.mem.Allocator,
    srcset: []const u8,
    ctx: ?*anyopaque,
    rewrite_url: RewriteUrlCallback,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);

    var i: usize = 0;
    var first = true;
    while (i < srcset.len) {
        while (i < srcset.len and (isAsciiSpace(srcset[i]) or srcset[i] == ',')) i += 1;
        if (i >= srcset.len) break;

        const start = i;
        while (i < srcset.len and !isAsciiSpace(srcset[i])) i += 1;
        var url = srcset[start..i];
        var descriptors: []const u8 = "";

        if (url.len > 0 and url[url.len - 1] == ',') {
            var end = url.len;
            while (end > 0 and url[end - 1] == ',') end -= 1;
            url = url[0..end];
        } else {
            const from = i;
            var depth: i32 = 0;
            while (i < srcset.len) : (i += 1) {
                const c = srcset[i];
                if (c == '(') depth += 1 else if (c == ')') depth -= 1 else if (c == ',' and depth <= 0) break;
            }
            descriptors = std.mem.trim(u8, srcset[from..i], " \t\n\r\x0c");
            if (i < srcset.len) i += 1;
        }

        const rewritten = try rewrite_url(ctx, alloc, url);
        if (!first) try out.appendSlice(alloc, ", ");
        first = false;
        try out.appendSlice(alloc, rewritten);
        if (descriptors.len > 0) {
            try out.append(alloc, ' ');
            try out.appendSlice(alloc, descriptors);
        }
    }

    return out.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// 4. WHATWG Encoding Sniffing (`sniffEncoding.ts`)
// ---------------------------------------------------------------------------

const encoding_labels = std.StaticStringMap([]const u8).initComptime(.{
    .{ "unicode-1-1-utf-8", "UTF-8" }, .{ "unicode11utf8", "UTF-8" }, .{ "unicode20utf8", "UTF-8" },
    .{ "utf-8", "UTF-8" }, .{ "utf8", "UTF-8" }, .{ "x-unicode20utf8", "UTF-8" },
    .{ "866", "IBM866" }, .{ "cp866", "IBM866" }, .{ "csibm866", "IBM866" }, .{ "ibm866", "IBM866" },
    .{ "csisolatin2", "ISO-8859-2" }, .{ "iso-8859-2", "ISO-8859-2" }, .{ "iso-ir-101", "ISO-8859-2" },
    .{ "iso8859-2", "ISO-8859-2" }, .{ "iso88592", "ISO-8859-2" }, .{ "iso_8859-2", "ISO-8859-2" },
    .{ "iso_8859-2:1987", "ISO-8859-2" }, .{ "l2", "ISO-8859-2" }, .{ "latin2", "ISO-8859-2" },
    .{ "csisolatin3", "ISO-8859-3" }, .{ "iso-8859-3", "ISO-8859-3" }, .{ "iso-ir-109", "ISO-8859-3" },
    .{ "iso8859-3", "ISO-8859-3" }, .{ "iso88593", "ISO-8859-3" }, .{ "iso_8859-3", "ISO-8859-3" },
    .{ "iso_8859-3:1988", "ISO-8859-3" }, .{ "l3", "ISO-8859-3" }, .{ "latin3", "ISO-8859-3" },
    .{ "csisolatin4", "ISO-8859-4" }, .{ "iso-8859-4", "ISO-8859-4" }, .{ "iso-ir-110", "ISO-8859-4" },
    .{ "iso8859-4", "ISO-8859-4" }, .{ "iso88594", "ISO-8859-4" }, .{ "iso_8859-4", "ISO-8859-4" },
    .{ "iso_8859-4:1988", "ISO-8859-4" }, .{ "l4", "ISO-8859-4" }, .{ "latin4", "ISO-8859-4" },
    .{ "csisolatincyrillic", "ISO-8859-5" }, .{ "cyrillic", "ISO-8859-5" }, .{ "iso-8859-5", "ISO-8859-5" },
    .{ "iso-ir-144", "ISO-8859-5" }, .{ "iso8859-5", "ISO-8859-5" }, .{ "iso88595", "ISO-8859-5" },
    .{ "iso_8859-5", "ISO-8859-5" }, .{ "iso_8859-5:1988", "ISO-8859-5" },
    .{ "arabic", "ISO-8859-6" }, .{ "asmo-708", "ISO-8859-6" }, .{ "csiso88596e", "ISO-8859-6" },
    .{ "csiso88596i", "ISO-8859-6" }, .{ "csisolatinarabic", "ISO-8859-6" }, .{ "ecma-114", "ISO-8859-6" },
    .{ "iso-8859-6", "ISO-8859-6" }, .{ "iso-8859-6-e", "ISO-8859-6" }, .{ "iso-8859-6-i", "ISO-8859-6" },
    .{ "iso-ir-127", "ISO-8859-6" }, .{ "iso8859-6", "ISO-8859-6" }, .{ "iso88596", "ISO-8859-6" },
    .{ "iso_8859-6", "ISO-8859-6" }, .{ "iso_8859-6:1987", "ISO-8859-6" },
    .{ "csisolatingreek", "ISO-8859-7" }, .{ "ecma-118", "ISO-8859-7" }, .{ "elot_928", "ISO-8859-7" },
    .{ "greek", "ISO-8859-7" }, .{ "greek8", "ISO-8859-7" }, .{ "iso-8859-7", "ISO-8859-7" },
    .{ "iso-ir-126", "ISO-8859-7" }, .{ "iso8859-7", "ISO-8859-7" }, .{ "iso88597", "ISO-8859-7" },
    .{ "iso_8859-7", "ISO-8859-7" }, .{ "iso_8859-7:1987", "ISO-8859-7" }, .{ "sun_eu_greek", "ISO-8859-7" },
    .{ "csiso88598e", "ISO-8859-8" }, .{ "csisolatinhebrew", "ISO-8859-8" }, .{ "hebrew", "ISO-8859-8" },
    .{ "iso-8859-8", "ISO-8859-8" }, .{ "iso-8859-8-e", "ISO-8859-8" }, .{ "iso-ir-138", "ISO-8859-8" },
    .{ "iso8859-8", "ISO-8859-8" }, .{ "iso88598", "ISO-8859-8" }, .{ "iso_8859-8", "ISO-8859-8" },
    .{ "iso_8859-8:1988", "ISO-8859-8" }, .{ "visual", "ISO-8859-8" },
    .{ "csiso88598i", "ISO-8859-8-I" }, .{ "iso-8859-8-i", "ISO-8859-8-I" }, .{ "logical", "ISO-8859-8-I" },
    .{ "csisolatin6", "ISO-8859-10" }, .{ "iso-8859-10", "ISO-8859-10" }, .{ "iso-ir-157", "ISO-8859-10" },
    .{ "iso8859-10", "ISO-8859-10" }, .{ "iso885910", "ISO-8859-10" }, .{ "l6", "ISO-8859-10" }, .{ "latin6", "ISO-8859-10" },
    .{ "iso-8859-13", "ISO-8859-13" }, .{ "iso8859-13", "ISO-8859-13" }, .{ "iso885913", "ISO-8859-13" },
    .{ "iso-8859-14", "ISO-8859-14" }, .{ "iso8859-14", "ISO-8859-14" }, .{ "iso885914", "ISO-8859-14" },
    .{ "csisolatin9", "ISO-8859-15" }, .{ "iso-8859-15", "ISO-8859-15" }, .{ "iso8859-15", "ISO-8859-15" },
    .{ "iso885915", "ISO-8859-15" }, .{ "iso_8859-15", "ISO-8859-15" }, .{ "l9", "ISO-8859-15" },
    .{ "iso-8859-16", "ISO-8859-16" },
    .{ "cskoi8r", "KOI8-R" }, .{ "koi", "KOI8-R" }, .{ "koi8", "KOI8-R" }, .{ "koi8-r", "KOI8-R" }, .{ "koi8_r", "KOI8-R" },
    .{ "koi8-ru", "KOI8-U" }, .{ "koi8-u", "KOI8-U" },
    .{ "csmacintosh", "macintosh" }, .{ "mac", "macintosh" }, .{ "macintosh", "macintosh" }, .{ "x-mac-roman", "macintosh" },
    .{ "dos-874", "windows-874" }, .{ "iso-8859-11", "windows-874" }, .{ "iso8859-11", "windows-874" },
    .{ "iso885911", "windows-874" }, .{ "tis-620", "windows-874" }, .{ "windows-874", "windows-874" },
    .{ "cp1250", "windows-1250" }, .{ "windows-1250", "windows-1250" }, .{ "x-cp1250", "windows-1250" },
    .{ "cp1251", "windows-1251" }, .{ "windows-1251", "windows-1251" }, .{ "x-cp1251", "windows-1251" },
    .{ "ansi_x3.4-1968", "windows-1252" }, .{ "ascii", "windows-1252" }, .{ "cp1252", "windows-1252" },
    .{ "cp819", "windows-1252" }, .{ "csisolatin1", "windows-1252" }, .{ "ibm819", "windows-1252" },
    .{ "iso-8859-1", "windows-1252" }, .{ "iso-ir-100", "windows-1252" }, .{ "iso8859-1", "windows-1252" },
    .{ "iso88591", "windows-1252" }, .{ "iso_8859-1", "windows-1252" }, .{ "iso_8859-1:1987", "windows-1252" },
    .{ "l1", "windows-1252" }, .{ "latin1", "windows-1252" }, .{ "us-ascii", "windows-1252" },
    .{ "windows-1252", "windows-1252" }, .{ "x-cp1252", "windows-1252" },
    .{ "cp1253", "windows-1253" }, .{ "windows-1253", "windows-1253" }, .{ "x-cp1253", "windows-1253" },
    .{ "cp1254", "windows-1254" }, .{ "csisolatin5", "windows-1254" }, .{ "iso-8859-9", "windows-1254" },
    .{ "iso-ir-148", "windows-1254" }, .{ "iso8859-9", "windows-1254" }, .{ "iso88599", "windows-1254" },
    .{ "iso_8859-9", "windows-1254" }, .{ "iso_8859-9:1989", "windows-1254" }, .{ "l5", "windows-1254" },
    .{ "latin5", "windows-1254" }, .{ "windows-1254", "windows-1254" }, .{ "x-cp1254", "windows-1254" },
    .{ "cp1255", "windows-1255" }, .{ "windows-1255", "windows-1255" }, .{ "x-cp1255", "windows-1255" },
    .{ "cp1256", "windows-1256" }, .{ "windows-1256", "windows-1256" }, .{ "x-cp1256", "windows-1256" },
    .{ "cp1257", "windows-1257" }, .{ "windows-1257", "windows-1257" }, .{ "x-cp1257", "windows-1257" },
    .{ "cp1258", "windows-1258" }, .{ "windows-1258", "windows-1258" }, .{ "x-cp1258", "windows-1258" },
    .{ "x-mac-cyrillic", "x-mac-cyrillic" }, .{ "x-mac-ukrainian", "x-mac-cyrillic" },
    .{ "chinese", "GBK" }, .{ "csgb2312", "GBK" }, .{ "csiso58gb231280", "GBK" },
    .{ "gb2312", "GBK" }, .{ "gb_2312", "GBK" }, .{ "gb_2312-80", "GBK" },
    .{ "gbk", "GBK" }, .{ "iso-ir-58", "GBK" }, .{ "x-gbk", "GBK" },
    .{ "gb18030", "gb18030" },
    .{ "big5", "Big5" }, .{ "big5-hkscs", "Big5" }, .{ "cn-big5", "Big5" }, .{ "csbig5", "Big5" }, .{ "x-x-big5", "Big5" },
    .{ "cseucpkdfmtjapanese", "EUC-JP" }, .{ "euc-jp", "EUC-JP" }, .{ "x-euc-jp", "EUC-JP" },
    .{ "csiso2022jp", "ISO-2022-JP" }, .{ "iso-2022-jp", "ISO-2022-JP" },
    .{ "csshiftjis", "Shift_JIS" }, .{ "ms932", "Shift_JIS" }, .{ "ms_kanji", "Shift_JIS" },
    .{ "shift-jis", "Shift_JIS" }, .{ "shift_jis", "Shift_JIS" }, .{ "sjis", "Shift_JIS" },
    .{ "windows-31j", "Shift_JIS" }, .{ "x-sjis", "Shift_JIS" },
    .{ "cseuckr", "EUC-KR" }, .{ "csksc56011987", "EUC-KR" }, .{ "euc-kr", "EUC-KR" },
    .{ "iso-ir-149", "EUC-KR" }, .{ "korean", "EUC-KR" }, .{ "ks_c_5601-1987", "EUC-KR" },
    .{ "ks_c_5601-1989", "EUC-KR" }, .{ "ksc5601", "EUC-KR" }, .{ "ksc_5601", "EUC-KR" }, .{ "windows-949", "EUC-KR" },
    .{ "csiso2022kr", "replacement" }, .{ "hz-gb-2312", "replacement" }, .{ "iso-2022-cn", "replacement" },
    .{ "iso-2022-cn-ext", "replacement" }, .{ "iso-2022-kr", "replacement" }, .{ "replacement", "replacement" },
    .{ "unicodefffe", "UTF-16BE" }, .{ "utf-16be", "UTF-16BE" },
    .{ "csunicode", "UTF-16LE" }, .{ "iso-10646-ucs-2", "UTF-16LE" }, .{ "ucs-2", "UTF-16LE" },
    .{ "unicode", "UTF-16LE" }, .{ "unicodefeff", "UTF-16LE" }, .{ "utf-16", "UTF-16LE" }, .{ "utf-16le", "UTF-16LE" },
    .{ "x-user-defined", "x-user-defined" },
});

pub fn getEncoding(raw_label: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, raw_label, "\t\n\x0c\r ");
    if (trimmed.len == 0 or trimmed.len > 48) return null;
    var buf: [48]u8 = undefined;
    for (trimmed, 0..) |b, i| buf[i] = std.ascii.toLower(b);
    return encoding_labels.get(buf[0..trimmed.len]);
}

pub fn extractCharsetFromMeta(s: []const u8) ?[]const u8 {
    var pos: usize = 0;
    while (pos + 7 <= s.len) {
        if (!std.ascii.eqlIgnoreCase(s[pos .. pos + 7], "charset")) {
            pos += 1;
            continue;
        }
        pos += 7;
        while (pos < s.len and isAsciiSpace(s[pos])) pos += 1;
        if (pos >= s.len or s[pos] != '=') continue;
        pos += 1;
        while (pos < s.len and isAsciiSpace(s[pos])) pos += 1;
        if (pos >= s.len) return null;

        if (s[pos] == '"' or s[pos] == '\'') {
            const q = s[pos];
            const close = std.mem.findScalarPos(u8, s, pos + 1, q) orelse return null;
            return getEncoding(s[pos + 1 .. close]);
        }
        var end = pos;
        while (end < s.len and !isAsciiSpace(s[end]) and s[end] != ';') end += 1;
        if (end == pos) return null;
        return getEncoding(s[pos..end]);
    }
    return null;
}

fn isSpaceOrSlash(b: u8) bool {
    return isAsciiSpace(b) or b == '/';
}

const RawAttr = struct { name: []const u8, value: []const u8 };

fn readPrescanAttr(bytes: []const u8, pos: *usize, name_buf: *[64]u8, val_buf: *[256]u8) ?RawAttr {
    while (pos.* < bytes.len and isSpaceOrSlash(bytes[pos.*])) pos.* += 1;
    if (pos.* >= bytes.len or bytes[pos.*] == '>') return null;

    var nlen: usize = 0;
    var saw_eq = false;
    while (pos.* < bytes.len) {
        const b = bytes[pos.*];
        if (b == '=' and nlen > 0) {
            pos.* += 1;
            saw_eq = true;
            break;
        }
        if (isAsciiSpace(b)) {
            pos.* += 1;
            while (pos.* < bytes.len and isAsciiSpace(bytes[pos.*])) pos.* += 1;
            if (pos.* < bytes.len and bytes[pos.*] == '=') {
                pos.* += 1;
                saw_eq = true;
            }
            break;
        }
        if (b == '/' or b == '>') break;
        if (nlen < name_buf.len) {
            name_buf[nlen] = std.ascii.toLower(b);
            nlen += 1;
        }
        pos.* += 1;
    }

    if (!saw_eq) return .{ .name = name_buf[0..nlen], .value = "" };

    while (pos.* < bytes.len and isAsciiSpace(bytes[pos.*])) pos.* += 1;
    if (pos.* >= bytes.len) return null;

    var vlen: usize = 0;
    const first = bytes[pos.*];
    if (first == '"' or first == '\'') {
        pos.* += 1;
        while (pos.* < bytes.len) {
            const qb = bytes[pos.*];
            pos.* += 1;
            if (qb == first) return .{ .name = name_buf[0..nlen], .value = val_buf[0..vlen] };
            if (vlen < val_buf.len) {
                val_buf[vlen] = std.ascii.toLower(qb);
                vlen += 1;
            }
        }
        return null;
    }
    if (first == '>') return .{ .name = name_buf[0..nlen], .value = "" };
    while (pos.* < bytes.len and !isAsciiSpace(bytes[pos.*]) and bytes[pos.*] != '>') {
        if (vlen < val_buf.len) {
            val_buf[vlen] = std.ascii.toLower(bytes[pos.*]);
            vlen += 1;
        }
        pos.* += 1;
    }
    return .{ .name = name_buf[0..nlen], .value = val_buf[0..vlen] };
}

/// WHATWG HTML §13.2.3.2 encoding sniffing (BOM -> HTTP Content-Type -> 1024-byte meta prescan -> UTF-8 default).
pub fn sniffEncoding(bytes: []const u8, content_type: ?[]const u8) []const u8 {
    // 1. BOM sniff
    if (bytes.len >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF) return "UTF-8";
    if (bytes.len >= 2 and bytes[0] == 0xFE and bytes[1] == 0xFF) return "UTF-16BE";
    if (bytes.len >= 2 and bytes[0] == 0xFF and bytes[1] == 0xFE) return "UTF-16LE";

    // 2. Transport-layer Content-Type charset
    if (content_type) |ct| {
        if (extractCharsetFromMeta(ct)) |enc| return enc;
    }

    // 3. HTML prescan (first 1024 bytes)
    if (prescanByteStream(bytes, 1024)) |enc| return enc;

    return "UTF-8";
}

pub fn prescanByteStream(bytes: []const u8, limit: usize) ?[]const u8 {
    const end = @min(bytes.len, limit);
    if (end >= 6) {
        if (std.mem.eql(u8, bytes[0..6], &.{ 0x3C, 0x00, 0x3F, 0x00, 0x78, 0x00 })) return "UTF-16LE";
        if (std.mem.eql(u8, bytes[0..6], &.{ 0x00, 0x3C, 0x00, 0x3F, 0x00, 0x78 })) return "UTF-16BE";
    }

    var pos: usize = 0;
    while (pos < end) {
        if (bytes[pos] != '<') {
            pos += 1;
            continue;
        }
        // Comment <!-- ... -->
        if (pos + 4 <= end and std.mem.eql(u8, bytes[pos .. pos + 4], "<!--")) {
            pos += 4;
            while (pos < end) : (pos += 1) {
                if (bytes[pos] == '>' and pos >= 2 and bytes[pos - 1] == '-' and bytes[pos - 2] == '-') {
                    pos += 1;
                    break;
                }
            }
            continue;
        }
        // <meta ...>
        if (pos + 6 <= end and std.ascii.eqlIgnoreCase(bytes[pos + 1 .. pos + 5], "meta") and isSpaceOrSlash(bytes[pos + 5])) {
            pos += 5;
            var got_pragma = false;
            var need_pragma: ?bool = null;
            var charset: ?[]const u8 = null;
            var seen_http = false;
            var seen_content = false;
            var seen_charset = false;
            var nbuf: [64]u8 = undefined;
            var vbuf: [256]u8 = undefined;

            while (readPrescanAttr(bytes[0..end], &pos, &nbuf, &vbuf)) |attr| {
                if (std.mem.eql(u8, attr.name, "http-equiv")) {
                    if (seen_http) continue;
                    seen_http = true;
                    if (std.mem.eql(u8, attr.value, "content-type")) got_pragma = true;
                } else if (std.mem.eql(u8, attr.name, "content")) {
                    if (seen_content) continue;
                    seen_content = true;
                    if (charset == null) {
                        if (extractCharsetFromMeta(attr.value)) |enc| {
                            charset = enc;
                            need_pragma = true;
                        }
                    }
                } else if (std.mem.eql(u8, attr.name, "charset")) {
                    if (seen_charset) continue;
                    seen_charset = true;
                    charset = getEncoding(attr.value);
                    need_pragma = false;
                }
            }

            if (need_pragma) |np| {
                if (!np or got_pragma) {
                    if (charset) |c| {
                        if (std.mem.eql(u8, c, "UTF-16BE") or std.mem.eql(u8, c, "UTF-16LE")) return "UTF-8";
                        if (std.mem.eql(u8, c, "x-user-defined")) return "windows-1252";
                        return c;
                    }
                }
            }
            pos += 1;
            continue;
        }
        // Other tag / declaration
        if (pos + 1 < end and (bytes[pos + 1] == '!' or bytes[pos + 1] == '/' or bytes[pos + 1] == '?')) {
            pos += 2;
            while (pos < end and bytes[pos] != '>') pos += 1;
            if (pos < end) pos += 1;
            continue;
        }
        pos += 1;
    }
    return null;
}

test "codec: SIMD XOR, percent, base64, refresh, srcset, and encoding sniff" {
    const a = std.testing.allocator;

    // 1. SIMD XOR roundtrip (> 16 bytes)
    const url = "https://example.com/watch?v=dQw4w9WgXcQ&list=PL12345";
    const enc = try xorTransform(a, url);
    defer a.free(enc);
    const dec = try xorTransform(a, enc);
    defer a.free(dec);
    try std.testing.expectEqualStrings(url, dec);

    // 2. Refresh parser
    const r = parseDeclarativeRefresh(" 5 ; URL='https://example.org/next'").?;
    try std.testing.expectEqual(@as(u64, 5), r.time);
    try std.testing.expectEqualStrings("https://example.org/next", r.url.?);

    // 3. Srcset with CDN commas
    const cb = struct {
        fn rw(_: ?*anyopaque, alloc: std.mem.Allocator, u: []const u8) std.mem.Allocator.Error![]const u8 {
            return std.mem.concat(alloc, u8, &.{ "/px/", u });
        }
    }.rw;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ss = try rewriteSrcset(arena.allocator(), "https://cdn.example/img_SX300,QL70_.jpg 2x, /hero.png 1x", null, cb);
    try std.testing.expectEqualStrings("/px/https://cdn.example/img_SX300,QL70_.jpg 2x, /px//hero.png 1x", ss);

    // 4. Encoding sniffing (BOM, header, meta charset, meta http-equiv)
    try std.testing.expectEqualStrings("UTF-16LE", sniffEncoding(&.{ 0xFF, 0xFE, 'a', 0 }, null));
    try std.testing.expectEqualStrings("Shift_JIS", sniffEncoding("<html>", "text/html; charset=sjis"));
    try std.testing.expectEqualStrings("windows-1252", sniffEncoding("<head><meta charset='latin1'></head>", null));
    try std.testing.expectEqualStrings("GBK", sniffEncoding("<meta http-equiv=\"Content-Type\" content=\"text/html; charset=gb2312\">", null));
}
