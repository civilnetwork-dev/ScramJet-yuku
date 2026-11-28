const std = @import("std");
const yuku = @import("yuku");
const ast = yuku.ast;
const cfg_mod = @import("cfg.zig");

pub const Span = ast.Span;
pub const Config = cfg_mod.Config;
pub const Flags = cfg_mod.Flags;

pub const CallReceiver = enum {
    undefined_val,
    this_val,

    pub fn asStr(self: CallReceiver) []const u8 {
        return switch (self) {
            .undefined_val => "void 0",
            .this_val => "this",
        };
    }
};

inline fn shortCircuit(throws: bool) []const u8 {
    return if (throws) "(void 0)()" else "void 0";
}

pub const JsChangeType = union(enum) {
    wrap_fn_left: struct { enclose: bool },
    wrap_fn_right: struct { enclose: bool },

    wrap_property_left,
    wrap_property_right,
    rewrite_property: struct { ident: []const u8 },
    rebind_property: struct { ident: []const u8, tempvar: bool },
    temp_var,

    wrap_object_assignment_left: struct {
        restids: []const []const u8,
        location_assigned: bool,
    },

    scram_err_fn: struct { ident: []const u8 },
    eval_rewrite_fn,
    shorthand_obj: struct { ident: []const u8 },
    source_tag,

    import_fn,
    meta_fn,
    assignment_left: struct {
        name: []const u8,
        op: []const u8,
    },

    call_fn_prelude,
    call_fn_left: struct {
        computed: bool,
        optional: bool,
        optional_call: bool,
        throws: bool,
    },
    call_fn_right: struct {
        computed: bool,
        optional_call: bool,
    },
    literal_call_fn_left: struct {
        receiver: CallReceiver,
        optional_call: bool,
    },
    literal_call_fn_right: struct {
        receiver: CallReceiver,
    },
    chain_guard: struct {
        computed: bool,
        throws: bool,
    },

    opening_paren,
    closing_paren: struct { semi: bool, replace: bool },
    closing_brace: struct { semi: bool, replace: bool },
    semicolon,

    replace: struct { text: []const u8 },
    delete,

    clean_function: struct {
        restids: []const []const u8,
        expression: bool,
        location_assigned: bool,
        wrap: bool,
        declare_local_location: bool,
    },
    clean_variable_declaration: struct {
        restids: []const []const u8,
        location_assigned: bool,
        declare_local_location: bool,
    },
};

pub const JsChange = struct {
    span: Span,
    ty: JsChangeType,
    seq: u32,

    pub fn isInsert(self: JsChange) bool {
        return switch (self.ty) {
            .wrap_fn_left,
            .wrap_fn_right,
            .wrap_property_left,
            .wrap_property_right,
            .wrap_object_assignment_left,
            .scram_err_fn,
            .eval_rewrite_fn,
            .shorthand_obj,
            .source_tag,
            .opening_paren,
            .semicolon,
            .clean_function,
            .clean_variable_declaration,
            => true,
            .closing_paren => |c| !c.replace,
            .closing_brace => |c| !c.replace,
            .rewrite_property,
            .rebind_property,
            .temp_var,
            .import_fn,
            .meta_fn,
            .assignment_left,
            .call_fn_prelude,
            .call_fn_left,
            .call_fn_right,
            .literal_call_fn_left,
            .literal_call_fn_right,
            .chain_guard,
            .replace,
            .delete,
            => false,
        };
    }

    pub fn lessThan(_: void, a: JsChange, b: JsChange) bool {
        if (a.span.start != b.span.start) return a.span.start < b.span.start;

        // Exact priority ordering matching ScramJet V3 changes.rs Ord impl
        const pa = priority(a.ty);
        const pb = priority(b.ty);
        if (pa != pb) return pa < pb;

        // Empty spans (pure inserts) before non-empty spans (replaces)
        const a_empty = a.span.start == a.span.end;
        const b_empty = b.span.start == b.span.end;
        if (a_empty != b_empty) return a_empty;

        // Preserve insertion order deterministically
        return a.seq < b.seq;
    }

    inline fn priority(ty: JsChangeType) u8 {
        return switch (ty) {
            .semicolon => 0,
            .clean_function => 1,
            .scram_err_fn => 2,
            .wrap_fn_right => 3,
            else => 4,
        };
    }
};

pub const TransformResult = struct {
    source: []u8,
    map: []u8,
};

pub const TransformError = error{
    OutOfBounds,
    AddedTooLarge,
    OutOfMemory,
};

