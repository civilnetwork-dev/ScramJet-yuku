//! CSS Printer / Serializer (pretty & minified modes, lightningcss parity).

const std = @import("std");
const ss = @import("stylesheet.zig");
const Rule = ss.Rule;
const StyleRule = ss.StyleRule;
const Declaration = ss.Declaration;
const AtRuleNode = ss.AtRuleNode;
const ImportRule = ss.ImportRule;

pub const PrintOptions = struct {
    minify: bool = false,
};

pub fn print(
    allocator: std.mem.Allocator,
    sheet: *const ss.Stylesheet,
    options: PrintOptions,
) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try printRules(allocator, &out, sheet.rules.items, options, 0);
    return out.toOwnedSlice(allocator);
}

pub fn printDeclarations(
    allocator: std.mem.Allocator,
    decls: []const Declaration,
    options: PrintOptions,
) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (decls, 0..) |d, i| {
        if (i > 0) {
            try out.append(allocator, ';');
            if (!options.minify) try out.append(allocator, ' ');
        }
        try out.appendSlice(allocator, d.name);
        try out.appendSlice(allocator, if (options.minify) ":" else ": ");
        try out.appendSlice(allocator, d.value);
        if (d.important) {
            try out.appendSlice(allocator, if (options.minify) "!important" else " !important");
        }
    }
    return out.toOwnedSlice(allocator);
}

fn writeIndent(allocator: std.mem.Allocator, out: *std.ArrayList(u8), depth: usize) std.mem.Allocator.Error!void {
    for (0..depth) |_| try out.appendSlice(allocator, "  ");
}

fn writeMinifiedSelector(allocator: std.mem.Allocator, out: *std.ArrayList(u8), sel: []const u8) std.mem.Allocator.Error!void {
    var i: usize = 0;
    var prev_space = false;
    var in_quote: u8 = 0;
    while (i < sel.len) : (i += 1) {
        const c = sel[i];
        if (in_quote != 0) {
            try out.append(allocator, c);
            if (c == '\\' and i + 1 < sel.len) {
                i += 1;
                try out.append(allocator, sel[i]);
            } else if (c == in_quote) {
                in_quote = 0;
            }
            continue;
        }
        if (c == '"' or c == '\'') {
            if (prev_space and out.items.len > 0) try out.append(allocator, ' ');
            prev_space = false;
            in_quote = c;
            try out.append(allocator, c);
            continue;
        }
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
            prev_space = true;
            continue;
        }
        if (c == ',' or c == '>' or c == '+' or c == '~') {
            prev_space = false;
            try out.append(allocator, c);
            while (i + 1 < sel.len and (sel[i + 1] == ' ' or sel[i + 1] == '\t' or sel[i + 1] == '\r' or sel[i + 1] == '\n')) : (i += 1) {}
            continue;
        }
        if (prev_space and out.items.len > 0) {
            const last = out.items[out.items.len - 1];
            if (last != '(' and last != '[' and last != ',' and last != '>' and last != '+' and last != '~') {
                try out.append(allocator, ' ');
            }
        }
        prev_space = false;
        try out.append(allocator, c);
    }
}

fn printRules(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    rules: []const Rule,
    options: PrintOptions,
    depth: usize,
) std.mem.Allocator.Error!void {
    for (rules, 0..) |rule, idx| {
        if (!options.minify and idx > 0) try out.append(allocator, '\n');
        switch (rule) {
            .style => |sr| try printStyleRule(allocator, out, sr, options, depth),
            .import_rule => |ir| try printImportRule(allocator, out, ir, options, depth),
            .at_rule => |ar| try printAtRule(allocator, out, ar, options, depth),
        }
    }
}

fn printImportRule(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    ir: ImportRule,
    options: PrintOptions,
    depth: usize,
) std.mem.Allocator.Error!void {
    if (!options.minify) try writeIndent(allocator, out, depth);
    try out.appendSlice(allocator, "@import ");
    try out.append(allocator, '"');
    for (ir.url) |c| {
        if (c == '"' or c == '\\') try out.append(allocator, '\\');
        try out.append(allocator, c);
    }
    try out.append(allocator, '"');
    if (ir.prelude_rest.len > 0) {
        try out.append(allocator, ' ');
        try out.appendSlice(allocator, ir.prelude_rest);
    }
    try out.append(allocator, ';');
}

