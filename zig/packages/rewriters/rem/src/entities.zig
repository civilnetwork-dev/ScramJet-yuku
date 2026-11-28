//! WHATWG HTML5 and XML character reference decoder backed by packed binary trie
//! tables embedded from `html_decode_tree.bin` and `xml_decode_tree.bin`.

const std = @import("std");

const html_bytes = @embedFile("html_decode_tree.bin");
const xml_bytes = @embedFile("xml_decode_tree.bin");

fn loadU16Table(comptime raw: []const u8) [raw.len / 2]u16 {
    @setEvalBranchQuota(raw.len * 4 + 1000);
    var table: [raw.len / 2]u16 = undefined;
    for (0..table.len) |i| {
        table[i] = std.mem.readInt(u16, raw[i * 2 ..][0..2], .little);
    }
    return table;
}

pub const html_trie = loadU16Table(html_bytes);
pub const xml_trie = loadU16Table(xml_bytes);

const VAL_LEN_MASK: u16 = 0xC000;
const EXTRA_FLAG: u16 = 0x2000;
const COUNT_MASK: u16 = 0x1F80;
const OFFSET_MASK: u16 = 0x007F;

pub const Mode = enum(u2) {
    html_text = 0,
    xml_strict = 1,
    html_attr = 2,
};

/// Remaps invalid codepoints and legacy Windows-1252 C1 references per HTML §13.2.5.80.
pub fn sanitizeNumericCodepoint(raw: u32) u21 {
    if (raw == 0 or raw > 0x10FFFF or (raw >= 0xD800 and raw <= 0xDFFF)) {
        return 0xFFFD;
    }
    return switch (raw) {
        0x80 => 0x20AC,
        0x82 => 0x201A,
        0x83 => 0x0192,
        0x84 => 0x201E,
        0x85 => 0x2026,
        0x86 => 0x2020,
        0x87 => 0x2021,
        0x88 => 0x02C6,
        0x89 => 0x2030,
        0x8A => 0x0160,
        0x8B => 0x2039,
        0x8C => 0x0152,
        0x8E => 0x017D,
        0x91 => 0x2018,
        0x92 => 0x2019,
        0x93 => 0x201C,
        0x94 => 0x201D,
        0x95 => 0x2022,
        0x96 => 0x2013,
        0x97 => 0x2014,
        0x98 => 0x02DC,
        0x99 => 0x2122,
        0x9A => 0x0161,
        0x9B => 0x203A,
        0x9C => 0x0153,
        0x9E => 0x017E,
        0x9F => 0x0178,
        else => @intCast(raw),
    };
}

fn stepTrie(trie: []const u16, node_word: u16, children_base: usize, byte: u8) ?usize {
    const branch_cnt: usize = (node_word & COUNT_MASK) >> 7;
    const jump: usize = node_word & OFFSET_MASK;

    if (branch_cnt == 0) {
        return if (jump != 0 and byte == jump) children_base else null;
    }
    if (jump != 0) {
        if (byte < jump) return null;
        const idx = @as(usize, byte) - jump;
        if (idx >= branch_cnt) return null;
        const target = trie[children_base + idx];
        return if (target == 0) null else @as(usize, target - 1);
    }

    const key_words = (branch_cnt + 1) >> 1;
    var left: usize = 0;
    var right: usize = branch_cnt;
    while (left < right) {
        const mid = left + (right - left) / 2;
        const word = trie[children_base + (mid >> 1)];
        const key: u8 = @intCast(if ((mid & 1) == 0) word & 0xFF else (word >> 8) & 0xFF);
        if (key < byte) {
            left = mid + 1;
        } else if (key > byte) {
            right = mid;
        } else {
            return @as(usize, trie[children_base + key_words + mid]);
        }
    }
    return null;
}

