//! High-level CSS Snapshot 2026 Stylesheet AST built over zss.syntax.Tokenizer.
//! Supports CSS Nesting 1, @layer, @container, @scope, @property, @starting-style,
//! @media, @supports, @keyframes, @font-face, @import, @charset, @namespace,
//! @custom-media, @counter-style, @page, and inline declaration lists.

const std = @import("std");
const zss = @import("zss.zig");
const syntax = zss.syntax;
const SourceCode = syntax.SourceCode;
const Tokenizer = syntax.Tokenizer;
const Token = syntax.Token;

pub const Declaration = struct {
    name: []const u8,
    value: []const u8,
    important: bool = false,
};

pub const StyleRule = struct {
    selectors: []const u8,
    declarations: std.ArrayList(Declaration) = .empty,
    nested_rules: std.ArrayList(Rule) = .empty,
};

pub const ImportRule = struct {
    url: []const u8,
    prelude_rest: []const u8 = "",
    raw_prelude: []const u8 = "",
};

pub const AtRuleNode = struct {
    name: []const u8, // lowercased without `@`
    prelude: []const u8,
    /// Present for block at-rules containing rules (@media, @supports, @container, @layer, @scope, @starting-style)
    rules: ?std.ArrayList(Rule) = null,
    /// Present for declaration-block at-rules (@font-face, @property, @counter-style, @page)
    declarations: ?std.ArrayList(Declaration) = null,
    /// Raw block body for @keyframes or opaque at-rules
    raw_block: ?[]const u8 = null,
    /// Optional structured keyframes
    keyframes: ?std.ArrayList(KeyframeBlock) = null,
};

pub const KeyframeBlock = struct {
    selector: []const u8,
    declarations: std.ArrayList(Declaration) = .empty,
};

pub const Rule = union(enum) {
    style: StyleRule,
    import_rule: ImportRule,
    at_rule: AtRuleNode,
};

pub const Stylesheet = struct {
    arena: std.heap.ArenaAllocator,
    rules: std.ArrayList(Rule) = .empty,

    pub fn deinit(self: *Stylesheet) void {
        self.arena.deinit();
    }

    pub fn allocator(self: *Stylesheet) std.mem.Allocator {
        return self.arena.allocator();
    }
};

const TokSpan = struct {
    token: Token,
    start: u32,
    end: u32,
};

const Cursor = struct {
    source: []const u8,
    source_code: SourceCode,
    tokens: []const TokSpan,
    pos: usize = 0,
    alloc: std.mem.Allocator,

    fn peek(self: *const Cursor) ?TokSpan {
        return if (self.pos < self.tokens.len) self.tokens[self.pos] else null;
    }

    fn next(self: *Cursor) ?TokSpan {
        if (self.pos >= self.tokens.len) return null;
        const t = self.tokens[self.pos];
        self.pos += 1;
        return t;
    }

    fn skipTrivia(self: *Cursor) void {
        while (self.pos < self.tokens.len) {
            switch (self.tokens[self.pos].token) {
                .token_whitespace, .token_comments => self.pos += 1,
                else => break,
            }
        }
    }

    fn slice(self: *const Cursor, start: u32, end: u32) []const u8 {
        if (start >= end or end > self.source.len) return "";
        return self.source[start..end];
    }

    /// Strips comments from `source[start..end]` and trims outer whitespace.
    fn cleanSlice(self: *const Cursor, start_tok: usize, end_tok: usize) std.mem.Allocator.Error![]const u8 {
        if (start_tok >= end_tok) return "";
        var has_comment = false;
        for (self.tokens[start_tok..end_tok]) |t| {
            if (t.token == .token_comments) {
                has_comment = true;
                break;
            }
        }
        if (!has_comment) {
            const raw = self.slice(self.tokens[start_tok].start, self.tokens[end_tok - 1].end);
            return std.mem.trim(u8, raw, " \t\r\n\x0c");
        }
        var out: std.ArrayList(u8) = .empty;
        for (self.tokens[start_tok..end_tok]) |t| {
            if (t.token == .token_comments) continue;
            try out.appendSlice(self.alloc, self.slice(t.start, t.end));
        }
        const trimmed = std.mem.trim(u8, out.items, " \t\r\n\x0c");
        return self.alloc.dupe(u8, trimmed);
    }

    fn skipBalancedBlock(self: *Cursor, open_tok: Token) void {
        const close_tag: std.meta.Tag(Token) = switch (open_tok) {
            .token_left_curly => .token_right_curly,
            .token_left_square => .token_right_square,
            .token_left_paren, .token_function => .token_right_paren,
            else => return,
        };
        var depth: u32 = 1;
        while (self.next()) |t| {
            switch (t.token) {
                .token_left_curly => if (close_tag == .token_right_curly) {
                    depth += 1;
                },
                .token_right_curly => if (close_tag == .token_right_curly) {
                    depth -= 1;
                    if (depth == 0) return;
                },
                .token_left_square => if (close_tag == .token_right_square) {
                    depth += 1;
                },
                .token_right_square => if (close_tag == .token_right_square) {
                    depth -= 1;
                    if (depth == 0) return;
                },
                .token_left_paren, .token_function => if (close_tag == .token_right_paren) {
                    depth += 1;
                },
                .token_right_paren => if (close_tag == .token_right_paren) {
                    depth -= 1;
                    if (depth == 0) return;
                },
                else => {},
            }
        }
    }
};

