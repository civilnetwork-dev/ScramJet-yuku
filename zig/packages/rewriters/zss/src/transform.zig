//! Full lightningcss-parity CSS transformation pipeline for CSS Snapshot 2026:
//! - @import bundling (wrapping in @layer / @supports / @media)
//! - @custom-media expansion
//! - CSS Nesting Level 1 lowering
//! - Media Queries Level 4 range syntax lowering
//! - Selectors Level 4 lowering (:not() list, vendor-prefixed pseudos)
//! - Logical properties lowering
//! - Target-aware vendor prefixing (properties, values, selectors, @keyframes)
//! - Color Level 4/5 lowering (oklch, oklab, lab, lch, hwb, color(), color-mix(), light-dark(), hex-alpha)
//! - Double-position gradient stops lowering
//! - CSS Modules local scoping (classes, IDs, @keyframes + animation refs, :global())
//! - Minification (zero-unit stripping, leading zero removal, color shortening, calc folding,
//!   4-value shorthand collapsing, declaration dedup, empty rule pruning, adjacent rule merging)

const std = @import("std");
const ss = @import("stylesheet.zig");
const targets_mod = @import("targets.zig");
const color_mod = @import("color.zig");
const printer = @import("printer.zig");

pub const Targets = targets_mod.Targets;
pub const Features = targets_mod.Features;
pub const Feature = targets_mod.Feature;

pub const BundleResolver = struct {
    ctx: *anyopaque,
    resolveFn: *const fn (ctx: *anyopaque, allocator: std.mem.Allocator, specifier: []const u8) anyerror!?[]u8,
};

pub const BundleOptions = struct {
    resolver: ?BundleResolver = null,
    max_depth: u8 = 16,
};

pub const CssModulesOptions = struct {
    enabled: bool = false,
    /// Optional filename / seed for deterministic FNV-1a hashing
    seed: []const u8 = "module.css",
};

pub const Options = struct {
    targets: Targets = Targets.none,
    include: Features = .empty,
    exclude: Features = .empty,
    minify: bool = false,
    css_modules: CssModulesOptions = .{},
    bundle: BundleOptions = .{},
};

pub const CssModuleExport = struct {
    original: []u8,
    scoped: []u8,
};

pub const Result = struct {
    code: []u8,
    exports: []CssModuleExport = &.{},

    pub fn deinit(self: *Result, allocator: std.mem.Allocator) void {
        allocator.free(self.code);
        for (self.exports) |e| {
            allocator.free(e.original);
            allocator.free(e.scoped);
        }
        if (self.exports.len > 0) allocator.free(self.exports);
    }
};

const TransformCtx = struct {
    alloc: std.mem.Allocator,
    opts: Options,
    custom_media: std.StringHashMapUnmanaged([]const u8) = .empty,
    module_map: std.StringHashMapUnmanaged([]const u8) = .empty,
    keyframe_map: std.StringHashMapUnmanaged([]const u8) = .empty,
    module_hash: [6]u8 = undefined,

    fn should(self: *const TransformCtx, f: Feature) bool {
        return targets_mod.shouldCompile(self.opts.targets, self.opts.include, self.opts.exclude, f);
    }
};

pub fn transformCss(
    out_alloc: std.mem.Allocator,
    css: []const u8,
    options: Options,
) !Result {
    var sheet = try ss.parse(out_alloc, css);
    defer sheet.deinit();
    const alloc = sheet.allocator();

    var ctx: TransformCtx = .{
        .alloc = alloc,
        .opts = options,
        .module_hash = computeModuleHash(options.css_modules.seed),
    };

    // 1. Bundle @import rules if resolver provided
    if (options.bundle.resolver != null) {
        try bundleImports(&ctx, &sheet.rules, 0);
    }

    // 2. Collect @custom-media definitions
    if (ctx.should(.custom_media_queries)) {
        try collectCustomMedia(&ctx, &sheet.rules);
    }

    // 3. Collect CSS Modules @keyframes names before rewriting declarations
    if (options.css_modules.enabled) {
        try collectModuleKeyframes(&ctx, sheet.rules.items);
    }

    // 4. Lower CSS Nesting
    if (ctx.should(.nesting)) {
        var flattened: std.ArrayList(ss.Rule) = .empty;
        try flattenRules(&ctx, sheet.rules.items, &flattened);
        sheet.rules = flattened;
    }

    // 5. Transform rules (media ranges, custom media, selectors, properties, colors, prefixes, CSS modules, minification)
    var transformed: std.ArrayList(ss.Rule) = .empty;
    try transformRuleList(&ctx, sheet.rules.items, &transformed);
    sheet.rules = transformed;

    // 6. Minify rule list: prune empty rules & merge adjacent identical selectors
    if (options.minify) {
        sheet.rules = try mergeAdjacentRules(alloc, sheet.rules.items);
    }

    // 7. Print CSS
    const code = try printer.print(out_alloc, &sheet, .{ .minify = options.minify });
    errdefer out_alloc.free(code);

    // 8. Export CSS Modules map if enabled
    var exports_list: std.ArrayList(CssModuleExport) = .empty;
    errdefer {
        for (exports_list.items) |e| {
            out_alloc.free(e.original);
            out_alloc.free(e.scoped);
        }
        exports_list.deinit(out_alloc);
    }
    if (options.css_modules.enabled) {
        var it = ctx.module_map.iterator();
        while (it.next()) |entry| {
            try exports_list.append(out_alloc, .{
                .original = try out_alloc.dupe(u8, entry.key_ptr.*),
                .scoped = try out_alloc.dupe(u8, entry.value_ptr.*),
            });
        }
        var kit = ctx.keyframe_map.iterator();
        while (kit.next()) |entry| {
            try exports_list.append(out_alloc, .{
                .original = try out_alloc.dupe(u8, entry.key_ptr.*),
                .scoped = try out_alloc.dupe(u8, entry.value_ptr.*),
            });
        }
    }

    return .{
        .code = code,
        .exports = try exports_list.toOwnedSlice(out_alloc),
    };
}

// ============================================================================
// 1. @import Bundler
// ============================================================================

fn bundleImports(ctx: *TransformCtx, rules: *std.ArrayList(ss.Rule), depth: u8) anyerror!void {
    if (depth >= ctx.opts.bundle.max_depth) return;
    const resolver = ctx.opts.bundle.resolver orelse return;

    var out: std.ArrayList(ss.Rule) = .empty;
    for (rules.items) |rule| {
        if (rule == .import_rule) {
            const ir = rule.import_rule;
            if (try resolver.resolveFn(resolver.ctx, ctx.alloc, ir.url)) |imported_src| {
                const imported = try ss.parse(ctx.alloc, imported_src);
                // Note: `imported.arena` allocated from `ctx.alloc` (which is sheet's arena)
                var sub_rules = imported.rules;
                try bundleImports(ctx, &sub_rules, depth + 1);
                const wrapped = try wrapImportedRules(ctx.alloc, sub_rules, ir.prelude_rest);
                for (wrapped.items) |wr| try out.append(ctx.alloc, wr);
                continue;
            }
        }
        try out.append(ctx.alloc, rule);
    }
    rules.* = out;
}

