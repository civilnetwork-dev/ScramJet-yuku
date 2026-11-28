const std = @import("std");

pub const IncumbencyMode = enum {
    pst,
    stamp,
    lazystamp,
    none,

    pub fn fromSlice(s: []const u8) ?IncumbencyMode {
        if (std.mem.eql(u8, s, "pst")) return .pst;
        if (std.mem.eql(u8, s, "stamp")) return .stamp;
        if (std.mem.eql(u8, s, "lazystamp")) return .lazystamp;
        if (std.mem.eql(u8, s, "none")) return .none;
        return null;
    }
};

pub const Config = struct {
    prefix: []const u8 = "/scramjet/",

    wrapfn: []const u8 = "$scramjet$wrap",
    wrappropertybase: []const u8 = "$sj_",
    wrappropertyfn: []const u8 = "$scramjet$prop",
    callfn: []const u8 = "$scramjet$call",
    cleanrestfn: []const u8 = "$scramjet$clean",
    importfn: []const u8 = "$scramjet$import",
    rewritefn: []const u8 = "$scramjet$rewrite",
    metafn: []const u8 = "$scramjet$meta",
    pushsourcemapfn: []const u8 = "$scramjet$pushsourcemap",
    registerrealmfn: []const u8 = "$scramjet$registerrealm",

    trysetfn: []const u8 = "$scramjet$tryset",
    templocid: []const u8 = "$scramjet$temploc",
    tempreceiverid: []const u8 = "$scramjet$tempreceiver",
    tempcalleeid: []const u8 = "$scramjet$tempcallee",
    tempunusedid: []const u8 = "$scramjet$tempunused",
};

pub const Flags = struct {
    base: []const u8 = "https://example.com/",
    /// `base` escaped via `escapeJsString` for safe embedding in JS string literals.
    /// If empty, `rewrite()` computes it from `base` automatically.
    base_literal: []const u8 = "",
    sourcetag: []const u8 = "00000000",
    script_id: []const u8 = "0",

    is_module: bool = false,
    capture_errors: bool = false,
    do_sourcemaps: bool = false,
    inline_sourcemap: bool = false,
    disable_computed_wrap: bool = false,
    destructure_rewrites: bool = true,
    handler_prelude: []const u8 = "",

    incumbency: IncumbencyMode = .none,

    initiator_origin: []const u8 = "",
};

pub const UrlRewriter = struct {
    ctx: *anyopaque,
    rewriteFn: *const fn (
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        cfg: *const Config,
        flags: *const Flags,
        url: []const u8,
        module: bool,
        out: *std.ArrayList(u8),
    ) anyerror!void,

    pub fn rewrite(
        self: UrlRewriter,
        allocator: std.mem.Allocator,
        cfg: *const Config,
        flags: *const Flags,
        url: []const u8,
        module: bool,
        out: *std.ArrayList(u8),
    ) anyerror!void {
        return self.rewriteFn(self.ctx, allocator, cfg, flags, url, module, out);
    }
};

/// Escapes `s` to go safely between quotes of either `"` or `'` JS string literals.
pub fn escapeJsString(allocator: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(allocator, s.len);
    errdefer out.deinit(allocator);

    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        switch (c) {
            '\\' => {
                try out.appendSlice(allocator, "\\\\");
                i += 1;
            },
            '"' => {
                try out.appendSlice(allocator, "\\\"");
                i += 1;
            },
            '\'' => {
                try out.appendSlice(allocator, "\\'");
                i += 1;
            },
            '\n' => {
                try out.appendSlice(allocator, "\\n");
                i += 1;
            },
            '\r' => {
                try out.appendSlice(allocator, "\\r");
                i += 1;
            },
            0xE2 => {
                // U+2028 (E2 80 A8) and U+2029 (E2 80 A9)
                if (i + 2 < s.len and s[i + 1] == 0x80 and s[i + 2] == 0xA8) {
                    try out.appendSlice(allocator, "\\u2028");
                    i += 3;
                } else if (i + 2 < s.len and s[i + 1] == 0x80 and s[i + 2] == 0xA9) {
                    try out.appendSlice(allocator, "\\u2029");
                    i += 3;
                } else {
                    try out.append(allocator, c);
                    i += 1;
                }
            },
            else => {
                try out.append(allocator, c);
                i += 1;
            },
        }
    }

    return out.toOwnedSlice(allocator);
}

/// Checks if `name` is one of the ScramJet unsafe globals.
pub inline fn isUnsafeGlobal(name: []const u8) bool {
    return switch (name.len) {
        3 => std.mem.eql(u8, name, "top"),
        4 => std.mem.eql(u8, name, "eval"),
        6 => std.mem.eql(u8, name, "parent"),
        8 => std.mem.eql(u8, name, "location"),
        else => false,
    };
}