pub const DecodedScalar = struct {
    first: u21 = 0,
    second: ?u21 = null,
    consumed: usize = 0,

    pub fn writeUtf8(self: DecodedScalar, out: *std.ArrayList(u8), alloc: std.mem.Allocator) !void {
        var tmp: [4]u8 = undefined;
        const n1 = std.unicode.utf8Encode(self.first, &tmp) catch std.unicode.utf8Encode(0xFFFD, &tmp) catch unreachable;
        try out.appendSlice(alloc, tmp[0..n1]);
        if (self.second) |cp2| {
            const n2 = std.unicode.utf8Encode(cp2, &tmp) catch std.unicode.utf8Encode(0xFFFD, &tmp) catch unreachable;
            try out.appendSlice(alloc, tmp[0..n2]);
        }
    }
};

fn decodeNodePayload(trie: []const u16, idx: usize, val_len: usize, consumed: usize) DecodedScalar {
    const first_unit: u16 = if (val_len == 1)
        trie[idx] & ~(VAL_LEN_MASK | EXTRA_FLAG)
    else
        trie[idx + 1];

    if (val_len == 3) {
        const second_unit: u16 = trie[idx + 2];
        if (first_unit >= 0xD800 and first_unit <= 0xDBFF and second_unit >= 0xDC00 and second_unit <= 0xDFFF) {
            const combined: u21 = 0x10000 + (@as(u21, first_unit - 0xD800) << 10) + @as(u21, second_unit - 0xDC00);
            return .{ .first = combined, .second = null, .consumed = consumed };
        }
        return .{ .first = first_unit, .second = second_unit, .consumed = consumed };
    }
    return .{ .first = first_unit, .second = null, .consumed = consumed };
}

fn isAttrTerminatorBlocked(b: u8) bool {
    return b == '=' or std.ascii.isAlphanumeric(b);
}