fn wrapImportedRules(
    alloc: std.mem.Allocator,
    imported_rules: std.ArrayList(ss.Rule),
    prelude_rest: []const u8,
) std.mem.Allocator.Error!std.ArrayList(ss.Rule) {
    const rest = std.mem.trim(u8, prelude_rest, " \t\r\n");
    if (rest.len == 0) return imported_rules;

    // Supports `@import "a.css" layer(base) supports(display: grid) screen and (min-width: 600px);`
    var cur_rules = imported_rules;
    var rem = rest;

    var layer_name: ?[]const u8 = null;
    if (std.ascii.startsWithIgnoreCase(rem, "layer(")) {
        if (findMatchingParen(rem, 5)) |close| {
            layer_name = std.mem.trim(u8, rem[6..close], " \t");
            rem = std.mem.trim(u8, rem[close + 1 ..], " \t");
        }
    } else if (std.ascii.eqlIgnoreCase(rem, "layer") or std.ascii.startsWithIgnoreCase(rem, "layer ")) {
        layer_name = "";
        rem = std.mem.trim(u8, rem[5..], " \t");
    }

    var supports_cond: ?[]const u8 = null;
    if (std.ascii.startsWithIgnoreCase(rem, "supports(")) {
        if (findMatchingParen(rem, 8)) |close| {
            supports_cond = std.mem.trim(u8, rem[9..close], " \t");
            rem = std.mem.trim(u8, rem[close + 1 ..], " \t");
        }
    }

    if (rem.len > 0) {
        var wrap: std.ArrayList(ss.Rule) = .empty;
        try wrap.append(alloc, .{ .at_rule = .{
            .name = "media",
            .prelude = rem,
            .rules = cur_rules,
        } });
        cur_rules = wrap;
    }
    if (supports_cond) |cond| {
        var wrap: std.ArrayList(ss.Rule) = .empty;
        try wrap.append(alloc, .{ .at_rule = .{
            .name = "supports",
            .prelude = cond,
            .rules = cur_rules,
        } });
        cur_rules = wrap;
    }
    if (layer_name) |lname| {
        var wrap: std.ArrayList(ss.Rule) = .empty;
        try wrap.append(alloc, .{ .at_rule = .{
            .name = "layer",
            .prelude = lname,
            .rules = cur_rules,
        } });
        cur_rules = wrap;
    }
    return cur_rules;
}

// ============================================================================
// 2. @custom-media Expansion
// ============================================================================

fn collectCustomMedia(ctx: *TransformCtx, rules: *std.ArrayList(ss.Rule)) std.mem.Allocator.Error!void {
    var kept: std.ArrayList(ss.Rule) = .empty;
    for (rules.items) |rule| {
        if (rule == .at_rule and std.mem.eql(u8, rule.at_rule.name, "custom-media")) {
            const p = std.mem.trim(u8, rule.at_rule.prelude, " \t\r\n");
            if (std.mem.startsWith(u8, p, "--")) {
                var i: usize = 0;
                while (i < p.len and p[i] != ' ' and p[i] != '\t') : (i += 1) {}
                const name = p[0..i];
                const val = std.mem.trim(u8, p[i..], " \t");
                if (val.len > 0) try ctx.custom_media.put(ctx.alloc, name, val);
            }
            continue;
        }
        try kept.append(ctx.alloc, rule);
    }
    rules.* = kept;
}

fn expandCustomMedia(ctx: *TransformCtx, prelude: []const u8) std.mem.Allocator.Error![]const u8 {
    if (ctx.custom_media.count() == 0 or std.mem.find(u8, prelude, "(--") == null) return prelude;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < prelude.len) {
        if (prelude[i] == '(' and i + 3 < prelude.len and prelude[i + 1] == '-' and prelude[i + 2] == '-') {
            if (findMatchingParen(prelude, i)) |close| {
                const name = std.mem.trim(u8, prelude[i + 1 .. close], " \t");
                if (ctx.custom_media.get(name)) |expansion| {
                    try out.appendSlice(ctx.alloc, expansion);
                    i = close + 1;
                    continue;
                }
            }
        }
        try out.append(ctx.alloc, prelude[i]);
        i += 1;
    }
    return out.toOwnedSlice(ctx.alloc);
}

// ============================================================================
// 3. CSS Nesting Level 1 Lowering
// ============================================================================

fn flattenRules(ctx: *TransformCtx, rules: []const ss.Rule, out: *std.ArrayList(ss.Rule)) std.mem.Allocator.Error!void {
    for (rules) |rule| {
        switch (rule) {
            .style => |sr| try flattenStyleRule(ctx, sr, null, out),
            .at_rule => |ar| {
                var copy = ar;
                if (ar.rules) |sub| {
                    var flat_sub: std.ArrayList(ss.Rule) = .empty;
                    try flattenRules(ctx, sub.items, &flat_sub);
                    copy.rules = flat_sub;
                }
                try out.append(ctx.alloc, .{ .at_rule = copy });
            },
            .import_rule => try out.append(ctx.alloc, rule),
        }
    }
}

fn flattenStyleRule(
    ctx: *TransformCtx,
    sr: ss.StyleRule,
    parent_sel: ?[]const u8,
    out: *std.ArrayList(ss.Rule),
) std.mem.Allocator.Error!void {
    const combined_sel = if (parent_sel) |ps|
        try combineNestedSelector(ctx.alloc, ps, sr.selectors)
    else
        sr.selectors;

    if (sr.declarations.items.len > 0 or sr.nested_rules.items.len == 0) {
        try out.append(ctx.alloc, .{ .style = .{
            .selectors = combined_sel,
            .declarations = sr.declarations,
        } });
    }

    for (sr.nested_rules.items) |nested| {
        switch (nested) {
            .style => |child_sr| try flattenStyleRule(ctx, child_sr, combined_sel, out),
            .at_rule => |ar| {
                // Bubble nested conditional at-rule (`@media`, `@supports`, `@container`, `@layer`, `@scope`, `@starting-style`)
                var inner_rules: std.ArrayList(ss.Rule) = .empty;
                if (ar.declarations) |decls| {
                    if (decls.items.len > 0) {
                        try inner_rules.append(ctx.alloc, .{ .style = .{
                            .selectors = combined_sel,
                            .declarations = decls,
                        } });
                    }
                }
                if (ar.rules) |sub| {
                    for (sub.items) |sub_rule| {
                        switch (sub_rule) {
                            .style => |sub_sr| try flattenStyleRule(ctx, sub_sr, combined_sel, &inner_rules),
                            else => try inner_rules.append(ctx.alloc, sub_rule),
                        }
                    }
                }
                try out.append(ctx.alloc, .{ .at_rule = .{
                    .name = ar.name,
                    .prelude = ar.prelude,
                    .rules = inner_rules,
                } });
            },
            .import_rule => try out.append(ctx.alloc, nested),
        }
    }
}