pub const JsChanges = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(JsChange) = .empty,
    next_seq: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) JsChanges {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *JsChanges) void {
        self.items.deinit(self.allocator);
    }

    pub fn clearRetainingCapacity(self: *JsChanges) void {
        self.items.clearRetainingCapacity();
        self.next_seq = 0;
    }

    pub fn mark(self: *const JsChanges) usize {
        return self.items.items.len;
    }

    pub fn rewritesAtSince(self: *const JsChanges, m: usize, pos: u32) bool {
        for (self.items.items[m..]) |c| {
            if (c.span.start == pos) return true;
        }
        return false;
    }

    pub fn hasChangesSince(self: *const JsChanges, m: usize) bool {
        return self.items.items.len > m;
    }

    pub fn push(self: *JsChanges, span: Span, ty: JsChangeType) std.mem.Allocator.Error!void {
        const seq = self.next_seq;
        self.next_seq += 1;
        try self.items.append(self.allocator, .{
            .span = span,
            .ty = ty,
            .seq = seq,
        });
    }

    // High-level rewrite helpers matching ScramJet V3 rewrite.rs

    pub fn addWrapFn(self: *JsChanges, span: Span, enclose: bool) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.start, .end = span.start }, .{ .wrap_fn_left = .{ .enclose = enclose } });
        try self.push(.{ .start = span.end, .end = span.end }, .{ .wrap_fn_right = .{ .enclose = enclose } });
    }

    pub fn addWrapNew(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.start, .end = span.start }, .opening_paren);
        try self.push(.{ .start = span.end, .end = span.end }, .{ .closing_paren = .{ .semi = false, .replace = false } });
    }

    pub fn addWrapProperty(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.start, .end = span.start }, .wrap_property_left);
        try self.push(.{ .start = span.end, .end = span.end }, .wrap_property_right);
    }

    pub fn addRewriteProperty(self: *JsChanges, span: Span, ident: []const u8) std.mem.Allocator.Error!void {
        try self.push(span, .{ .rewrite_property = .{ .ident = ident } });
    }

    pub fn addRebindProperty(self: *JsChanges, span: Span, ident: []const u8, tempvar: bool) std.mem.Allocator.Error!void {
        try self.push(span, .{ .rebind_property = .{ .ident = ident, .tempvar = tempvar } });
    }

    pub fn addTempVar(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(span, .temp_var);
    }

    pub fn addWrapObjectAssignment(
        self: *JsChanges,
        span: Span,
        restids: []const []const u8,
        location_assigned: bool,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.start, .end = span.start }, .{
            .wrap_object_assignment_left = .{
                .restids = restids,
                .location_assigned = location_assigned,
            },
        });
        try self.push(.{ .start = span.end, .end = span.end }, .{
            .closing_paren = .{ .semi = false, .replace = false },
        });
    }

    pub fn addCleanFunction(
        self: *JsChanges,
        span: Span,
        restids: []const []const u8,
        expression: bool,
        location_assigned: bool,
        wrap: bool,
        declare_local_location: bool,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.start, .end = span.start }, .{
            .clean_function = .{
                .restids = restids,
                .expression = expression,
                .location_assigned = location_assigned,
                .wrap = wrap,
                .declare_local_location = declare_local_location,
            },
        });
        if (expression) {
            try self.push(.{ .start = span.end, .end = span.end }, .{
                .closing_paren = .{ .semi = false, .replace = false },
            });
        } else if (wrap) {
            try self.push(.{ .start = span.end, .end = span.end }, .{
                .closing_brace = .{ .semi = false, .replace = false },
            });
        }
    }

    pub fn addCleanVariableDeclaration(
        self: *JsChanges,
        span: Span,
        restids: []const []const u8,
        location_assigned: bool,
        declare_local_location: bool,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.end, .end = span.end }, .{
            .clean_variable_declaration = .{
                .restids = restids,
                .location_assigned = location_assigned,
                .declare_local_location = declare_local_location,
            },
        });
    }

    pub fn addMemberCallFn(
        self: *JsChanges,
        call_span: Span,
        args: ?Span,
        object: Span,
        expression: Span,
        optional: bool,
        computed: bool,
        optional_call: bool,
        guards: u32,
        throws: bool,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = call_span.start, .end = object.start }, .call_fn_prelude);
        try self.push(.{ .start = object.end, .end = expression.start }, .{
            .call_fn_left = .{
                .computed = computed,
                .optional = optional,
                .optional_call = optional_call,
                .throws = throws,
            },
        });

        var closing: u32 = guards + 1;
        if (args) |ar| {
            try self.push(.{ .start = expression.end, .end = ar.start }, .{
                .call_fn_right = .{ .computed = computed, .optional_call = optional_call },
            });
        } else {
            try self.push(.{ .start = expression.end, .end = call_span.end }, .{
                .call_fn_right = .{ .computed = computed, .optional_call = optional_call },
            });
            closing += 1;
        }
        if (optional and optional_call) {
            closing += 1;
        }
        for (0..closing) |_| {
            try self.push(.{ .start = call_span.end, .end = call_span.end }, .{
                .closing_paren = .{ .semi = false, .replace = false },
            });
        }
    }

    pub fn addChainGuard(self: *JsChanges, span: Span, computed: bool, throws: bool) std.mem.Allocator.Error!void {
        try self.push(span, .{ .chain_guard = .{ .computed = computed, .throws = throws } });
    }

    pub fn addLiteralCallFn(
        self: *JsChanges,
        call_span: Span,
        args: ?Span,
        inner: Span,
        receiver: CallReceiver,
        optional_call: bool,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = call_span.start, .end = call_span.start }, .{
            .literal_call_fn_left = .{ .receiver = receiver, .optional_call = optional_call },
        });
        if (!optional_call) {
            if (args) |ar| {
                try self.push(.{ .start = inner.end, .end = ar.start }, .{ .replace = .{ .text = "," } });
            } else {
                try self.push(.{ .start = inner.end, .end = call_span.end }, .{
                    .closing_paren = .{ .semi = false, .replace = true },
                });
            }
        } else {
            if (args) |ar| {
                try self.push(.{ .start = inner.end, .end = ar.start }, .{
                    .literal_call_fn_right = .{ .receiver = receiver },
                });
                try self.push(.{ .start = call_span.end, .end = call_span.end }, .{
                    .closing_paren = .{ .semi = false, .replace = false },
                });
            } else {
                try self.push(.{ .start = inner.end, .end = call_span.end }, .{
                    .literal_call_fn_right = .{ .receiver = receiver },
                });
                try self.push(.{ .start = call_span.end, .end = call_span.end }, .{
                    .closing_paren = .{ .semi = false, .replace = false },
                });
                try self.push(.{ .start = call_span.end, .end = call_span.end }, .{
                    .closing_paren = .{ .semi = false, .replace = false },
                });
            }
        }
    }

    pub fn addEval(self: *JsChanges, inner: Span) std.mem.Allocator.Error!void {
        try self.push(.{ .start = inner.start, .end = inner.start }, .eval_rewrite_fn);
        try self.push(.{ .start = inner.end, .end = inner.end }, .{
            .closing_paren = .{ .semi = false, .replace = false },
        });
    }

    pub fn addAssignment(
        self: *JsChanges,
        assign_span: Span,
        name: []const u8,
        rhs: Span,
        op: []const u8,
    ) std.mem.Allocator.Error!void {
        try self.push(.{ .start = assign_span.start, .end = rhs.start }, .{
            .assignment_left = .{ .name = name, .op = op },
        });
        try self.push(.{ .start = rhs.end, .end = assign_span.end }, .{
            .closing_paren = .{ .semi = false, .replace = true },
        });
    }

    pub fn addShorthandObj(self: *JsChanges, span: Span, name: []const u8) std.mem.Allocator.Error!void {
        try self.push(.{ .start = span.end, .end = span.end }, .{ .shorthand_obj = .{ .ident = name } });
    }

    pub fn addScramErr(self: *JsChanges, pos: u32, ident: []const u8) std.mem.Allocator.Error!void {
        try self.push(.{ .start = pos, .end = pos }, .{ .scram_err_fn = .{ .ident = ident } });
    }

    pub fn addSourceTag(self: *JsChanges, pos: u32) std.mem.Allocator.Error!void {
        try self.push(.{ .start = pos, .end = pos }, .source_tag);
    }

    pub fn addSemicolon(self: *JsChanges, pos: u32) std.mem.Allocator.Error!void {
        try self.push(.{ .start = pos, .end = pos }, .semicolon);
    }

    pub fn addImportFn(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(span, .import_fn);
    }

    pub fn addMetaFn(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(span, .meta_fn);
    }

    pub fn addReplace(self: *JsChanges, span: Span, text: []const u8) std.mem.Allocator.Error!void {
        try self.push(span, .{ .replace = .{ .text = text } });
    }

    pub fn addEmptyStatement(self: *JsChanges, span: Span) std.mem.Allocator.Error!void {
        try self.push(span, .{ .replace = .{ .text = ";" } });
    }

    /// Sorts all accumulated changes, applies them in one linear pass over `js`,
    /// and optionally constructs the binary sourcemap matching `sourcemaps.ts`.
    pub fn perform(
        self: *JsChanges,
        out_alloc: std.mem.Allocator,
        js: []const u8,
        cfg: *const Config,
        flags: *const Flags,
        base_literal: []const u8,
        build_map: bool,
    ) TransformError!TransformResult {
        const changes = self.items.items;
        if (changes.len > 1) {
            std.mem.sortUnstable(JsChange, changes, {}, JsChange.lessThan);
        }

        var buffer: std.ArrayList(u8) = .empty;
        errdefer buffer.deinit(out_alloc);
        try buffer.ensureTotalCapacity(out_alloc, js.len + (changes.len * 16));

        var map: std.ArrayList(u8) = .empty;
        errdefer map.deinit(out_alloc);
        if (build_map) {
            try map.ensureTotalCapacity(out_alloc, changes.len * 16 + 4);
            var cnt_bytes: [4]u8 = undefined;
            std.mem.writeInt(u32, &cnt_bytes, @intCast(changes.len), .little);
            try map.appendSlice(out_alloc, &cnt_bytes);
        }

        var cursor: u32 = 0;
        var offset: i32 = 0;

        for (changes) |change| {
            const start = change.span.start;
            const end = change.span.end;
            if (start < cursor or end < start or end > js.len) {
                return error.OutOfBounds;
            }

            try buffer.appendSlice(out_alloc, js[cursor..start]);

            const before_len = buffer.items.len;
            try writeChange(&buffer, out_alloc, change, cfg, flags, base_literal, offset);
            const written_usize = buffer.items.len - before_len;
            const written: u32 = std.math.cast(u32, written_usize) orelse return error.AddedTooLarge;

            if (build_map) {
                const mapped_pos: u32 = @bitCast(@as(i32, @bitCast(start)) +% offset);
                var hdr: [8]u8 = undefined;
                std.mem.writeInt(u32, hdr[0..4], mapped_pos, .little);
                std.mem.writeInt(u32, hdr[4..8], written, .little);
                try map.appendSlice(out_alloc, &hdr);
            }

            if (change.isInsert()) {
                try buffer.appendSlice(out_alloc, js[start..end]);
                if (build_map) {
                    try map.append(out_alloc, 0);
                }
                const w_i32 = std.math.cast(i32, written) orelse return error.AddedTooLarge;
                offset +%= w_i32;
            } else {
                const old_len: u32 = end - start;
                if (build_map) {
                    try map.append(out_alloc, 1);
                    var old_len_bytes: [4]u8 = undefined;
                    std.mem.writeInt(u32, &old_len_bytes, old_len, .little);
                    try map.appendSlice(out_alloc, &old_len_bytes);
                    try map.appendSlice(out_alloc, js[start..end]);
                }
                const w_i32 = std.math.cast(i32, written) orelse return error.AddedTooLarge;
                const old_i32 = std.math.cast(i32, old_len) orelse return error.AddedTooLarge;
                offset +%= (w_i32 -% old_i32);
            }

            cursor = end;
        }

        try buffer.appendSlice(out_alloc, js[cursor..]);

        return .{
            .source = try buffer.toOwnedSlice(out_alloc),
            .map = try map.toOwnedSlice(out_alloc),
        };
    }
};