/// Chunk-aware streaming entity decoder used by the htmlparser2-compatible parser.
pub const StreamDecoder = struct {
    const Phase = enum { start, num_kind, dec, hex, named };

    trie: []const u16,
    phase: Phase = .start,
    mode: Mode = .xml_strict,
    consumed: usize = 1,
    acc: u32 = 0,
    node_idx: usize = 0,
    pending_extra: usize = 1,
    run_pos: usize = 0,
    output: DecodedScalar = .{},

    pub fn init(xml_mode: bool) StreamDecoder {
        return .{ .trie = if (xml_mode) &xml_trie else &html_trie };
    }

    pub fn begin(self: *StreamDecoder, mode: Mode) void {
        self.mode = mode;
        self.phase = .start;
        self.consumed = 1;
        self.acc = 0;
        self.node_idx = 0;
        self.pending_extra = 1;
        self.run_pos = 0;
        self.output = .{};
    }

    /// Feeds bytes starting at `offset`. Returns `-1` if truncated mid-entity,
    /// `0` if not an entity, or `> 0` bytes consumed with `self.output` ready.
    pub fn feed(self: *StreamDecoder, bytes: []const u8, offset: usize) isize {
        if (offset >= bytes.len) return -1;
        return switch (self.phase) {
            .start => {
                if (bytes[offset] == '#') {
                    self.phase = .num_kind;
                    self.consumed += 1;
                    return self.feedNumKind(bytes, offset + 1);
                }
                self.phase = .named;
                return self.feedNamed(bytes, offset);
            },
            .num_kind => self.feedNumKind(bytes, offset),
            .dec => self.feedDec(bytes, offset),
            .hex => self.feedHex(bytes, offset),
            .named => self.feedNamed(bytes, offset),
        };
    }

    pub fn flushEof(self: *StreamDecoder) usize {
        return switch (self.phase) {
            .named => if (self.acc != 0 and (self.mode != .html_attr or self.acc == self.node_idx))
                @intCast(self.finishLegacyNamed())
            else
                0,
            .dec => @intCast(self.finishNumeric(0, 2)),
            .hex => @intCast(self.finishNumeric(0, 3)),
            .start, .num_kind => 0,
        };
    }

    fn feedNumKind(self: *StreamDecoder, bytes: []const u8, pos: usize) isize {
        if (pos >= bytes.len) return -1;
        if (bytes[pos] == 'x' or bytes[pos] == 'X') {
            self.phase = .hex;
            self.consumed += 1;
            return self.feedHex(bytes, pos + 1);
        }
        self.phase = .dec;
        return self.feedDec(bytes, pos);
    }

    fn feedDec(self: *StreamDecoder, bytes: []const u8, start: usize) isize {
        var i = start;
        while (i < bytes.len) : (i += 1) {
            const c = bytes[i];
            if (c >= '0' and c <= '9') {
                if (self.acc <= 0x110000) self.acc = self.acc * 10 + (c - '0');
                self.consumed += 1;
            } else {
                return self.finishNumeric(c, 2);
            }
        }
        return -1;
    }

    fn feedHex(self: *StreamDecoder, bytes: []const u8, start: usize) isize {
        var i = start;
        while (i < bytes.len) : (i += 1) {
            const c = bytes[i];
            const val: ?u32 = switch (c) {
                '0'...'9' => c - '0',
                'a'...'f' => c - 'a' + 10,
                'A'...'F' => c - 'A' + 10,
                else => null,
            };
            if (val) |d| {
                if (self.acc <= 0x110000) self.acc = self.acc * 16 + d;
                self.consumed += 1;
            } else {
                return self.finishNumeric(c, 3);
            }
        }
        return -1;
    }

    fn finishNumeric(self: *StreamDecoder, stop_byte: u8, min_prefix: usize) isize {
        if (self.consumed <= min_prefix) return 0;
        if (stop_byte == ';') {
            self.consumed += 1;
        } else if (self.mode == .xml_strict) {
            return 0;
        }
        self.output = .{
            .first = sanitizeNumericCodepoint(self.acc),
            .second = null,
            .consumed = self.consumed,
        };
        return @intCast(self.consumed);
    }

    fn feedNamed(self: *StreamDecoder, bytes: []const u8, start: usize) isize {
        var i = start;
        var word = self.trie[self.node_idx];
        var vlen: usize = (word & VAL_LEN_MASK) >> 14;

        while (i < bytes.len) {
            if (vlen == 0 and (word & EXTRA_FLAG) != 0) {
                const rlen: usize = (word & COUNT_MASK) >> 7;
                if (self.run_pos == 0) {
                    const first_ch: u8 = @intCast(word & OFFSET_MASK);
                    if (bytes[i] != first_ch) {
                        return if (self.acc == 0) 0 else self.finishLegacyNamed();
                    }
                    i += 1;
                    self.pending_extra += 1;
                    self.run_pos += 1;
                }
                while (self.run_pos < rlen) {
                    if (i >= bytes.len) return -1;
                    const p = self.run_pos - 1;
                    const pw = self.trie[self.node_idx + 1 + (p >> 1)];
                    const want: u8 = @intCast(if ((p & 1) == 0) pw & 0xFF else (pw >> 8) & 0xFF);
                    if (bytes[i] != want) {
                        self.run_pos = 0;
                        return if (self.acc == 0) 0 else self.finishLegacyNamed();
                    }
                    i += 1;
                    self.pending_extra += 1;
                    self.run_pos += 1;
                }
                self.run_pos = 0;
                self.node_idx += 1 + (rlen >> 1);
                word = self.trie[self.node_idx];
                vlen = (word & VAL_LEN_MASK) >> 14;
            }

            if (i >= bytes.len) break;
            const c = bytes[i];

            if (c == ';' and vlen != 0 and (word & EXTRA_FLAG) != 0) {
                const total = self.consumed + self.pending_extra;
                self.output = decodeNodePayload(self.trie, self.node_idx, vlen, total);
                return @intCast(total);
            }

            const next_node = stepTrie(self.trie, word, self.node_idx + @max(@as(usize, 1), vlen), c) orelse {
                if (self.acc == 0 or (self.mode == .html_attr and (vlen == 0 or isAttrTerminatorBlocked(c)))) {
                    return 0;
                }
                return self.finishLegacyNamed();
            };

            self.node_idx = next_node;
            word = self.trie[self.node_idx];
            vlen = (word & VAL_LEN_MASK) >> 14;

            if (vlen != 0) {
                if (c == ';') {
                    const total = self.consumed + self.pending_extra;
                    self.output = decodeNodePayload(self.trie, self.node_idx, vlen, total);
                    return @intCast(total);
                }
                if (self.mode != .xml_strict and (word & EXTRA_FLAG) == 0) {
                    self.acc = @intCast(self.node_idx);
                    self.consumed += self.pending_extra;
                    self.pending_extra = 0;
                }
            }
            i += 1;
            self.pending_extra += 1;
        }
        return -1;
    }

    fn finishLegacyNamed(self: *StreamDecoder) isize {
        const idx: usize = @intCast(self.acc);
        const vlen: usize = (self.trie[idx] & VAL_LEN_MASK) >> 14;
        self.output = decodeNodePayload(self.trie, idx, vlen, self.consumed);
        return @intCast(self.consumed);
    }
};