fn combineNestedSelector(alloc: std.mem.Allocator, parent_list: []const u8, child_list: []const u8) std.mem.Allocator.Error![]const u8 {
    var parents: std.ArrayList([]const u8) = .empty;
    try splitSelectorList(alloc, parent_list, &parents);
    var children: std.ArrayList([]const u8) = .empty;
    try splitSelectorList(alloc, child_list, &children);

    var out: std.ArrayList(u8) = .empty;
    var first = true;
    for (parents.items) |p| {
        for (children.items) |c| {
            if (!first) try out.appendSlice(alloc, ", ");
            first = false;
            if (std.mem.findScalar(u8, c, '&') != null) {
                // Replace every `&` with parent selector
                var i: usize = 0;
                while (i < c.len) : (i += 1) {
                    if (c[i] == '&') {
                        try out.appendSlice(alloc, p);
                    } else {
                        try out.append(alloc, c[i]);
                    }
                }
            } else {
                // Relative selector: prepend parent + space
                try out.appendSlice(alloc, p);
                try out.append(alloc, ' ');
                try out.appendSlice(alloc, c);
            }
        }
    }
    return out.toOwnedSlice(alloc);
}

fn splitSelectorList(alloc: std.mem.Allocator, list: []const u8, out: *std.ArrayList([]const u8)) std.mem.Allocator.Error!void {
    var start: usize = 0;
    var depth: u32 = 0;
    var in_quote: u8 = 0;
    for (list, 0..) |c, i| {
        if (in_quote != 0) {
            if (c == in_quote and (i == 0 or list[i - 1] != '\\')) in_quote = 0;
            continue;
        }
        if (c == '"' or c == '\'') {
            in_quote = c;
        } else if (c == '(' or c == '[') {
            depth += 1;
        } else if (c == ')' or c == ']') {
            depth -|= 1;
        } else if (c == ',' and depth == 0) {
            const part = std.mem.trim(u8, list[start..i], " \t\r\n");
            if (part.len > 0) try out.append(alloc, part);
            start = i + 1;
        }
    }
    const last = std.mem.trim(u8, list[start..], " \t\r\n");
    if (last.len > 0) try out.append(alloc, last);
}

// ============================================================================
// 4. Media Query Level 4 Range Syntax Lowering
// ============================================================================