fn writeCleanSteps(
    buf: *std.ArrayList(u8),
    alloc: std.mem.Allocator,
    cfg: *const Config,
    restids: []const []const u8,
    location_assigned: bool,
    sep: u8,
) std.mem.Allocator.Error!void {
    for (restids) |id| {
        try buf.appendSlice(alloc, cfg.cleanrestfn);
        try buf.append(alloc, '(');
        try buf.appendSlice(alloc, id);
        try buf.append(alloc, ')');
        try buf.append(alloc, sep);
    }
    if (location_assigned) {
        try buf.appendSlice(alloc, cfg.trysetfn);
        try buf.appendSlice(alloc, "(location,\"=\",");
        try buf.appendSlice(alloc, cfg.templocid);
        try buf.appendSlice(alloc, ")||(location=");
        try buf.appendSlice(alloc, cfg.templocid);
        try buf.append(alloc, ')');
        try buf.append(alloc, sep);
    }
}

fn writeChange(
    buf: *std.ArrayList(u8),
    alloc: std.mem.Allocator,
    change: JsChange,
    cfg: *const Config,
    flags: *const Flags,
    base_literal: []const u8,
    offset: i32,
) std.mem.Allocator.Error!void {
    switch (change.ty) {
        .wrap_fn_left => |w| {
            if (w.enclose) try buf.append(alloc, '(');
            try buf.appendSlice(alloc, cfg.wrapfn);
            try buf.append(alloc, '(');
        },
        .wrap_fn_right => |w| {
            try buf.appendSlice(alloc, if (w.enclose) "))" else ")");
        },
        .wrap_property_left => {
            try buf.appendSlice(alloc, cfg.wrappropertyfn);
            try buf.appendSlice(alloc, "((");
        },
        .wrap_property_right => {
            try buf.appendSlice(alloc, "))");
        },
        .rewrite_property => |p| {
            try buf.appendSlice(alloc, cfg.wrappropertybase);
            try buf.appendSlice(alloc, p.ident);
        },
        .rebind_property => |p| {
            try buf.appendSlice(alloc, cfg.wrappropertybase);
            try buf.appendSlice(alloc, p.ident);
            try buf.append(alloc, ':');
            try buf.appendSlice(alloc, if (p.tempvar) cfg.templocid else p.ident);
        },
        .temp_var => {
            try buf.appendSlice(alloc, cfg.templocid);
        },
        .wrap_object_assignment_left => |w| {
            try buf.appendSlice(alloc, "((t)=>");
            try buf.append(alloc, '(');
            try writeCleanSteps(buf, alloc, cfg, w.restids, w.location_assigned, ',');
            try buf.appendSlice(alloc, "t))(");
        },
        .clean_function => |c| {
            if (c.expression) {
                try buf.append(alloc, '(');
                try writeCleanSteps(buf, alloc, cfg, c.restids, c.location_assigned, ',');
            } else {
                try buf.append(alloc, if (c.wrap) '{' else ';');
                if (c.declare_local_location) {
                    try buf.appendSlice(alloc, "var location;");
                }
                try writeCleanSteps(buf, alloc, cfg, c.restids, c.location_assigned, ';');
            }
        },
        .clean_variable_declaration => |c| {
            try buf.append(alloc, ',');
            try buf.appendSlice(alloc, cfg.tempunusedid);
            try buf.appendSlice(alloc, "=(");
            try writeCleanSteps(buf, alloc, cfg, c.restids, c.location_assigned, ',');
            if (c.declare_local_location) {
                try buf.appendSlice(alloc, "0),location");
            } else {
                try buf.appendSlice(alloc, "0)");
            }
        },
        .scram_err_fn => |e| {
            try buf.appendSlice(alloc, "$scramerr(");
            try buf.appendSlice(alloc, e.ident);
            try buf.appendSlice(alloc, ");");
        },
        .eval_rewrite_fn => {
            try buf.appendSlice(alloc, cfg.rewritefn);
            try buf.append(alloc, '(');
        },
        .shorthand_obj => |s| {
            try buf.append(alloc, ':');
            try buf.appendSlice(alloc, cfg.wrapfn);
            try buf.append(alloc, '(');
            try buf.appendSlice(alloc, s.ident);
            try buf.append(alloc, ')');
        },
        .source_tag => {
            const pos: u32 = @bitCast(@as(i32, @bitCast(change.span.start)) +% offset);
            var num_buf: [16]u8 = undefined;
            const num_str = std.fmt.bufPrint(&num_buf, "{d}", .{pos}) catch unreachable;
            try buf.appendSlice(alloc, "/*scramtag ");
            try buf.appendSlice(alloc, num_str);
            try buf.append(alloc, ' ');
            try buf.appendSlice(alloc, flags.sourcetag);
            try buf.appendSlice(alloc, "*/");
        },
        .import_fn => {
            try buf.appendSlice(alloc, cfg.importfn);
            try buf.appendSlice(alloc, "(\"");
            try buf.appendSlice(alloc, base_literal);
            try buf.appendSlice(alloc, "\",");
        },
        .meta_fn => {
            try buf.appendSlice(alloc, cfg.metafn);
            try buf.appendSlice(alloc, "(import.meta,\"");
            try buf.appendSlice(alloc, base_literal);
            try buf.appendSlice(alloc, "\")");
        },
        .call_fn_prelude => {
            try buf.append(alloc, '(');
            try buf.appendSlice(alloc, cfg.tempreceiverid);
            try buf.append(alloc, '=');
        },
        .call_fn_left => |c| {
            const access: []const u8 = if (c.computed) "[" else ".";
            const r = cfg.tempreceiverid;
            if (!c.optional and !c.optional_call) {
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, cfg.callfn);
                try buf.append(alloc, '(');
                try buf.appendSlice(alloc, r);
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, access);
            } else if (c.optional and !c.optional_call) {
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, "==null?");
                try buf.appendSlice(alloc, shortCircuit(c.throws));
                try buf.append(alloc, ':');
                try buf.appendSlice(alloc, cfg.callfn);
                try buf.append(alloc, '(');
                try buf.appendSlice(alloc, r);
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, access);
            } else if (!c.optional and c.optional_call) {
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, cfg.tempcalleeid);
                try buf.appendSlice(alloc, "=[");
                try buf.appendSlice(alloc, r);
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, access);
            } else {
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, "==null?void 0:(");
                try buf.appendSlice(alloc, cfg.tempcalleeid);
                try buf.appendSlice(alloc, "=[");
                try buf.appendSlice(alloc, r);
                try buf.append(alloc, ',');
                try buf.appendSlice(alloc, r);
                try buf.appendSlice(alloc, access);
            }
        },
        .call_fn_right => |c| {
            if (c.optional_call) {
                const cl = cfg.tempcalleeid;
                try buf.appendSlice(alloc, if (c.computed) "]]," else "],");
                try buf.appendSlice(alloc, cl);
                try buf.appendSlice(alloc, "[1]==null?void 0:");
                try buf.appendSlice(alloc, cfg.callfn);
                try buf.append(alloc, '(');
                try buf.appendSlice(alloc, cl);
                try buf.appendSlice(alloc, "[0],");
                try buf.appendSlice(alloc, cl);
                try buf.appendSlice(alloc, "[1],");
            } else {
                try buf.appendSlice(alloc, if (c.computed) "]," else ",");
            }
        },
        .chain_guard => |g| {
            const r = cfg.tempreceiverid;
            try buf.append(alloc, ',');
            try buf.appendSlice(alloc, r);
            try buf.appendSlice(alloc, "==null?");
            try buf.appendSlice(alloc, shortCircuit(g.throws));
            try buf.appendSlice(alloc, ":(");
            try buf.appendSlice(alloc, r);
            try buf.append(alloc, '=');
            try buf.appendSlice(alloc, r);
            try buf.append(alloc, if (g.computed) '[' else '.');
        },
        .literal_call_fn_left => |l| {
            if (l.optional_call) {
                try buf.append(alloc, '(');
                try buf.appendSlice(alloc, cfg.tempcalleeid);
                try buf.append(alloc, '=');
            } else {
                try buf.append(alloc, ' ');
                try buf.appendSlice(alloc, cfg.callfn);
                try buf.append(alloc, '(');
                try buf.appendSlice(alloc, l.receiver.asStr());
                try buf.append(alloc, ',');
            }
        },
        .literal_call_fn_right => |l| {
            const cl = cfg.tempcalleeid;
            try buf.append(alloc, ',');
            try buf.appendSlice(alloc, cl);
            try buf.appendSlice(alloc, "==null?void 0:");
            try buf.appendSlice(alloc, cfg.callfn);
            try buf.append(alloc, '(');
            try buf.appendSlice(alloc, l.receiver.asStr());
            try buf.append(alloc, ',');
            try buf.appendSlice(alloc, cl);
            try buf.append(alloc, ',');
        },
        .assignment_left => |a| {
            try buf.appendSlice(alloc, "((t)=>");
            try buf.appendSlice(alloc, cfg.trysetfn);
            try buf.append(alloc, '(');
            try buf.appendSlice(alloc, a.name);
            try buf.appendSlice(alloc, ",\"");
            try buf.appendSlice(alloc, a.op);
            try buf.appendSlice(alloc, "\",t)||(");
            try buf.appendSlice(alloc, a.name);
            try buf.appendSlice(alloc, a.op);
            try buf.appendSlice(alloc, "t))(");
        },
        .opening_paren => try buf.append(alloc, '('),
        .closing_paren => |c| try buf.appendSlice(alloc, if (c.semi) ");" else ")"),
        .closing_brace => |c| try buf.appendSlice(alloc, if (c.semi) "};" else "}"),
        .semicolon => try buf.append(alloc, ';'),
        .replace => |r| try buf.appendSlice(alloc, r.text),
        .delete => {},
    }
}