/// Codepoint-by-codepoint named character reference matcher used by `rem`'s WHATWG `Tokenizer`.
pub const Matcher = struct {
    pub const Step = enum {
        consume_and_continue,
        consume_and_end,
        dont_consume_and_end,
    };

    pub const OptionalSecond = struct {
        value: ?u21,
        pub fn asInt(self: OptionalSecond) ?u21 {
            return self.value;
        }
    };

    pub const Pair = struct {
        first: u21,
        second: OptionalSecond,
    };

    overconsumed_code_points: usize = 0,
    ends_with_semicolon: bool = false,

    node_idx: usize = 0,
    run_pos: usize = 0,
    matched_idx: ?usize = null,
    matched_len: usize = 0,
    seen: usize = 0,

    pub fn tryConsumeCodePoint(self: *Matcher, cp: u21) Step {
        if (cp > 0x7F) {
            self.overconsumed_code_points = self.seen - self.matched_len;
            return .dont_consume_and_end;
        }
        const b: u8 = @intCast(cp);
        var word = html_trie[self.node_idx];
        var vlen: usize = (word & VAL_LEN_MASK) >> 14;

        if (vlen == 0 and (word & EXTRA_FLAG) != 0) {
            const rlen: usize = (word & COUNT_MASK) >> 7;
            const want: u8 = if (self.run_pos == 0)
                @intCast(word & OFFSET_MASK)
            else blk: {
                const p = self.run_pos - 1;
                const pw = html_trie[self.node_idx + 1 + (p >> 1)];
                break :blk @intCast(if ((p & 1) == 0) pw & 0xFF else (pw >> 8) & 0xFF);
            };
            if (b != want) {
                self.overconsumed_code_points = self.seen - self.matched_len;
                return .dont_consume_and_end;
            }
            self.seen += 1;
            self.run_pos += 1;
            if (self.run_pos == rlen) {
                self.run_pos = 0;
                self.node_idx += 1 + (rlen >> 1);
                word = html_trie[self.node_idx];
                vlen = (word & VAL_LEN_MASK) >> 14;
                if (vlen != 0 and (word & EXTRA_FLAG) == 0) {
                    self.matched_idx = self.node_idx;
                    self.matched_len = self.seen;
                    self.ends_with_semicolon = false;
                }
            }
            return .consume_and_continue;
        }

        if (b == ';' and vlen != 0 and (word & EXTRA_FLAG) != 0) {
            self.seen += 1;
            self.matched_idx = self.node_idx;
            self.matched_len = self.seen;
            self.ends_with_semicolon = true;
            self.overconsumed_code_points = 0;
            return .consume_and_end;
        }

        const next_node = stepTrie(&html_trie, word, self.node_idx + @max(@as(usize, 1), vlen), b) orelse {
            self.overconsumed_code_points = self.seen - self.matched_len;
            return .dont_consume_and_end;
        };

        self.node_idx = next_node;
        self.seen += 1;
        word = html_trie[self.node_idx];
        vlen = (word & VAL_LEN_MASK) >> 14;

        if (vlen != 0) {
            if (b == ';') {
                self.matched_idx = self.node_idx;
                self.matched_len = self.seen;
                self.ends_with_semicolon = true;
                self.overconsumed_code_points = 0;
                return .consume_and_end;
            }
            if ((word & EXTRA_FLAG) == 0) {
                self.matched_idx = self.node_idx;
                self.matched_len = self.seen;
                self.ends_with_semicolon = false;
            }
        }
        return .consume_and_continue;
    }

    pub fn getCodepoints(self: *const Matcher) ?Pair {
        const idx = self.matched_idx orelse return null;
        const vlen: usize = (html_trie[idx] & VAL_LEN_MASK) >> 14;
        const decoded = decodeNodePayload(&html_trie, idx, vlen, self.matched_len);
        return .{ .first = decoded.first, .second = .{ .value = decoded.second } };
    }
};