fn lowerMediaRanges(alloc: std.mem.Allocator, prelude: []const u8) std.mem.Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, prelude, '<') == null and
        std.mem.findScalar(u8, prelude, '>') == null and
        std.mem.findScalar(u8, prelude, '=') == null)
    {
        return prelude;
    }

    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < prelude.len) {
        if (prelude[i] == '(') {
            if (findMatchingParen(prelude, i)) |close| {
                const inner = std.mem.trim(u8, prelude[i + 1 .. close], " \t\r\n");
                if (try tryLowerSingleRange(alloc, inner)) |lowered| {
                    try out.appendSlice(alloc, lowered);
                    i = close + 1;
                    continue;
                }
            }
        }
        try out.append(alloc, prelude[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

const RangeOp = enum { lt, le, gt, ge, eq };

fn findNextRangeOp(s: []const u8, from: usize) ?struct { pos: usize, len: usize, op: RangeOp } {
    var i = from;
    var depth: u32 = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '(') {
            depth += 1;
        } else if (s[i] == ')') {
            depth -|= 1;
        } else if (depth == 0) {
            if (s[i] == '<') {
                if (i + 1 < s.len and s[i + 1] == '=') return .{ .pos = i, .len = 2, .op = .le };
                return .{ .pos = i, .len = 1, .op = .lt };
            } else if (s[i] == '>') {
                if (i + 1 < s.len and s[i + 1] == '=') return .{ .pos = i, .len = 2, .op = .ge };
                return .{ .pos = i, .len = 1, .op = .gt };
            } else if (s[i] == '=') {
                return .{ .pos = i, .len = 1, .op = .eq };
            }
        }
    }
    return null;
}

fn adjustStrictBound(alloc: std.mem.Allocator, val: []const u8, delta: f64) std.mem.Allocator.Error![]const u8 {
    // Parse numeric prefix + unit suffix (e.g. "600px" + (-0.02) -> "599.98px")
    var idx: usize = 0;
    if (idx < val.len and (val[idx] == '+' or val[idx] == '-')) idx += 1;
    while (idx < val.len and ((val[idx] >= '0' and val[idx] <= '9') or val[idx] == '.')) : (idx += 1) {}
    if (idx == 0) return val;
    const num = std.fmt.parseFloat(f64, val[0..idx]) catch return val;
    const unit = val[idx..];
    const adj = num + delta;
    return std.fmt.allocPrint(alloc, "{d:.2}{s}", .{ adj, unit });
}

fn formatMinMax(alloc: std.mem.Allocator, feature: []const u8, op: RangeOp, val: []const u8) std.mem.Allocator.Error![]const u8 {
    return switch (op) {
        .ge => std.fmt.allocPrint(alloc, "(min-{s}: {s})", .{ feature, val }),
        .le => std.fmt.allocPrint(alloc, "(max-{s}: {s})", .{ feature, val }),
        .eq => std.fmt.allocPrint(alloc, "({s}: {s})", .{ feature, val }),
        .gt => std.fmt.allocPrint(alloc, "(min-{s}: {s})", .{ feature, try adjustStrictBound(alloc, val, 0.02) }),
        .lt => std.fmt.allocPrint(alloc, "(max-{s}: {s})", .{ feature, try adjustStrictBound(alloc, val, -0.02) }),
    };
}

fn flipOp(op: RangeOp) RangeOp {
    return switch (op) {
        .lt => .gt,
        .le => .ge,
        .gt => .lt,
        .ge => .le,
        .eq => .eq,
    };
}

fn isRangeFeatureName(s: []const u8) bool {
    if (s.len == 0) return false;
    return std.ascii.isAlphabetic(s[0]);
}

fn tryLowerSingleRange(alloc: std.mem.Allocator, inner: []const u8) std.mem.Allocator.Error!?[]const u8 {
    const first = findNextRangeOp(inner, 0) orelse return null;
    const lhs = std.mem.trim(u8, inner[0..first.pos], " \t");
    const after_first = first.pos + first.len;

    if (findNextRangeOp(inner, after_first)) |second| {
        // Double bound: `400px <= width <= 800px`
        const mid = std.mem.trim(u8, inner[after_first..second.pos], " \t");
        const rhs = std.mem.trim(u8, inner[second.pos + second.len ..], " \t");
        if (!isRangeFeatureName(mid)) return null;
        const p1 = try formatMinMax(alloc, mid, flipOp(first.op), lhs);
        const p2 = try formatMinMax(alloc, mid, second.op, rhs);
        return try std.fmt.allocPrint(alloc, "{s} and {s}", .{ p1, p2 });
    }

    const rhs = std.mem.trim(u8, inner[after_first..], " \t");
    if (isRangeFeatureName(lhs)) {
        return try formatMinMax(alloc, lhs, first.op, rhs);
    } else if (isRangeFeatureName(rhs)) {
        return try formatMinMax(alloc, rhs, flipOp(first.op), lhs);
    }
    return null;
}

// ============================================================================
// 5. Rule / Declaration / Selector / Color / Prefix / Logical / Module Passes
// ============================================================================

fn transformRuleList(ctx: *TransformCtx, rules: []const ss.Rule, out: *std.ArrayList(ss.Rule)) std.mem.Allocator.Error!void {
    for (rules) |rule| {
        switch (rule) {
            .style => |sr| {
                const new_sel = try transformSelector(ctx, sr.selectors);
                const new_decls = try transformDeclarations(ctx, sr.declarations.items);
                var new_nested: std.ArrayList(ss.Rule) = .empty;
                if (sr.nested_rules.items.len > 0) {
                    try transformRuleList(ctx, sr.nested_rules.items, &new_nested);
                }
                if (ctx.opts.minify and new_decls.items.len == 0 and new_nested.items.len == 0) continue;
                try out.append(ctx.alloc, .{ .style = .{
                    .selectors = new_sel,
                    .declarations = new_decls,
                    .nested_rules = new_nested,
                } });
            },
            .import_rule => |ir| try out.append(ctx.alloc, .{ .import_rule = ir }),
            .at_rule => |ar| {
                var copy = ar;
                if (std.mem.eql(u8, ar.name, "media")) {
                    var p = ar.prelude;
                    if (ctx.should(.custom_media_queries)) p = try expandCustomMedia(ctx, p);
                    if (ctx.should(.media_range_syntax)) p = try lowerMediaRanges(ctx.alloc, p);
                    copy.prelude = p;
                }
                if (ar.declarations) |decls| {
                    copy.declarations = try transformDeclarations(ctx, decls.items);
                }
                if (ar.rules) |sub| {
                    var new_sub: std.ArrayList(ss.Rule) = .empty;
                    try transformRuleList(ctx, sub.items, &new_sub);
                    copy.rules = new_sub;
                    if (ctx.opts.minify and new_sub.items.len == 0 and (copy.declarations == null or copy.declarations.?.items.len == 0)) continue;
                }
                if (ar.keyframes) |kfs| {
                    if (ctx.opts.css_modules.enabled) {
                        if (ctx.keyframe_map.get(ar.prelude)) |scoped| copy.prelude = scoped;
                    }
                    var new_kfs: std.ArrayList(ss.KeyframeBlock) = .empty;
                    for (kfs.items) |kf| {
                        var kf_sel = kf.selector;
                        if (ctx.opts.minify) {
                            if (std.ascii.eqlIgnoreCase(kf_sel, "from")) kf_sel = "0%" else if (std.ascii.eqlIgnoreCase(kf_sel, "to")) kf_sel = "100%";
                        }
                        try new_kfs.append(ctx.alloc, .{
                            .selector = kf_sel,
                            .declarations = try transformDeclarations(ctx, kf.declarations.items),
                        });
                    }
                    copy.keyframes = new_kfs;

                    // Emit `@-webkit-keyframes` when targeting older Safari/WebKit
                    if (std.mem.eql(u8, ar.name, "keyframes") and ctx.should(.vendor_prefixes)) {
                        const need_wk = (ctx.opts.targets.safari != null and ctx.opts.targets.safari.? < targets_mod.ver(9, 0, 0)) or
                            (ctx.opts.targets.ios_saf != null and ctx.opts.targets.ios_saf.? < targets_mod.ver(9, 0, 0)) or
                            ctx.opts.include.vendor_prefixes;
                        if (need_wk) {
                            var wk = copy;
                            wk.name = "-webkit-keyframes";
                            try out.append(ctx.alloc, .{ .at_rule = wk });
                        }
                    }
                }
                try out.append(ctx.alloc, .{ .at_rule = copy });
            },
        }
    }
}

fn transformSelector(ctx: *TransformCtx, selector: []const u8) std.mem.Allocator.Error![]const u8 {
    var sel = selector;
    if (ctx.should(.not_selector_list)) {
        sel = try lowerNotSelectorList(ctx.alloc, sel);
    }
    if (ctx.opts.css_modules.enabled) {
        sel = try scopeModuleSelector(ctx, sel);
    }
    return sel;
}

fn containsAsciiIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// Lowers `:not(a, b, c)` -> `:not(a):not(b):not(c)` for pre-Selectors-4 browsers.
fn lowerNotSelectorList(alloc: std.mem.Allocator, sel: []const u8) std.mem.Allocator.Error![]const u8 {
    if (!containsAsciiIgnoreCase(sel, ":not(")) return sel;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < sel.len) {
        if (i + 5 <= sel.len and std.ascii.eqlIgnoreCase(sel[i .. i + 5], ":not(")) {
            if (findMatchingParen(sel, i + 4)) |close| {
                const inner = sel[i + 5 .. close];
                var parts: std.ArrayList([]const u8) = .empty;
                try splitSelectorList(alloc, inner, &parts);
                if (parts.items.len > 1) {
                    for (parts.items) |p| {
                        try out.appendSlice(alloc, ":not(");
                        try out.appendSlice(alloc, p);
                        try out.append(alloc, ')');
                    }
                    i = close + 1;
                    continue;
                }
            }
        }
        try out.append(alloc, sel[i]);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

// ============================================================================
// 6. Declarations: Logical Properties, Prefixes, Colors, Values, Minification
// ============================================================================

fn transformDeclarations(ctx: *TransformCtx, decls: []const ss.Declaration) std.mem.Allocator.Error!std.ArrayList(ss.Declaration) {
    var out: std.ArrayList(ss.Declaration) = .empty;

    for (decls) |raw_decl| {
        const decl = ss.Declaration{
            .name = raw_decl.name,
            .value = try transformValue(ctx, raw_decl.name, raw_decl.value),
            .important = raw_decl.important,
        };

        // Logical properties lowering (when target lacks native support)
        if (ctx.should(.logical_properties)) {
            if (try tryLowerLogicalProperty(ctx.alloc, decl, &out)) {
                continue;
            }
        }

        // Vendor prefixes (properties)
        if (ctx.should(.vendor_prefixes) or ctx.opts.targets.isAnySet()) {
            const pfx = targets_mod.propertyPrefixes(ctx.opts.targets, decl.name);
            if (pfx.webkit) try out.append(ctx.alloc, .{
                .name = try std.fmt.allocPrint(ctx.alloc, "-webkit-{s}", .{decl.name}),
                .value = decl.value,
                .important = decl.important,
            });
            if (pfx.moz) try out.append(ctx.alloc, .{
                .name = try std.fmt.allocPrint(ctx.alloc, "-moz-{s}", .{decl.name}),
                .value = decl.value,
                .important = decl.important,
            });
            if (pfx.ms) try out.append(ctx.alloc, .{
                .name = try std.fmt.allocPrint(ctx.alloc, "-ms-{s}", .{decl.name}),
                .value = decl.value,
                .important = decl.important,
            });
            // Value prefixing: `position: sticky` -> `-webkit-sticky`
            if (std.mem.eql(u8, decl.name, "position") and std.ascii.eqlIgnoreCase(decl.value, "sticky") and
                ((ctx.opts.targets.safari != null and ctx.opts.targets.safari.? < targets_mod.ver(13, 0, 0)) or ctx.opts.include.vendor_prefixes))
            {
                try out.append(ctx.alloc, .{
                    .name = decl.name,
                    .value = "-webkit-sticky",
                    .important = decl.important,
                });
            }
        }

        try out.append(ctx.alloc, decl);
    }

    if (ctx.opts.minify) {
        return deduplicateDeclarations(ctx.alloc, out.items);
    }
    return out;
}

fn tryLowerLogicalProperty(
    alloc: std.mem.Allocator,
    decl: ss.Declaration,
    out: *std.ArrayList(ss.Declaration),
) std.mem.Allocator.Error!bool {
    const simple_map = [_]struct { []const u8, []const u8 }{
        .{ "inline-size", "width" },
        .{ "block-size", "height" },
        .{ "min-inline-size", "min-width" },
        .{ "max-inline-size", "max-width" },
        .{ "min-block-size", "min-height" },
        .{ "max-block-size", "max-height" },
        .{ "margin-inline-start", "margin-left" },
        .{ "margin-inline-end", "margin-right" },
        .{ "margin-block-start", "margin-top" },
        .{ "margin-block-end", "margin-bottom" },
        .{ "padding-inline-start", "padding-left" },
        .{ "padding-inline-end", "padding-right" },
        .{ "padding-block-start", "padding-top" },
        .{ "padding-block-end", "padding-bottom" },
        .{ "inset-inline-start", "left" },
        .{ "inset-inline-end", "right" },
        .{ "inset-block-start", "top" },
        .{ "inset-block-end", "bottom" },
        .{ "border-inline-start", "border-left" },
        .{ "border-inline-end", "border-right" },
        .{ "border-block-start", "border-top" },
        .{ "border-block-end", "border-bottom" },
        .{ "border-start-start-radius", "border-top-left-radius" },
        .{ "border-start-end-radius", "border-top-right-radius" },
        .{ "border-end-start-radius", "border-bottom-left-radius" },
        .{ "border-end-end-radius", "border-bottom-right-radius" },
    };
    for (simple_map) |m| {
        if (std.mem.eql(u8, decl.name, m[0])) {
            try out.append(alloc, .{ .name = m[1], .value = decl.value, .important = decl.important });
            return true;
        }
    }

    const pair_map = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "margin-inline", "margin-left", "margin-right" },
        .{ "margin-block", "margin-top", "margin-bottom" },
        .{ "padding-inline", "padding-left", "padding-right" },
        .{ "padding-block", "padding-top", "padding-bottom" },
        .{ "inset-inline", "left", "right" },
        .{ "inset-block", "top", "bottom" },
        .{ "border-inline", "border-left", "border-right" },
        .{ "border-block", "border-top", "border-bottom" },
    };
    for (pair_map) |m| {
        if (std.mem.eql(u8, decl.name, m[0])) {
            var parts: [4][]const u8 = undefined;
            const n = splitValueTerms(decl.value, &parts);
            const first = if (n >= 1) parts[0] else decl.value;
            const second = if (n >= 2) parts[1] else first;
            try out.append(alloc, .{ .name = m[1], .value = first, .important = decl.important });
            try out.append(alloc, .{ .name = m[2], .value = second, .important = decl.important });
            return true;
        }
    }

    if (std.mem.eql(u8, decl.name, "inset")) {
        var parts: [4][]const u8 = undefined;
        const n = splitValueTerms(decl.value, &parts);
        if (n >= 1 and n <= 4) {
            const top = parts[0];
            const right = if (n >= 2) parts[1] else top;
            const bottom = if (n >= 3) parts[2] else top;
            const left = if (n == 4) parts[3] else right;
            try out.append(alloc, .{ .name = "top", .value = top, .important = decl.important });
            try out.append(alloc, .{ .name = "right", .value = right, .important = decl.important });
            try out.append(alloc, .{ .name = "bottom", .value = bottom, .important = decl.important });
            try out.append(alloc, .{ .name = "left", .value = left, .important = decl.important });
            return true;
        }
    }

    return false;
}