fn tokenizeAll(alloc: std.mem.Allocator, css: []const u8) !struct { SourceCode, []TokSpan } {
    const source_code = try SourceCode.init(css);
    var tokenizer = Tokenizer.init(source_code);
    var list: std.ArrayList(TokSpan) = .empty;
    try list.ensureTotalCapacity(alloc, @max(16, css.len / 4));
    while (true) {
        const start = tokenizer.location;
        const tok = tokenizer.nextAllowEof() catch break;
        const end = tokenizer.location;
        if (tok[0] == .token_eof) break;
        try list.append(alloc, .{ .token = tok[0], .start = start, .end = end });
    }
    return .{ source_code, try list.toOwnedSlice(alloc) };
}

pub fn parse(backing_allocator: std.mem.Allocator, css: []const u8) !Stylesheet {
    var sheet: Stylesheet = .{
        .arena = std.heap.ArenaAllocator.init(backing_allocator),
    };
    errdefer sheet.deinit();
    const alloc = sheet.allocator();

    const source_code, const tokens = try tokenizeAll(alloc, css);
    var cur: Cursor = .{
        .source = css,
        .source_code = source_code,
        .tokens = tokens,
        .alloc = alloc,
    };

    try parseRuleList(&cur, &sheet.rules, false);
    return sheet;
}

pub fn parseDeclarationList(
    backing_allocator: std.mem.Allocator,
    css: []const u8,
) !struct { std.heap.ArenaAllocator, std.ArrayList(Declaration) } {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    const alloc = arena.allocator();

    const source_code, const tokens = try tokenizeAll(alloc, css);
    var cur: Cursor = .{
        .source = css,
        .source_code = source_code,
        .tokens = tokens,
        .alloc = alloc,
    };
    var decls: std.ArrayList(Declaration) = .empty;
    var dummy_rules: std.ArrayList(Rule) = .empty;
    try parseStyleBlockContents(&cur, &decls, &dummy_rules, false);
    return .{ arena, decls };
}

fn isRuleGroupAtRule(name: []const u8) bool {
    const names = [_][]const u8{
        "media",
        "supports",
        "container",
        "layer",
        "scope",
        "starting-style",
        "document",
        "-moz-document",
    };
    for (names) |n| {
        if (std.ascii.eqlIgnoreCase(name, n)) return true;
    }
    return false;
}