test "StreamDecoder and Matcher decode named, numeric, legacy, multi-cp, and astral entities" {
    var dec = StreamDecoder.init(false);
    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 5), dec.feed("amp;z", 0));
    try std.testing.expectEqual(@as(u21, '&'), dec.output.first);
    try std.testing.expectEqual(@as(?u21, null), dec.output.second);

    // Multi-codepoint entity (&NotGreaterFullEqual; = 21 bytes)
    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 21), dec.feed("NotGreaterFullEqual; ", 0));
    try std.testing.expectEqual(@as(u21, 0x2267), dec.output.first);
    try std.testing.expectEqual(@as(?u21, 0x0338), dec.output.second);

    // Astral entity
    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 5), dec.feed("Afr; ", 0));
    try std.testing.expectEqual(@as(u21, 0x1D504), dec.output.first);
    try std.testing.expectEqual(@as(?u21, null), dec.output.second);

    // Legacy vs attribute mode
    dec.begin(.html_attr);
    try std.testing.expectEqual(@as(isize, 0), dec.feed("notit;", 0));
    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 4), dec.feed("notit;", 0));
    try std.testing.expectEqual(@as(u21, 0x00AC), dec.output.first);

    // Numeric & C1 control mapping
    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 6), dec.feed("#128; ", 0));
    try std.testing.expectEqual(@as(u21, 0x20AC), dec.output.first);

    dec.begin(.html_text);
    try std.testing.expectEqual(@as(isize, 9), dec.feed("#x1f604; ", 0));
    try std.testing.expectEqual(@as(u21, 0x1F604), dec.output.first);

    // XML strict mode
    var xdec = StreamDecoder.init(true);
    xdec.begin(.xml_strict);
    try std.testing.expectEqual(@as(isize, 0), xdec.feed("amp ", 0));
    xdec.begin(.xml_strict);
    try std.testing.expectEqual(@as(isize, 5), xdec.feed("amp; ", 0));
    try std.testing.expectEqual(@as(u21, '&'), xdec.output.first);

    // rem Tokenizer Matcher
    var m = Matcher{};
    for ("NotGreaterFullEqual;") |c| {
        const s = m.tryConsumeCodePoint(c);
        try std.testing.expectEqual(if (c == ';') Matcher.Step.consume_and_end else Matcher.Step.consume_and_continue, s);
    }
    const pair = m.getCodepoints().?;
    try std.testing.expectEqual(@as(u21, 0x2267), pair.first);
    try std.testing.expectEqual(@as(?u21, 0x0338), pair.second.asInt());
}