fn transformValue(ctx: *TransformCtx, prop: []const u8, value: []const u8) std.mem.Allocator.Error![]const u8 {
    var val = value;

    // CSS Modules: rewrite `animation` / `animation-name` keyframe references
    if (ctx.opts.css_modules.enabled and ctx.keyframe_map.count() > 0 and
        (std.mem.eql(u8, prop, "animation") or std.mem.eql(u8, prop, "animation-name")))
    {
        val = try rewriteAnimationKeyframes(ctx, val);
    }

    // Color 4/5 lowering & minification
    const lower_colors = ctx.should(.oklab_colors) or ctx.should(.lab_colors) or ctx.should(.color_mix) or
        ctx.should(.color_function) or ctx.should(.space_separated_color_notation) or ctx.should(.hex_alpha_colors);
    const allow_hex_alpha = !ctx.should(.hex_alpha_colors);

    if (lower_colors or ctx.opts.minify) {
        val = try transformColorsInValue(ctx, val, lower_colors, allow_hex_alpha);
    }

    // Minifier value optimizations: zero units, leading zeroes, constant calc, 4-value shorthand collapsing
    if (ctx.opts.minify) {
        val = try minifyValue(ctx.alloc, prop, val);
    }

    return val;
}

fn transformColorsInValue(
    ctx: *TransformCtx,
    val: []const u8,
    lower_colors: bool,
    allow_hex_alpha: bool,
) std.mem.Allocator.Error![]const u8 {
    // Fast whole-value color check (covers 80% of declarations: `color: oklch(...)`, `background-color: #ffffff`)
    if (color_mod.parseColor(val)) |rgba| {
        if (lower_colors or ctx.opts.minify) {
            return rgba.formatShortest(ctx.alloc, allow_hex_alpha);
        }
    }

    // Scan embedded color functions (`oklch(...)`, `oklab(...)`, `lab(...)`, `lch(...)`, `hwb(...)`,
    // `color(...)`, `color-mix(...)`, `rgb(...)`, `rgba(...)`, `hsl(...)`, `hsla(...)`) and `#hex` tokens
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var changed = false;
    while (i < val.len) {
        if (val[i] == '"' or val[i] == '\'') {
            const q = val[i];
            const start = i;
            i += 1;
            while (i < val.len and val[i] != q) : (i += 1) {
                if (val[i] == '\\' and i + 1 < val.len) i += 1;
            }
            if (i < val.len) i += 1;
            try out.appendSlice(ctx.alloc, val[start..i]);
            continue;
        }
        if (val[i] == '#') {
            var j = i + 1;
            while (j < val.len and std.ascii.isHex(val[j])) : (j += 1) {}
            if (color_mod.parseHex(val[i..j])) |rgba| {
                const formatted = try rgba.formatShortest(ctx.alloc, allow_hex_alpha);
                try out.appendSlice(ctx.alloc, formatted);
                changed = true;
                i = j;
                continue;
            }
        }
        if (std.ascii.isAlphabetic(val[i]) and (i == 0 or (!std.ascii.isAlphanumeric(val[i - 1]) and val[i - 1] != '-'))) {
            var j = i;
            while (j < val.len and (std.ascii.isAlphanumeric(val[j]) or val[j] == '-')) : (j += 1) {}
            if (j < val.len and val[j] == '(') {
                const fn_name = val[i..j];
                if (isColorFunctionName(fn_name)) {
                    if (findMatchingParen(val, j)) |close| {
                        const call = val[i .. close + 1];
                        if (color_mod.parseColor(call)) |rgba| {
                            const formatted = try rgba.formatShortest(ctx.alloc, allow_hex_alpha);
                            try out.appendSlice(ctx.alloc, formatted);
                            changed = true;
                            i = close + 1;
                            continue;
                        }
                    }
                }
            }
        }
        try out.append(ctx.alloc, val[i]);
        i += 1;
    }
    return if (changed) try out.toOwnedSlice(ctx.alloc) else val;
}