fn isDeclarationBlockAtRule(name: []const u8) bool {
    const names = [_][]const u8{
        "font-face",
        "property",
        "counter-style",
        "page",
        "font-palette-values",
        "position-try",
        "view-transition",
    };
    for (names) |n| {
        if (std.ascii.eqlIgnoreCase(name, n)) return true;
    }
    return false;
}

fn isKeyframesAtRule(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "keyframes") or
        std.ascii.eqlIgnoreCase(name, "-webkit-keyframes") or
        std.ascii.eqlIgnoreCase(name, "-moz-keyframes") or
        std.ascii.eqlIgnoreCase(name, "-o-keyframes");
}

fn parseRuleList(cur: *Cursor, out: *std.ArrayList(Rule), stop_at_rbrace: bool) std.mem.Allocator.Error!void {
    while (true) {
        cur.skipTrivia();
        const t = cur.peek() orelse break;
        switch (t.token) {
            .token_right_curly => {
                if (stop_at_rbrace) {
                    _ = cur.next();
                    break;
                }
                _ = cur.next();
            },
            .token_cdo, .token_cdc, .token_semicolon => {
                _ = cur.next();
            },
            .token_at_keyword => {
                const rule = try parseAtRule(cur);
                try out.append(cur.alloc, rule);
            },
            else => {
                if (try parseQualifiedStyleRule(cur)) |sr| {
                    try out.append(cur.alloc, .{ .style = sr });
                }
            },
        }
    }
}

fn parseAtRule(cur: *Cursor) std.mem.Allocator.Error!Rule {
    const at_tok = cur.next().?;
    const raw_name = cur.slice(at_tok.start + 1, at_tok.end);
    const name = try std.ascii.allocLowerString(cur.alloc, raw_name);

    const prelude_start = cur.pos;
    var has_block = false;
    while (cur.peek()) |t| {
        switch (t.token) {
            .token_semicolon => {
                const prelude_end = cur.pos;
                _ = cur.next();
                return makeAtRule(cur, name, prelude_start, prelude_end, false);
            },
            .token_left_curly => {
                has_block = true;
                break;
            },
            .token_left_paren, .token_left_square, .token_function => {
                _ = cur.next();
                cur.skipBalancedBlock(t.token);
            },
            else => {
                _ = cur.next();
            },
        }
    }
    const prelude_end = cur.pos;
    if (!has_block) {
        return makeAtRule(cur, name, prelude_start, prelude_end, false);
    }

    // Consume `{`
    const open_tok = cur.next().?;
    return makeAtRuleWithBlock(cur, name, prelude_start, prelude_end, open_tok);
}

fn makeAtRule(cur: *Cursor, name: []const u8, p_start: usize, p_end: usize, _: bool) std.mem.Allocator.Error!Rule {
    const prelude = try cur.cleanSlice(p_start, p_end);
    if (std.mem.eql(u8, name, "import")) {
        return parseImportPrelude(cur, p_start, p_end, prelude);
    }
    return .{ .at_rule = .{ .name = name, .prelude = prelude } };
}

fn parseImportPrelude(cur: *Cursor, p_start: usize, p_end: usize, raw_prelude: []const u8) std.mem.Allocator.Error!Rule {
    var i = p_start;
    while (i < p_end and (cur.tokens[i].token == .token_whitespace or cur.tokens[i].token == .token_comments)) : (i += 1) {}
    var url: []const u8 = "";
    var rest_start = p_end;
    if (i < p_end) {
        const tok = cur.tokens[i];
        switch (tok.token) {
            .token_string => {
                url = try cur.source_code.copyString(@enumFromInt(tok.start), .{ .allocator = cur.alloc });
                rest_start = i + 1;
            },
            .token_url => {
                url = try cur.source_code.copyUrl(@enumFromInt(tok.start), .{ .allocator = cur.alloc });
                rest_start = i + 1;
            },
            .token_function => {
                const fn_name = cur.slice(tok.start, tok.end);
                if (fn_name.len >= 4 and std.ascii.eqlIgnoreCase(fn_name[0..3], "url")) {
                    var j = i + 1;
                    while (j < p_end and (cur.tokens[j].token == .token_whitespace or cur.tokens[j].token == .token_comments)) : (j += 1) {}
                    if (j < p_end and cur.tokens[j].token == .token_string) {
                        url = try cur.source_code.copyString(@enumFromInt(cur.tokens[j].start), .{ .allocator = cur.alloc });
                    }
                    while (j < p_end and cur.tokens[j].token != .token_right_paren) : (j += 1) {}
                    rest_start = if (j < p_end) j + 1 else p_end;
                }
            },
            else => {},
        }
    }
    const rest = if (rest_start < p_end) try cur.cleanSlice(rest_start, p_end) else "";
    return .{ .import_rule = .{
        .url = url,
        .prelude_rest = rest,
        .raw_prelude = raw_prelude,
    } };
}