fn printDeclsBlock(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    decls: []const Declaration,
    has_following_rules: bool,
    options: PrintOptions,
    depth: usize,
) std.mem.Allocator.Error!void {
    for (decls, 0..) |d, i| {
        if (!options.minify) {
            try out.append(allocator, '\n');
            try writeIndent(allocator, out, depth + 1);
        }
        try out.appendSlice(allocator, d.name);
        try out.appendSlice(allocator, if (options.minify) ":" else ": ");
        try out.appendSlice(allocator, d.value);
        if (d.important) {
            try out.appendSlice(allocator, if (options.minify) "!important" else " !important");
        }
        const need_semi = !options.minify or (i + 1 < decls.len) or has_following_rules;
        if (need_semi) try out.append(allocator, ';');
    }
}

fn printStyleRule(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    sr: StyleRule,
    options: PrintOptions,
    depth: usize,
) std.mem.Allocator.Error!void {
    if (!options.minify) try writeIndent(allocator, out, depth);
    if (options.minify) {
        try writeMinifiedSelector(allocator, out, sr.selectors);
        try out.append(allocator, '{');
    } else {
        try out.appendSlice(allocator, sr.selectors);
        try out.appendSlice(allocator, " {");
    }

    try printDeclsBlock(allocator, out, sr.declarations.items, sr.nested_rules.items.len > 0, options, depth);

    if (sr.nested_rules.items.len > 0) {
        if (!options.minify) try out.append(allocator, '\n');
        try printRules(allocator, out, sr.nested_rules.items, options, depth + 1);
    }

    if (!options.minify and (sr.declarations.items.len > 0 or sr.nested_rules.items.len > 0)) {
        try out.append(allocator, '\n');
        try writeIndent(allocator, out, depth);
    }
    try out.append(allocator, '}');
}

fn printAtRule(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    ar: AtRuleNode,
    options: PrintOptions,
    depth: usize,
) std.mem.Allocator.Error!void {
    if (!options.minify) try writeIndent(allocator, out, depth);
    try out.append(allocator, '@');
    try out.appendSlice(allocator, ar.name);
    if (ar.prelude.len > 0) {
        if (!options.minify or ar.prelude[0] != '(') {
            try out.append(allocator, ' ');
        }
        try out.appendSlice(allocator, ar.prelude);
    }

    if (ar.keyframes) |kfs| {
        try out.appendSlice(allocator, if (options.minify) "{" else " {");
        for (kfs.items) |kf| {
            if (!options.minify) {
                try out.append(allocator, '\n');
                try writeIndent(allocator, out, depth + 1);
            }
            try out.appendSlice(allocator, kf.selector);
            try out.appendSlice(allocator, if (options.minify) "{" else " {");
            try printDeclsBlock(allocator, out, kf.declarations.items, false, options, depth + 1);
            if (!options.minify and kf.declarations.items.len > 0) {
                try out.append(allocator, '\n');
                try writeIndent(allocator, out, depth + 1);
            }
            try out.append(allocator, '}');
        }
        if (!options.minify and kfs.items.len > 0) {
            try out.append(allocator, '\n');
            try writeIndent(allocator, out, depth);
        }
        try out.append(allocator, '}');
        return;
    }

    if (ar.rules != null or ar.declarations != null) {
        try out.appendSlice(allocator, if (options.minify) "{" else " {");
        const has_rules = ar.rules != null and ar.rules.?.items.len > 0;
        if (ar.declarations) |decls| {
            try printDeclsBlock(allocator, out, decls.items, has_rules, options, depth);
        }
        if (ar.rules) |rules| {
            if (!options.minify and rules.items.len > 0) try out.append(allocator, '\n');
            try printRules(allocator, out, rules.items, options, depth + 1);
        }
        if (!options.minify and (has_rules or (ar.declarations != null and ar.declarations.?.items.len > 0))) {
            try out.append(allocator, '\n');
            try writeIndent(allocator, out, depth);
        }
        try out.append(allocator, '}');
        return;
    }

    if (ar.raw_block) |rb| {
        try out.appendSlice(allocator, if (options.minify) "{" else " { ");
        try out.appendSlice(allocator, rb);
        try out.appendSlice(allocator, if (options.minify) "}" else " }");
        return;
    }

    try out.append(allocator, ';');
}