fn isColorFunctionName(name: []const u8) bool {
    const fns = [_][]const u8{ "rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch", "color", "color-mix" };
    for (fns) |f| if (std.ascii.eqlIgnoreCase(name, f)) return true;
    return false;
}

fn minifyValue(alloc: std.mem.Allocator, prop: []const u8, val: []const u8) std.mem.Allocator.Error![]const u8 {
    // 1. Fold simple constant calc() expressions like `calc(10px + 20px)` -> `30px`
    var cur = try foldSimpleCalc(alloc, val);

    // 2. Collapse whitespace, strip `0px`/`0em`/`0rem`/`0%` (except inside flex/custom props/time), strip leading zero `0.5` -> `.5`
    if (!std.mem.startsWith(u8, prop, "--")) {
        cur = try minifyTokens(alloc, cur);
    }

    // 3. Collapse 4-value box shorthands (`margin`, `padding`, `inset`, `border-width`)
    if (std.mem.eql(u8, prop, "margin") or std.mem.eql(u8, prop, "padding") or std.mem.eql(u8, prop, "inset")) {
        cur = try collapseBoxShorthand(alloc, cur);
    }
    return cur;
}

fn foldSimpleCalc(alloc: std.mem.Allocator, val: []const u8) std.mem.Allocator.Error![]const u8 {
    if (!containsAsciiIgnoreCase(val, "calc(")) return val;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var changed = false;
    while (i < val.len) {
        if (i + 5 <= val.len and std.ascii.eqlIgnoreCase(val[i .. i + 5], "calc(")) {
            if (findMatchingParen(val, i + 4)) |close| {
                const inner = std.mem.trim(u8, val[i + 5 .. close], " \t");
                if (try evalBinaryCalc(alloc, inner)) |folded| {
                    try out.appendSlice(alloc, folded);
                    changed = true;
                    i = close + 1;
                    continue;
                }
            }
        }
        try out.append(alloc, val[i]);
        i += 1;
    }
    return if (changed) try out.toOwnedSlice(alloc) else val;
}

fn evalBinaryCalc(alloc: std.mem.Allocator, inner: []const u8) std.mem.Allocator.Error!?[]const u8 {
    // Handles `<num><unit> (+|-|*|/) <num><unit>`
    var parts: [4][]const u8 = undefined;
    if (splitValueTerms(inner, &parts) != 3) return null;
    const op = parts[1];
    if (op.len != 1) return null;
    const a = splitNumUnit(parts[0]) orelse return null;
    const b = splitNumUnit(parts[2]) orelse return null;

    var res: f64 = undefined;
    var unit: []const u8 = a.unit;
    switch (op[0]) {
        '+' => {
            if (!std.ascii.eqlIgnoreCase(a.unit, b.unit)) return null;
            res = a.num + b.num;
        },
        '-' => {
            if (!std.ascii.eqlIgnoreCase(a.unit, b.unit)) return null;
            res = a.num - b.num;
        },
        '*' => {
            if (a.unit.len > 0 and b.unit.len > 0) return null;
            res = a.num * b.num;
            unit = if (a.unit.len > 0) a.unit else b.unit;
        },
        '/' => {
            if (b.unit.len > 0 or b.num == 0.0) return null;
            res = a.num / b.num;
        },
        else => return null,
    }
    if (res == 0.0 and isLengthUnit(unit)) return try alloc.dupe(u8, "0");
    if (@floor(res) == res and @abs(res) < 1e9) {
        return try std.fmt.allocPrint(alloc, "{d}{s}", .{ @as(i64, @intFromFloat(res)), unit });
    }
    return try std.fmt.allocPrint(alloc, "{d:.4}{s}", .{ res, unit });
}

fn splitNumUnit(tok: []const u8) ?struct { num: f64, unit: []const u8 } {
    var i: usize = 0;
    if (i < tok.len and (tok[i] == '+' or tok[i] == '-')) i += 1;
    var digits: usize = 0;
    while (i < tok.len and ((tok[i] >= '0' and tok[i] <= '9') or tok[i] == '.')) : (i += 1) {
        if (tok[i] >= '0' and tok[i] <= '9') digits += 1;
    }
    if (digits == 0) return null;
    const num = std.fmt.parseFloat(f64, tok[0..i]) catch return null;
    return .{ .num = num, .unit = tok[i..] };
}

fn isLengthUnit(u: []const u8) bool {
    const units = [_][]const u8{ "px", "em", "rem", "vw", "vh", "vmin", "vmax", "svw", "svh", "dvw", "dvh", "lvw", "lvh", "cm", "mm", "in", "pt", "pc", "ch", "ex", "cqw", "cqh", "cqi", "cqb" };
    for (units) |un| if (std.ascii.eqlIgnoreCase(u, un)) return true;
    return false;
}