fn makeAtRuleWithBlock(cur: *Cursor, name: []const u8, p_start: usize, p_end: usize, open_tok: TokSpan) std.mem.Allocator.Error!Rule {
    const prelude = try cur.cleanSlice(p_start, p_end);
    if (isRuleGroupAtRule(name)) {
        var rules: std.ArrayList(Rule) = .empty;
        // Inside CSS Nesting, `@media`/`@supports`/`@container`/`@layer`/`@scope`/`@starting-style`
        // may contain direct declarations OR nested rules!
        var direct_decls: std.ArrayList(Declaration) = .empty;
        try parseStyleBlockContents(cur, &direct_decls, &rules, true);
        return .{ .at_rule = .{
            .name = name,
            .prelude = prelude,
            .rules = rules,
            .declarations = if (direct_decls.items.len > 0) direct_decls else null,
        } };
    }
    if (isDeclarationBlockAtRule(name)) {
        var decls: std.ArrayList(Declaration) = .empty;
        var nested: std.ArrayList(Rule) = .empty;
        try parseStyleBlockContents(cur, &decls, &nested, true);
        return .{ .at_rule = .{
            .name = name,
            .prelude = prelude,
            .declarations = decls,
            .rules = if (nested.items.len > 0) nested else null,
        } };
    }
    if (isKeyframesAtRule(name)) {
        var kfs: std.ArrayList(KeyframeBlock) = .empty;
        try parseKeyframesBody(cur, &kfs);
        return .{ .at_rule = .{
            .name = name,
            .prelude = prelude,
            .keyframes = kfs,
        } };
    }
    // Generic opaque block
    const body_start = open_tok.end;
    cur.skipBalancedBlock(.token_left_curly);
    const body_end = if (cur.pos > 0) cur.tokens[cur.pos - 1].start else body_start;
    const raw_body = std.mem.trim(u8, cur.slice(body_start, body_end), " \t\r\n");
    return .{ .at_rule = .{
        .name = name,
        .prelude = prelude,
        .raw_block = raw_body,
    } };
}

fn parseKeyframesBody(cur: *Cursor, out: *std.ArrayList(KeyframeBlock)) std.mem.Allocator.Error!void {
    while (true) {
        cur.skipTrivia();
        const t = cur.peek() orelse break;
        if (t.token == .token_right_curly) {
            _ = cur.next();
            break;
        }
        const sel_start = cur.pos;
        var found_block = false;
        while (cur.peek()) |tok| {
            switch (tok.token) {
                .token_left_curly => {
                    found_block = true;
                    break;
                },
                .token_right_curly => break,
                else => _ = cur.next(),
            }
        }
        const sel_end = cur.pos;
        if (!found_block) break;
        _ = cur.next(); // consume `{`
        const sel = try cur.cleanSlice(sel_start, sel_end);
        var decls: std.ArrayList(Declaration) = .empty;
        var dummy: std.ArrayList(Rule) = .empty;
        try parseStyleBlockContents(cur, &decls, &dummy, true);
        try out.append(cur.alloc, .{ .selector = sel, .declarations = decls });
    }
}

fn parseQualifiedStyleRule(cur: *Cursor) std.mem.Allocator.Error!?StyleRule {
    const sel_start = cur.pos;
    var found_block = false;
    while (cur.peek()) |t| {
        switch (t.token) {
            .token_left_curly => {
                found_block = true;
                break;
            },
            .token_right_curly => return null,
            .token_left_paren, .token_left_square, .token_function => {
                _ = cur.next();
                cur.skipBalancedBlock(t.token);
            },
            else => _ = cur.next(),
        }
    }
    const sel_end = cur.pos;
    if (!found_block) return null;
    _ = cur.next(); // consume `{`

    const sel = try cur.cleanSlice(sel_start, sel_end);
    var sr: StyleRule = .{ .selectors = sel };
    try parseStyleBlockContents(cur, &sr.declarations, &sr.nested_rules, true);
    return sr;
}

/// Lookahead inside a style block: distinguishes a declaration (`color: red;`, `--x: {a};`)
/// from a nested CSS rule (`& .a { ... }`, `.a { ... }`, `div:hover { ... }`, `a { ... }`).
fn isDeclarationAtCurrentPos(cur: *const Cursor) bool {
    const first = cur.peek() orelse return false;
    if (first.token != .token_ident) return false;
    const is_custom_prop = std.mem.startsWith(u8, cur.slice(first.start, first.end), "--");

    var i = cur.pos + 1;
    while (i < cur.tokens.len and (cur.tokens[i].token == .token_whitespace or cur.tokens[i].token == .token_comments)) : (i += 1) {}
    if (i >= cur.tokens.len or cur.tokens[i].token != .token_colon) return false;

    // Custom properties (`--foo: ...`) are ALWAYS declarations (even if value contains `{...}`)
    if (is_custom_prop) return true;

    // Scan after `:` at depth 0: if we hit `{` before `;` or `}` or EOF, it's a nested selector like `a:hover { ... }`!
    i += 1;
    var depth: u32 = 0;
    while (i < cur.tokens.len) : (i += 1) {
        switch (cur.tokens[i].token) {
            .token_left_paren, .token_left_square, .token_function => depth += 1,
            .token_right_paren, .token_right_square => depth -|= 1,
            .token_left_curly => if (depth == 0) return false,
            .token_semicolon, .token_right_curly => if (depth == 0) return true,
            else => {},
        }
    }
    return true;
}

fn parseStyleBlockContents(
    cur: *Cursor,
    decls: *std.ArrayList(Declaration),
    nested_rules: *std.ArrayList(Rule),
    stop_at_rbrace: bool,
) std.mem.Allocator.Error!void {
    while (true) {
        cur.skipTrivia();
        const t = cur.peek() orelse break;
        switch (t.token) {
            .token_right_curly => {
                if (stop_at_rbrace) {
                    _ = cur.next();
                    break;
                }
                _ = cur.next();
            },
            .token_semicolon => {
                _ = cur.next();
            },
            .token_at_keyword => {
                const ar = try parseAtRule(cur);
                try nested_rules.append(cur.alloc, ar);
            },
            else => {
                if (isDeclarationAtCurrentPos(cur)) {
                    if (try parseDeclaration(cur)) |d| {
                        try decls.append(cur.alloc, d);
                    }
                } else {
                    if (try parseQualifiedStyleRule(cur)) |sr| {
                        try nested_rules.append(cur.alloc, .{ .style = sr });
                    } else {
                        // Recover to `;` or `}`
                        while (cur.peek()) |sk| {
                            if (sk.token == .token_semicolon) {
                                _ = cur.next();
                                break;
                            }
                            if (sk.token == .token_right_curly) break;
                            _ = cur.next();
                        }
                    }
                }
            },
        }
    }
}