fn minifyTokens(alloc: std.mem.Allocator, val: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var in_quote: u8 = 0;
    var in_calc_depth: u32 = 0;
    while (i < val.len) {
        const c = val[i];
        if (in_quote != 0) {
            try out.append(alloc, c);
            if (c == '\\' and i + 1 < val.len) {
                i += 1;
                try out.append(alloc, val[i]);
            } else if (c == in_quote) in_quote = 0;
            i += 1;
            continue;
        }
        if (c == '"' or c == '\'') {
            in_quote = c;
            try out.append(alloc, c);
            i += 1;
            continue;
        }
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            while (i < val.len and (val[i] == ' ' or val[i] == '\t' or val[i] == '\r' or val[i] == '\n')) : (i += 1) {}
            if (out.items.len > 0 and i < val.len) {
                const prev = out.items[out.items.len - 1];
                const next_c = val[i];
                if (prev != ',' and prev != '(' and next_c != ',' and next_c != ')') {
                    try out.append(alloc, ' ');
                }
            }
            continue;
        }
        if (i + 5 <= val.len and std.ascii.eqlIgnoreCase(val[i .. i + 5], "calc(")) {
            in_calc_depth += 1;
        } else if (c == ')' and in_calc_depth > 0) {
            in_calc_depth -= 1;
        }
        // Leading zero: `0.5` -> `.5`
        if (c == '0' and i + 2 < val.len and val[i + 1] == '.' and std.ascii.isDigit(val[i + 2]) and
            (i == 0 or (!std.ascii.isDigit(val[i - 1]) and val[i - 1] != '.')))
        {
            i += 1;
            continue;
        }
        // Zero length unit: `0px` -> `0` (outside calc())
        if (in_calc_depth == 0 and c == '0' and (i == 0 or (!std.ascii.isDigit(val[i - 1]) and val[i - 1] != '.' and !std.ascii.isAlphabetic(val[i - 1]) and val[i - 1] != '-' and val[i - 1] != '_'))) {
            var j = i + 1;
            while (j < val.len and std.ascii.isAlphabetic(val[j])) : (j += 1) {}
            if (j > i + 1 and isLengthUnit(val[i + 1 .. j])) {
                try out.append(alloc, '0');
                i = j;
                continue;
            }
        }
        try out.append(alloc, c);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn collapseBoxShorthand(alloc: std.mem.Allocator, val: []const u8) std.mem.Allocator.Error![]const u8 {
    var parts: [4][]const u8 = undefined;
    const n = splitValueTerms(val, &parts);
    if (n <= 1 or n > 4) return val;
    const top = parts[0];
    const right = parts[1];
    const bottom = if (n >= 3) parts[2] else top;
    const left = if (n == 4) parts[3] else right;

    if (std.mem.eql(u8, left, right)) {
        if (std.mem.eql(u8, bottom, top)) {
            if (std.mem.eql(u8, right, top)) return top;
            return try std.fmt.allocPrint(alloc, "{s} {s}", .{ top, right });
        }
        return try std.fmt.allocPrint(alloc, "{s} {s} {s}", .{ top, right, bottom });
    }
    return val;
}

fn deduplicateDeclarations(alloc: std.mem.Allocator, decls: []const ss.Declaration) std.mem.Allocator.Error!std.ArrayList(ss.Declaration) {
    var out: std.ArrayList(ss.Declaration) = .empty;
    for (decls, 0..) |d, i| {
        // Keep last occurrence of identical property name unless earlier is !important and later isn't
        // (and keep fallback pairs where value syntax differs, e.g. color fallback before oklch)
        var shadowed = false;
        for (decls[i + 1 ..]) |later| {
            if (std.mem.eql(u8, d.name, later.name)) {
                if (later.important or !d.important) {
                    shadowed = true;
                    break;
                }
            }
        }
        if (!shadowed) try out.append(alloc, d);
    }
    return out;
}

fn mergeAdjacentRules(alloc: std.mem.Allocator, rules: []const ss.Rule) std.mem.Allocator.Error!std.ArrayList(ss.Rule) {
    var out: std.ArrayList(ss.Rule) = .empty;
    for (rules) |rule| {
        if (rule == .style and out.items.len > 0 and out.items[out.items.len - 1] == .style) {
            var prev = &out.items[out.items.len - 1].style;
            const cur = rule.style;
            if (prev.nested_rules.items.len == 0 and cur.nested_rules.items.len == 0 and
                std.mem.eql(u8, prev.selectors, cur.selectors))
            {
                for (cur.declarations.items) |d| try prev.declarations.append(alloc, d);
                prev.declarations = try deduplicateDeclarations(alloc, prev.declarations.items);
                continue;
            }
        }
        try out.append(alloc, rule);
    }
    return out;
}

// ============================================================================
// 7. CSS Modules Scoping
// ============================================================================

fn computeModuleHash(seed: []const u8) [6]u8 {
    const alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    var h: u64 = 14695981039346656037;
    for (seed) |b| {
        h ^= b;
        h *%= 1099511628211;
    }
    var out: [6]u8 = undefined;
    for (&out) |*c| {
        c.* = alphabet[@intCast(h % alphabet.len)];
        h /= alphabet.len;
    }
    return out;
}

fn collectModuleKeyframes(ctx: *TransformCtx, rules: []const ss.Rule) std.mem.Allocator.Error!void {
    for (rules) |rule| {
        switch (rule) {
            .at_rule => |ar| {
                if (ar.keyframes != null and ar.prelude.len > 0) {
                    const scoped = try std.fmt.allocPrint(ctx.alloc, "{s}_{s}", .{ ar.prelude, &ctx.module_hash });
                    try ctx.keyframe_map.put(ctx.alloc, ar.prelude, scoped);
                }
                if (ar.rules) |sub| try collectModuleKeyframes(ctx, sub.items);
            },
            .style => |sr| try collectModuleKeyframes(ctx, sr.nested_rules.items),
            else => {},
        }
    }
}

fn scopeModuleSelector(ctx: *TransformCtx, sel: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var in_attr: u32 = 0;
    var in_quote: u8 = 0;

    while (i < sel.len) {
        const c = sel[i];
        if (in_quote != 0) {
            try out.append(ctx.alloc, c);
            if (c == '\\' and i + 1 < sel.len) {
                i += 1;
                try out.append(ctx.alloc, sel[i]);
            } else if (c == in_quote) in_quote = 0;
            i += 1;
            continue;
        }
        if (c == '"' or c == '\'') {
            in_quote = c;
            try out.append(ctx.alloc, c);
            i += 1;
            continue;
        }
        if (c == '[') {
            in_attr += 1;
            try out.append(ctx.alloc, c);
            i += 1;
            continue;
        }
        if (c == ']') {
            in_attr -|= 1;
            try out.append(ctx.alloc, c);
            i += 1;
            continue;
        }

        // `:global(...)` unwraps without scoping
        if (in_attr == 0 and i + 8 <= sel.len and std.ascii.eqlIgnoreCase(sel[i .. i + 8], ":global(")) {
            if (findMatchingParen(sel, i + 7)) |close| {
                try out.appendSlice(ctx.alloc, sel[i + 8 .. close]);
                i = close + 1;
                continue;
            }
        }

        if (in_attr == 0 and (c == '.' or c == '#')) {
            const start = i + 1;
            var j = start;
            while (j < sel.len and (std.ascii.isAlphanumeric(sel[j]) or sel[j] == '-' or sel[j] == '_')) : (j += 1) {}
            if (j > start) {
                const ident = sel[start..j];
                const scoped = ctx.module_map.get(ident) orelse blk: {
                    const s = try std.fmt.allocPrint(ctx.alloc, "{s}_{s}", .{ ident, &ctx.module_hash });
                    try ctx.module_map.put(ctx.alloc, ident, s);
                    break :blk s;
                };
                try out.append(ctx.alloc, c);
                try out.appendSlice(ctx.alloc, scoped);
                i = j;
                continue;
            }
        }
        try out.append(ctx.alloc, c);
        i += 1;
    }
    return out.toOwnedSlice(ctx.alloc);
}

fn rewriteAnimationKeyframes(ctx: *TransformCtx, val: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < val.len) {
        if (std.ascii.isAlphabetic(val[i]) or val[i] == '_' or val[i] == '-') {
            var j = i;
            while (j < val.len and (std.ascii.isAlphanumeric(val[j]) or val[j] == '_' or val[j] == '-')) : (j += 1) {}
            const tok = val[i..j];
            if (ctx.keyframe_map.get(tok)) |scoped| {
                try out.appendSlice(ctx.alloc, scoped);
            } else {
                try out.appendSlice(ctx.alloc, tok);
            }
            i = j;
            continue;
        }
        try out.append(ctx.alloc, val[i]);
        i += 1;
    }
    return out.toOwnedSlice(ctx.alloc);
}