fn parseDeclaration(cur: *Cursor) std.mem.Allocator.Error!?Declaration {
    const name_tok = cur.next() orelse return null;
    const raw_name = cur.slice(name_tok.start, name_tok.end);
    const name = if (std.mem.startsWith(u8, raw_name, "--"))
        raw_name
    else
        try std.ascii.allocLowerString(cur.alloc, raw_name);

    cur.skipTrivia();
    const colon = cur.next() orelse return null;
    if (colon.token != .token_colon) return null;

    cur.skipTrivia();
    const val_start = cur.pos;
    var depth_paren: u32 = 0;
    var depth_sq: u32 = 0;
    var depth_curly: u32 = 0;

    while (cur.peek()) |t| {
        switch (t.token) {
            .token_semicolon => if (depth_paren == 0 and depth_sq == 0 and depth_curly == 0) break,
            .token_right_curly => if (depth_paren == 0 and depth_sq == 0 and depth_curly == 0) break else {
                depth_curly -|= 1;
            },
            .token_left_curly => depth_curly += 1,
            .token_left_paren, .token_function => depth_paren += 1,
            .token_right_paren => depth_paren -|= 1,
            .token_left_square => depth_sq += 1,
            .token_right_square => depth_sq -|= 1,
            else => {},
        }
        _ = cur.next();
    }
    var val_end = cur.pos;
    if (cur.peek()) |end_tok| {
        if (end_tok.token == .token_semicolon) _ = cur.next();
    }

    // Trim trailing trivia to check `!important`
    while (val_end > val_start and (cur.tokens[val_end - 1].token == .token_whitespace or cur.tokens[val_end - 1].token == .token_comments)) {
        val_end -= 1;
    }

    var important = false;
    if (val_end >= val_start + 2) {
        const last = cur.tokens[val_end - 1];
        if (last.token == .token_ident and std.ascii.eqlIgnoreCase(cur.slice(last.start, last.end), "important")) {
            var bang_idx = val_end - 2;
            while (bang_idx > val_start and (cur.tokens[bang_idx].token == .token_whitespace or cur.tokens[bang_idx].token == .token_comments)) {
                bang_idx -= 1;
            }
            if (cur.tokens[bang_idx].token == .token_delim and cur.tokens[bang_idx].token.token_delim == '!') {
                important = true;
                val_end = bang_idx;
            }
        }
    }

    const val = try cur.cleanSlice(val_start, val_end);
    return .{
        .name = name,
        .value = val,
        .important = important,
    };
}

test "parse Snapshot 2026 CSS with nesting, @layer, @container, @scope, @property, @starting-style" {
    const css =
        \\@layer base, components;
        \\@property --accent { syntax: "<color>"; inherits: true; initial-value: oklch(0.6 0.2 240); }
        \\@layer components {
        \\  .card {
        \\    color: red !important;
        \\    &:hover { color: blue; }
        \\    a:hover { text-decoration: underline; }
        \\    @container (width >= 400px) {
        \\      padding-inline: 2cqi;
        \\    }
        \\    @starting-style { opacity: 0; }
        \\  }
        \\}
    ;
    var sheet = try parse(std.testing.allocator, css);
    defer sheet.deinit();

    try std.testing.expectEqual(@as(usize, 3), sheet.rules.items.len);
    try std.testing.expectEqualStrings("layer", sheet.rules.items[0].at_rule.name);
    try std.testing.expectEqualStrings("property", sheet.rules.items[1].at_rule.name);
    try std.testing.expectEqualStrings("layer", sheet.rules.items[2].at_rule.name);
    const layer_rules = sheet.rules.items[2].at_rule.rules.?.items;
    try std.testing.expectEqual(@as(usize, 1), layer_rules.len);
    const card = layer_rules[0].style;
    try std.testing.expectEqualStrings(".card", card.selectors);
    try std.testing.expectEqual(@as(usize, 1), card.declarations.items.len);
    try std.testing.expect(card.declarations.items[0].important);
    try std.testing.expectEqual(@as(usize, 4), card.nested_rules.items.len);
}