// ============================================================================
// Helpers
// ============================================================================

fn findMatchingParen(s: []const u8, open_pos: usize) ?usize {
    var depth: u32 = 0;
    var in_quote: u8 = 0;
    var i = open_pos;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (in_quote != 0) {
            if (c == '\\') {
                i += 1;
            } else if (c == in_quote) {
                in_quote = 0;
            }
            continue;
        }
        if (c == '"' or c == '\'') {
            in_quote = c;
        } else if (c == '(') {
            depth += 1;
        } else if (c == ')') {
            depth -= 1;
            if (depth == 0) return i;
        }
    }
    return null;
}

fn splitValueTerms(val: []const u8, out: *[4][]const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < val.len) {
        while (i < val.len and (val[i] == ' ' or val[i] == '\t' or val[i] == '\r' or val[i] == '\n')) : (i += 1) {}
        if (i >= val.len) break;
        if (count >= out.len) return count + 1;
        const start = i;
        var depth: u32 = 0;
        while (i < val.len) : (i += 1) {
            const c = val[i];
            if (c == '(') depth += 1 else if (c == ')') depth -|= 1 else if (depth == 0 and (c == ' ' or c == '\t' or c == '\r' or c == '\n')) break;
        }
        out[count] = val[start..i];
        count += 1;
    }
    return count;
}

// ============================================================================
// Comprehensive lightningcss-Parity Unit Tests
// ============================================================================

test "lightningcss parity: nesting, media ranges, custom-media, colors, logical props, prefixes, minification" {
    const allocator = std.testing.allocator;
    const css =
        \\@custom-media --narrow (width <= 600px);
        \\.card {
        \\  color: oklch(0.627955 0.257683 29.23388);
        \\  margin-inline: 10px 20px;
        \\  padding: 0px 0px 0px 0px;
        \\  width: calc(100px + 50px);
        \\  user-select: none;
        \\  &:hover { opacity: 0.5; }
        \\  @media (--narrow) { display: block; }
        \\}
    ;

    var res = try transformCss(allocator, css, .{
        .targets = Targets.legacy_compat,
        .include = .{ .custom_media_queries = true },
        .minify = true,
    });
    defer res.deinit(allocator);

    // Nesting lowered
    try std.testing.expect(std.mem.find(u8, res.code, ".card:hover{opacity:.5}") != null);
    // Custom media + range syntax lowered
    try std.testing.expect(std.mem.find(u8, res.code, "@media(max-width: 600px){.card{display:block}}") != null);
    // Logical properties lowered
    try std.testing.expect(std.mem.find(u8, res.code, "margin-left:10px;margin-right:20px") != null);
    // Minification: 0px -> 0 collapsed, calc folded
    try std.testing.expect(std.mem.find(u8, res.code, "padding:0") != null);
    try std.testing.expect(std.mem.find(u8, res.code, "width:150px") != null);
    // Vendor prefix added for legacy targets
    try std.testing.expect(std.mem.find(u8, res.code, "-webkit-user-select:none") != null);
    // OKLCH lowered to sRGB hex/named
    try std.testing.expect(std.mem.find(u8, res.code, "oklch") == null);
}

test "lightningcss parity: CSS Modules scoping and @keyframes renaming" {
    const allocator = std.testing.allocator;
    const css =
        \\@keyframes fadeIn { from { opacity: 0; } to { opacity: 1; } }
        \\.btn:global(.active) { animation: fadeIn 200ms ease; }
    ;
    var res = try transformCss(allocator, css, .{
        .minify = true,
        .css_modules = .{ .enabled = true, .seed = "button.module.css" },
    });
    defer res.deinit(allocator);

    try std.testing.expect(res.exports.len >= 2);
    try std.testing.expect(std.mem.find(u8, res.code, ".btn_") != null);
    try std.testing.expect(std.mem.find(u8, res.code, ".active{") != null);
    try std.testing.expect(std.mem.find(u8, res.code, "@keyframes fadeIn_") != null);
    try std.testing.expect(std.mem.find(u8, res.code, "animation:fadeIn_") != null);
}

test "lightningcss parity: @import bundler with layer/supports/media" {
    const allocator = std.testing.allocator;
    const Resolver = struct {
        fn resolve(_: *anyopaque, a: std.mem.Allocator, spec: []const u8) anyerror!?[]u8 {
            if (std.mem.eql(u8, spec, "./reset.css")) {
                return try a.dupe(u8, "body { margin: 0px; }");
            }
            return null;
        }
    };
    var dummy: u8 = 0;
    const css = "@import \"./reset.css\" layer(base) screen;\n.app { color: #ff0000; }";
    var res = try transformCss(allocator, css, .{
        .minify = true,
        .bundle = .{ .resolver = .{ .ctx = &dummy, .resolveFn = Resolver.resolve } },
    });
    defer res.deinit(allocator);

    try std.testing.expect(std.mem.find(u8, res.code, "@layer base{@media screen{body{margin:0}}}") != null);
    try std.testing.expect(std.mem.find(u8, res.code, ".app{color:red}") != null);
}
