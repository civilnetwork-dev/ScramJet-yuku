const std = @import("std");
const yuku = @import("yuku");
const ast = yuku.ast;
const cfg_mod = @import("cfg.zig");
const changes_mod = @import("changes.zig");

const NodeIndex = ast.NodeIndex;
const Span = ast.Span;
const Tree = ast.Tree;
const Config = cfg_mod.Config;
const Flags = cfg_mod.Flags;
const IncumbencyMode = cfg_mod.IncumbencyMode;
const UrlRewriter = cfg_mod.UrlRewriter;
const JsChanges = changes_mod.JsChanges;
const CallReceiver = changes_mod.CallReceiver;
const isUnsafeGlobal = cfg_mod.isUnsafeGlobal;

pub const Visitor = struct {
    arena: std.mem.Allocator,
    tree: *const Tree,
    source: []const u8,
    changes: *JsChanges,
    config: *const Config,
    flags: *const Flags,
    url_rewriter: ?UrlRewriter,

    url_error: ?anyerror = null,
    with_depth: u32 = 0,
    split_members: std.ArrayList(Span) = .empty,

    pub fn deinit(self: *Visitor) void {
        self.split_members.deinit(self.arena);
    }

    pub fn visitProgram(self: *Visitor, root: NodeIndex) anyerror!void {
        if (root == .null) return;
        const prog = self.tree.data(root).program;
        try self.visitStatements(prog.body);
    }

    fn unwrapParens(self: *const Visitor, idx: NodeIndex) NodeIndex {
        var cur = idx;
        while (cur != .null) {
            switch (self.tree.data(cur)) {
                .parenthesized_expression => |p| cur = p.expression,
                else => break,
            }
        }
        return cur;
    }

    fn shortCircuits(self: *const Visitor, idx: NodeIndex) bool {
        if (idx == .null) return false;
        return switch (self.tree.data(idx)) {
            .member_expression => |m| m.optional or self.shortCircuits(m.object),
            .call_expression => |c| c.optional or self.shortCircuits(c.callee),
            else => false,
        };
    }

    fn isPostMessageKey(self: *const Visitor, idx: NodeIndex) bool {
        const inner = self.unwrapParens(idx);
        if (inner == .null) return false;
        return switch (self.tree.data(inner)) {
            .string_literal => |s| std.mem.eql(u8, self.tree.string(s.value), "postMessage"),
            .template_literal => |t| {
                if (t.expressions.len != 0) return false;
                const quasis = self.tree.extra(t.quasis);
                if (quasis.len == 0) return false;
                const q = self.tree.data(quasis[0]).template_element;
                if (q.is_cooked_undefined) return false;
                return std.mem.eql(u8, self.tree.string(q.cooked), "postMessage");
            },
            else => false,
        };
    }

    fn namesPostMessage(self: *const Visitor, callee: NodeIndex) bool {
        const inner = self.unwrapParens(callee);
        if (inner == .null) return false;
        return switch (self.tree.data(inner)) {
            .identifier_reference => |id| std.mem.eql(u8, self.tree.string(id.name), "postMessage"),
            .member_expression => |m| self.memberNamesPostMessage(m),
            .chain_expression => |ch| blk: {
                if (ch.expression == .null) break :blk false;
                break :blk switch (self.tree.data(ch.expression)) {
                    .member_expression => |m| self.memberNamesPostMessage(m),
                    else => false,
                };
            },
            else => false,
        };
    }

    fn memberNamesPostMessage(self: *const Visitor, m: ast.MemberExpression) bool {
        if (m.computed) return self.isPostMessageKey(m.property);
        return switch (self.tree.data(m.property)) {
            .identifier_name => |id| std.mem.eql(u8, self.tree.string(id.name), "postMessage"),
            else => false,
        };
    }

    fn isPrivateMember(self: *const Visitor, idx: NodeIndex) bool {
        if (idx == .null) return false;
        return switch (self.tree.data(idx)) {
            .member_expression => |m| !m.computed and m.property != .null and
                self.tree.data(m.property) == .private_identifier,
            else => false,
        };
    }

    fn stamps(self: *const Visitor, call: ast.CallExpression) bool {
        const should_stamp = switch (self.flags.incumbency) {
            .stamp => true,
            .lazystamp => self.namesPostMessage(call.callee),
            else => false,
        };
        if (!should_stamp) return false;

        const inner = self.unwrapParens(call.callee);
        if (inner == .null) return false;
        return switch (self.tree.data(inner)) {
            .identifier_reference => |id| {
                if (std.mem.eql(u8, self.tree.string(id.name), "eval") and !call.optional) return false;
                return self.with_depth == 0;
            },
            .super => false,
            .member_expression => !self.isPrivateMember(inner),
            .chain_expression => |ch| !self.isPrivateMember(ch.expression),
            else => true,
        };
    }

    fn shortCircuitedCall(self: *const Visitor, obj: NodeIndex) bool {
        if (obj == .null) return false;
        return switch (self.tree.data(obj)) {
            .call_expression => |c| self.stamps(c) and self.shortCircuits(obj),
            else => false,
        };
    }

    fn isSplitMember(self: *const Visitor, span: Span) bool {
        for (self.split_members.items) |s| {
            if (s.start == span.start and s.end == span.end) return true;
        }
        return false;
    }

    fn argumentsSpan(self: *const Visitor, args_range: ast.IndexRange) ?Span {
        const args = self.tree.extra(args_range);
        if (args.len == 0) return null;
        return .{
            .start = self.tree.span(args[0]).start,
            .end = self.tree.span(args[args.len - 1]).end,
        };
    }

    fn findOpenParenAfter(self: *const Visitor, from: u32, limit: u32) u32 {
        var i: u32 = from;
        while (i < limit and i < self.source.len) : (i += 1) {
            if (self.source[i] == '(') return i;
        }
        return from;
    }

    fn rewriteUrl(self: *Visitor, lit_idx: NodeIndex, module: bool) anyerror!void {
        if (lit_idx == .null) return;
        const lit = self.tree.data(lit_idx).string_literal;
        const span = self.tree.span(lit_idx);
        if (span.end < span.start + 2) return;

        const url_val = self.tree.string(lit.value);
        var buf: std.ArrayList(u8) = .empty;
        try buf.appendSlice(self.arena, self.config.prefix);

        if (self.url_error != null) {
            try buf.appendSlice(self.arena, "__URL_REWRITER_ALREADY_ERRORED__");
        } else if (self.url_rewriter) |rw| {
            rw.rewrite(self.arena, self.config, self.flags, url_val, module, &buf) catch |err| {
                self.url_error = err;
                try buf.appendSlice(self.arena, "__URL_REWRITER_ERROR__");
            };
        } else {
            try buf.appendSlice(self.arena, url_val);
        }

        const text = try buf.toOwnedSlice(self.arena);
        try self.changes.addReplace(.{ .start = span.start + 1, .end = span.end - 1 }, text);
    }

    fn handleComputedMemberExpression(self: *Visitor, prop_idx: NodeIndex) anyerror!void {
        if (self.flags.disable_computed_wrap) return;
        if (prop_idx == .null) return;
        switch (self.tree.data(prop_idx)) {
            .null_literal,
            .bigint_literal,
            .numeric_literal,
            .regexp_literal,
            .boolean_literal,
            => {},
            .string_literal => |s| {
                if (isUnsafeGlobal(self.tree.string(s.value))) {
                    try self.changes.addWrapProperty(self.tree.span(prop_idx));
                }
            },
            else => {
                try self.changes.addWrapProperty(self.tree.span(prop_idx));
            },
        }
    }

    fn visitStatements(self: *Visitor, range: ast.IndexRange) anyerror!void {
        for (self.tree.extra(range)) |stmt| {
            if (stmt == .null) continue;
            if (self.tree.data(stmt) != .expression_statement) {
                try self.visitNode(stmt);
                continue;
            }
            const stmt_span = self.tree.span(stmt);
            const m = self.changes.mark();
            try self.visitNode(stmt);
            if (self.changes.rewritesAtSince(m, stmt_span.start)) {
                try self.changes.addSemicolon(stmt_span.start);
            }
        }
    }

    fn visitNodeList(self: *Visitor, range: ast.IndexRange) anyerror!void {
        for (self.tree.extra(range)) |child| {
            if (child != .null) try self.visitNode(child);
        }
    }

    fn visitFunctionBody(self: *Visitor, body_idx: NodeIndex, is_expr_arrow: bool) anyerror!void {
        if (body_idx == .null) return;
        const body_span = self.tree.span(body_idx);
        if (self.flags.do_sourcemaps) {
            try self.changes.addSourceTag(body_span.start);
        }
        if (is_expr_arrow) {
            try self.visitNode(body_idx);
        } else {
            const fb = self.tree.data(body_idx).function_body;
            try self.visitStatements(fb.body);
        }
    }

    fn handlePropertyKeyDestructure(
        self: *Visitor,
        key_idx: NodeIndex,
        computed: bool,
    ) anyerror!void {
        if (key_idx == .null) return;
        if (computed) {
            try self.handleComputedMemberExpression(key_idx);
            try self.visitNode(key_idx);
            return;
        }
        switch (self.tree.data(key_idx)) {
            .identifier_name => |id| {
                const name = self.tree.string(id.name);
                if (isUnsafeGlobal(name)) {
                    try self.changes.addRewriteProperty(self.tree.span(key_idx), name);
                }
            },
            .string_literal => |s| {
                const val = self.tree.string(s.value);
                if (isUnsafeGlobal(val)) {
                    const sp = self.tree.span(key_idx);
                    if (sp.end >= sp.start + 2) {
                        try self.changes.addRewriteProperty(.{ .start = sp.start + 1, .end = sp.end - 1 }, val);
                    }
                }
            },
            .numeric_literal, .regexp_literal, .bigint_literal, .private_identifier => {},
            else => {
                try self.changes.addWrapProperty(self.tree.span(key_idx));
                try self.visitNode(key_idx);
            },
        }
    }

    fn extractIdentName(self: *const Visitor, idx: NodeIndex) ?[]const u8 {
        if (idx == .null) return null;
        return switch (self.tree.data(idx)) {
            .binding_identifier => |id| self.tree.string(id.name),
            .identifier_reference => |id| self.tree.string(id.name),
            else => null,
        };
    }

    /// Recursively visits any destructuring/binding/assignment pattern.
    /// `no_shadow == true` for `var` declarations AND assignment targets (where writing `location`
    /// could touch global `window.location`); `false` for `let`/`const`/params/`catch` (which shadow).
    fn recursePattern(
        self: *Visitor,
        idx: NodeIndex,
        restids: *std.ArrayList([]const u8),
        no_shadow: bool,
        location_assigned: *bool,
    ) anyerror!void {
        if (idx == .null) return;
        switch (self.tree.data(idx)) {
            .binding_identifier => |id| {
                if (no_shadow and std.mem.eql(u8, self.tree.string(id.name), "location")) {
                    try self.changes.addTempVar(self.tree.span(idx));
                    location_assigned.* = true;
                }
            },
            .identifier_reference => |id| {
                if (no_shadow and std.mem.eql(u8, self.tree.string(id.name), "location")) {
                    try self.changes.addTempVar(self.tree.span(idx));
                    location_assigned.* = true;
                }
            },
            .assignment_pattern => |ap| {
                try self.recursePattern(ap.left, restids, no_shadow, location_assigned);
                try self.visitNode(ap.right);
            },
            .member_expression => {
                // Assignment destructuring into a member expression: `({ a: window.location } = obj)`
                try self.handleAssignmentTargetMember(idx);
            },
            .object_pattern => |op| {
                for (self.tree.extra(op.properties)) |prop_idx| {
                    if (prop_idx == .null) continue;
                    const prop = switch (self.tree.data(prop_idx)) {
                        .binding_property => |bp| bp,
                        else => continue,
                    };
                    if (prop.shorthand) {
                        const key_data = self.tree.data(prop.key);
                        const name = switch (key_data) {
                            .identifier_name => |id| self.tree.string(id.name),
                            else => null,
                        };
                        if (name) |n| {
                            if (isUnsafeGlobal(n)) {
                                var tempvar = false;
                                if (no_shadow and std.mem.eql(u8, n, "location")) {
                                    tempvar = true;
                                    location_assigned.* = true;
                                }
                                try self.changes.addRebindProperty(self.tree.span(prop.key), n, tempvar);
                            }
                        }
                        // Shorthand with default: `{ location = parent } = obj`
                        // Do NOT recurse into `ap.left` (same span as `prop.key`), only walk `ap.right`!
                        if (prop.value != .null and self.tree.data(prop.value) == .assignment_pattern) {
                            const ap = self.tree.data(prop.value).assignment_pattern;
                            try self.visitNode(ap.right);
                        }
                    } else {
                        try self.handlePropertyKeyDestructure(prop.key, prop.computed);
                        try self.recursePattern(prop.value, restids, no_shadow, location_assigned);
                    }
                }
                if (op.rest != .null) {
                    const rest = self.tree.data(op.rest).binding_rest_element;
                    if (self.extractIdentName(rest.argument)) |name| {
                        if (no_shadow and std.mem.eql(u8, name, "location")) {
                            try self.changes.addTempVar(self.tree.span(rest.argument));
                            try restids.append(self.arena, self.config.templocid);
                            location_assigned.* = true;
                        } else {
                            try restids.append(self.arena, name);
                        }
                    } else {
                        try self.recursePattern(rest.argument, restids, no_shadow, location_assigned);
                    }
                }
            },
            .array_pattern => |ap| {
                for (self.tree.extra(ap.elements)) |elem| {
                    if (elem == .null) continue;
                    try self.recursePattern(elem, restids, no_shadow, location_assigned);
                }
                if (ap.rest != .null) {
                    const rest = self.tree.data(ap.rest).binding_rest_element;
                    try self.recursePattern(rest.argument, restids, no_shadow, location_assigned);
                }
            },
            else => {},
        }
    }

    fn handleVarDeclarator(
        self: *Visitor,
        decl: ast.VariableDeclaration,
        restids: *std.ArrayList([]const u8),
        location_assigned: *bool,
    ) anyerror!void {
        const no_shadow = decl.kind == .@"var";
        for (self.tree.extra(decl.declarators)) |dec_idx| {
            const dec = self.tree.data(dec_idx).variable_declarator;
            if (dec.init != .null) {
                try self.visitNode(dec.init);
            }
            try self.recursePattern(dec.id, restids, no_shadow, location_assigned);
        }
    }

    fn handleAssignmentTargetMember(self: *Visitor, target_idx: NodeIndex) anyerror!void {
        if (target_idx == .null) return;
        const m = switch (self.tree.data(target_idx)) {
            .member_expression => |me| me,
            else => return,
        };
        if (m.computed) {
            try self.handleComputedMemberExpression(m.property);
            try self.visitNode(m.object);
            try self.visitNode(m.property);
        } else {
            switch (self.tree.data(m.property)) {
                .identifier_name => |id| {
                    const name = self.tree.string(id.name);
                    if (isUnsafeGlobal(name)) {
                        try self.changes.addRewriteProperty(self.tree.span(m.property), name);
                    }
                    try self.visitNode(m.object);
                },
                .private_identifier => {
                    // `location.#p = x` — private field brand check throws TypeError before exposure
                },
                else => {
                    try self.visitNode(m.object);
                },
            }
        }
    }

    fn handleForInOf(self: *Visitor, left: NodeIndex, right: NodeIndex, body: NodeIndex) anyerror!void {
        var restids: std.ArrayList([]const u8) = .empty;
        var location_assigned = false;
        var declare_local_location = false;

        // unlike every other destructure, a for-in/of header is rewritten whether
        // or not `destructureRewrites` is on, as the Rust rewriter did: its
        // binding is assigned on every iteration, out of reach of the body
        if (left != .null) {
            switch (self.tree.data(left)) {
                .variable_declaration => |vd| {
                    try self.handleVarDeclarator(vd, &restids, &location_assigned);
                    declare_local_location = location_assigned;
                },
                .identifier_reference => |id| {
                    if (std.mem.eql(u8, self.tree.string(id.name), "location")) {
                        try self.changes.addTempVar(self.tree.span(left));
                        location_assigned = true;
                    }
                },
                .member_expression => {
                    try self.handleAssignmentTargetMember(left);
                },
                .object_pattern, .array_pattern => {
                    try self.recursePattern(left, &restids, true, &location_assigned);
                },
                else => {},
            }
        }

        try self.visitNode(right);
        try self.visitNode(body);

        if (location_assigned or restids.items.len > 0) {
            if (body != .null) {
                const body_span = self.tree.span(body);
                switch (self.tree.data(body)) {
                    .block_statement => {
                        try self.changes.addCleanFunction(
                            .{ .start = body_span.start + 1, .end = body_span.end - 1 },
                            restids.items,
                            false,
                            location_assigned,
                            false,
                            declare_local_location,
                        );
                    },
                    .break_statement,
                    .continue_statement,
                    .empty_statement,
                    .debugger_statement,
                    => {},
                    else => {
                        try self.changes.addCleanFunction(
                            body_span,
                            restids.items,
                            false,
                            location_assigned,
                            true,
                            declare_local_location,
                        );
                    },
                }
            }
        }
    }

    fn visitCallExpression(self: *Visitor, idx: NodeIndex, call: ast.CallExpression) anyerror!void {
        const call_span = self.tree.span(idx);
        const callee = call.callee;

        // Direct eval: `eval(...)` (non-optional, bare identifier)
        if (callee != .null and self.tree.data(callee) == .identifier_reference) {
            const id = self.tree.data(callee).identifier_reference;
            if (std.mem.eql(u8, self.tree.string(id.name), "eval") and !call.optional) {
                const callee_end = self.tree.span(callee).end;
                const open_paren = self.findOpenParenAfter(callee_end, call_span.end);
                try self.changes.addEval(.{ .start = open_paren + 1, .end = call_span.end - 1 });
                try self.visitNodeList(call.arguments);
                return;
            }
        }

        const split_mark = self.split_members.items.len;
        defer self.split_members.shrinkRetainingCapacity(split_mark);

        const should_stamp = switch (self.flags.incumbency) {
            .stamp => true,
            .lazystamp => self.namesPostMessage(callee),
            else => false,
        };

        if (should_stamp) {
            const args = self.argumentsSpan(call.arguments);
            const inner_callee = self.unwrapParens(callee);

            const MemberInfo = struct {
                object: NodeIndex,
                expression: Span,
                optional: bool,
                computed: bool,
                member_node: NodeIndex,
            };

            var member: ?MemberInfo = null;
            var throws = false;
            var is_private = false;

            if (inner_callee != .null) {
                switch (self.tree.data(inner_callee)) {
                    .member_expression => |m| {
                        if (!m.computed and self.tree.data(m.property) == .private_identifier) {
                            is_private = true;
                        } else {
                            member = .{
                                .object = m.object,
                                .expression = self.tree.span(m.property),
                                .optional = m.optional,
                                .computed = m.computed,
                                .member_node = inner_callee,
                            };
                        }
                    },
                    .chain_expression => |ch| {
                        if (ch.expression != .null) {
                            switch (self.tree.data(ch.expression)) {
                                .member_expression => |m| {
                                    if (!m.computed and self.tree.data(m.property) == .private_identifier) {
                                        is_private = true;
                                    } else {
                                        member = .{
                                            .object = m.object,
                                            .expression = self.tree.span(m.property),
                                            .optional = m.optional,
                                            .computed = m.computed,
                                            .member_node = ch.expression,
                                        };
                                        throws = !call.optional;
                                    }
                                },
                                else => {},
                            }
                        }
                    },
                    else => {},
                }
            }

            if (member) |mem| {
                const unwrapped_obj = self.unwrapParens(mem.object);
                if (unwrapped_obj != .null and self.tree.data(unwrapped_obj) == .super) {
                    try self.changes.addLiteralCallFn(
                        call_span,
                        args,
                        self.tree.span(callee),
                        .this_val,
                        call.optional,
                    );
                } else {
                    var guards: u32 = 0;
                    var link = self.unwrapParens(mem.object);
                    while (link != .null) {
                        switch (self.tree.data(link)) {
                            .member_expression => |lm| {
                                if (!lm.computed and self.tree.data(lm.property) == .private_identifier) break;
                                try self.split_members.append(self.arena, self.tree.span(link));
                                if (lm.optional or self.shortCircuitedCall(lm.object)) {
                                    const gap: Span = .{
                                        .start = self.tree.span(lm.object).end,
                                        .end = self.tree.span(lm.property).start,
                                    };
                                    try self.changes.addChainGuard(gap, lm.computed, throws);
                                    guards += 1;
                                }
                                link = self.unwrapParens(lm.object);
                            },
                            else => break,
                        }
                    }

                    try self.split_members.append(self.arena, self.tree.span(mem.member_node));
                    if (inner_callee != mem.member_node) {
                        try self.split_members.append(self.arena, self.tree.span(inner_callee));
                    }
                    try self.changes.addMemberCallFn(
                        call_span,
                        args,
                        self.tree.span(mem.object),
                        mem.expression,
                        mem.optional or self.shortCircuitedCall(mem.object),
                        mem.computed,
                        call.optional,
                        guards,
                        throws,
                    );
                }
            } else if (is_private) {
                // private field call: do not stamp
            } else if (inner_callee != .null and self.tree.data(inner_callee) == .super) {
                // super(): do not stamp
            } else if (self.with_depth > 0 and inner_callee != .null and self.tree.data(inner_callee) == .identifier_reference) {
                // bare f() inside `with`: receiver unknown statically
            } else {
                try self.changes.addLiteralCallFn(
                    call_span,
                    args,
                    self.tree.span(callee),
                    .undefined_val,
                    call.optional or self.shortCircuitedCall(callee),
                );
            }
        } else if (!call.optional and self.shortCircuitedCall(callee)) {
            const args = self.tree.extra(call.arguments);
            const end = if (args.len > 0) self.tree.span(args[0]).start else call_span.end - 1;
            try self.changes.addReplace(.{ .start = self.tree.span(callee).end, .end = end }, "?.(");
        }

        try self.visitNode(callee);
        try self.visitNodeList(call.arguments);
    }

    fn visitNode(self: *Visitor, idx: NodeIndex) anyerror!void {
        if (idx == .null) return;
        const data = self.tree.data(idx);
        const span = self.tree.span(idx);

        switch (data) {
            .identifier_reference => |id| {
                if (isUnsafeGlobal(self.tree.string(id.name))) {
                    try self.changes.addWrapFn(span, false);
                }
            },

            .new_expression => |n| {
                const callee_data = self.tree.data(n.callee);
                const needs_wrap_check = switch (callee_data) {
                    .member_expression, .identifier_reference => true,
                    else => false,
                };
                if (needs_wrap_check) {
                    const m = self.changes.mark();
                    try self.visitNode(n.callee);
                    if (self.changes.hasChangesSince(m)) {
                        try self.changes.addWrapNew(self.tree.span(n.callee));
                    }
                } else {
                    try self.visitNode(n.callee);
                }
                try self.visitNodeList(n.arguments);
            },

            .member_expression => |m| {
                if (!m.optional and !self.isSplitMember(span) and self.shortCircuitedCall(m.object)) {
                    const obj_end = self.tree.span(m.object).end;
                    const prop_start = self.tree.span(m.property).start;
                    const opener: []const u8 = if (m.computed) "?.[" else "?.";
                    try self.changes.addReplace(.{ .start = obj_end, .end = prop_start }, opener);
                }

                if (m.computed) {
                    try self.handleComputedMemberExpression(m.property);
                    try self.visitNode(m.object);
                    try self.visitNode(m.property);
                } else {
                    switch (self.tree.data(m.property)) {
                        .identifier_name => |id| {
                            const name = self.tree.string(id.name);
                            if (isUnsafeGlobal(name)) {
                                try self.changes.addRewriteProperty(self.tree.span(m.property), name);
                            }
                        },
                        else => {},
                    }
                    try self.visitNode(m.object);
                }
            },

            .with_statement => |w| {
                try self.visitNode(w.object);
                self.with_depth += 1;
                try self.visitNode(w.body);
                self.with_depth -= 1;
            },

            .debugger_statement => {
                try self.changes.addEmptyStatement(span);
            },

            .call_expression => |c| {
                try self.visitCallExpression(idx, c);
            },

            .import_declaration => |imp| {
                if (imp.source != .null) {
                    const s = self.tree.string(self.tree.data(imp.source).string_literal.value);
                    if (std.mem.findScalar(u8, s, ':') != null or
                        std.mem.startsWith(u8, s, "/") or
                        std.mem.startsWith(u8, s, "."))
                    {
                        try self.rewriteUrl(imp.source, true);
                    }
                }
            },

            .import_expression => |imp| {
                const open_paren = self.findOpenParenAfter(span.start + 6, span.end);
                try self.changes.addImportFn(.{ .start = span.start, .end = open_paren + 1 });
                try self.visitNode(imp.source);
                try self.visitNode(imp.options);
            },

            .export_all_declaration => |exp| {
                if (exp.source != .null) {
                    try self.rewriteUrl(exp.source, true);
                }
            },

            .export_named_declaration => |exp| {
                if (exp.source != .null) {
                    try self.rewriteUrl(exp.source, true);
                }
                if (exp.declaration != .null) {
                    try self.visitNode(exp.declaration);
                }
            },

            .export_default_declaration => |exp| {
                try self.visitNode(exp.declaration);
            },

            .meta_property => |mp| {
                if (mp.meta != .null) {
                    const meta_name = self.tree.string(self.tree.data(mp.meta).identifier_name.name);
                    if (std.mem.eql(u8, meta_name, "import")) {
                        try self.changes.addMetaFn(span);
                    }
                }
            },

            .try_statement => |ts| {
                if (ts.handler != .null) {
                    const h = self.tree.data(ts.handler).catch_clause;
                    const body_span = self.tree.span(h.body);
                    const body_stmts = self.tree.data(h.body).block_statement.body;

                    if (self.flags.capture_errors and h.param != .null) {
                        if (self.extractIdentName(h.param)) |ident| {
                            try self.changes.addScramErr(body_span.start + 1, ident);
                        }
                    }

                    if (!self.flags.destructure_rewrites) {
                        // the pattern's defaults and computed keys are still code
                        try self.visitNode(h.param);
                    } else if (h.param != .null) {
                        var restids: std.ArrayList([]const u8) = .empty;
                        var location_assigned = false;
                        try self.recursePattern(h.param, &restids, false, &location_assigned);

                        const stmts = self.tree.extra(body_stmts);
                        if ((restids.items.len > 0 or location_assigned) and stmts.len > 0) {
                            try self.changes.addCleanFunction(
                                self.tree.span(stmts[0]),
                                restids.items,
                                false,
                                location_assigned,
                                false,
                                false,
                            );
                        }
                    }

                    try self.visitStatements(body_stmts);
                }
                if (ts.finalizer != .null) {
                    try self.visitNode(ts.finalizer);
                }
                try self.visitNode(ts.block);
            },

            .object_expression => |obj| {
                for (self.tree.extra(obj.properties)) |prop_idx| {
                    if (prop_idx == .null) continue;
                    switch (self.tree.data(prop_idx)) {
                        .object_property => |p| {
                            if (p.shorthand and p.value != .null and
                                self.tree.data(p.value) == .identifier_reference)
                            {
                                const id = self.tree.data(p.value).identifier_reference;
                                const name = self.tree.string(id.name);
                                if (isUnsafeGlobal(name)) {
                                    try self.changes.addShorthandObj(self.tree.span(p.value), name);
                                    continue;
                                }
                            }
                            if (p.computed) {
                                try self.visitNode(p.key);
                            }
                            try self.visitNode(p.value);
                        },
                        else => try self.visitNode(prop_idx),
                    }
                }
            },

            .function => |f| {
                var restids: std.ArrayList([]const u8) = .empty;
                var location_assigned = false;

                if (f.params != .null) {
                    const fp = self.tree.data(f.params).formal_parameters;
                    if (self.flags.destructure_rewrites) {
                        for (self.tree.extra(fp.items)) |param_idx| {
                            const param = self.tree.data(param_idx).formal_parameter;
                            try self.recursePattern(param.pattern, &restids, false, &location_assigned);
                        }
                        if (fp.rest != .null) {
                            const r = self.tree.data(fp.rest).binding_rest_element;
                            try self.recursePattern(r.argument, &restids, false, &location_assigned);
                        }
                    } else {
                        try self.visitNode(f.params);
                    }
                }

                if (f.body != .null) {
                    try self.visitFunctionBody(f.body, false);
                    if (self.flags.destructure_rewrites and (restids.items.len > 0 or location_assigned)) {
                        const fb = self.tree.data(f.body).function_body;
                        const stmts = self.tree.extra(fb.body);
                        if (stmts.len > 0) {
                            const sp = self.tree.span(stmts[0]);
                            try self.changes.addCleanFunction(
                                .{ .start = sp.start, .end = sp.start },
                                restids.items,
                                false,
                                location_assigned,
                                false,
                                false,
                            );
                        }
                    }
                }
            },

            .arrow_function_expression => |af| {
                var restids: std.ArrayList([]const u8) = .empty;
                var location_assigned = false;

                if (af.params != .null) {
                    const fp = self.tree.data(af.params).formal_parameters;
                    if (self.flags.destructure_rewrites) {
                        for (self.tree.extra(fp.items)) |param_idx| {
                            const param = self.tree.data(param_idx).formal_parameter;
                            try self.recursePattern(param.pattern, &restids, false, &location_assigned);
                        }
                        if (fp.rest != .null) {
                            const r = self.tree.data(fp.rest).binding_rest_element;
                            try self.recursePattern(r.argument, &restids, false, &location_assigned);
                        }
                    } else {
                        try self.visitNode(af.params);
                    }
                }

                try self.visitFunctionBody(af.body, af.expression);

                if (self.flags.destructure_rewrites and (restids.items.len > 0 or location_assigned)) {
                    if (af.expression) {
                        try self.changes.addCleanFunction(
                            self.tree.span(af.body),
                            restids.items,
                            true,
                            location_assigned,
                            false,
                            false,
                        );
                    } else if (af.body != .null) {
                        const fb = self.tree.data(af.body).function_body;
                        const stmts = self.tree.extra(fb.body);
                        if (stmts.len > 0) {
                            const sp = self.tree.span(stmts[0]);
                            try self.changes.addCleanFunction(
                                .{ .start = sp.start, .end = sp.start },
                                restids.items,
                                false,
                                location_assigned,
                                false,
                                false,
                            );
                        }
                    }
                }
            },

            .for_statement => |fs| {
                if (fs.init != .null) {
                    if (self.flags.destructure_rewrites and self.tree.data(fs.init) == .variable_declaration) {
                        const vd = self.tree.data(fs.init).variable_declaration;
                        var restids: std.ArrayList([]const u8) = .empty;
                        var location_assigned = false;
                        try self.handleVarDeclarator(vd, &restids, &location_assigned);
                        if (location_assigned or restids.items.len > 0) {
                            try self.changes.addCleanVariableDeclaration(
                                self.tree.span(fs.init),
                                restids.items,
                                location_assigned,
                                location_assigned,
                            );
                        }
                    } else {
                        try self.visitNode(fs.init);
                    }
                }
                try self.visitNode(fs.@"test");
                try self.visitNode(fs.update);
                try self.visitNode(fs.body);
            },

            .for_of_statement => |fo| {
                try self.handleForInOf(fo.left, fo.right, fo.body);
            },

            .for_in_statement => |fi| {
                try self.handleForInOf(fi.left, fi.right, fi.body);
            },

            .variable_declaration => |vd| {
                if (!self.flags.destructure_rewrites) {
                    for (self.tree.extra(vd.declarators)) |dec_idx| {
                        const dec = self.tree.data(dec_idx).variable_declarator;
                        try self.visitNode(dec.id);
                        try self.visitNode(dec.init);
                    }
                    return;
                }

                var restids: std.ArrayList([]const u8) = .empty;
                var location_assigned = false;
                try self.handleVarDeclarator(vd, &restids, &location_assigned);

                if (location_assigned or restids.items.len > 0) {
                    const decls = self.tree.extra(vd.declarators);
                    if (vd.kind == .@"var" and decls.len > 0) {
                        // Inserting inside the `var` declarator list (before `;`) keeps
                        // single-statement `if (cond) var ...; else ...` and `export var` valid
                        // and prevents side-effect cleanup from running outside unbraced `if (false)`.
                        const last_end = self.tree.span(decls[decls.len - 1]).end;
                        try self.changes.addCleanVariableDeclaration(
                            .{ .start = span.start, .end = last_end },
                            restids.items,
                            location_assigned,
                            location_assigned,
                        );
                    } else {
                        try self.changes.addCleanFunction(
                            .{ .start = span.end, .end = span.end },
                            restids.items,
                            false,
                            location_assigned,
                            false,
                            location_assigned,
                        );
                    }
                }
            },

            .unary_expression => |u| {
                if (u.operator == .typeof and u.argument != .null and
                    self.tree.data(u.argument) == .identifier_reference)
                {
                    // `typeof location` must not throw ReferenceError on undeclared locals
                    return;
                }
                try self.visitNode(u.argument);
            },

            .update_expression => |u| {
                if (u.argument != .null and self.tree.data(u.argument) == .identifier_reference) {
                    // `$wrap(location)++` is invalid syntax
                    return;
                }
                try self.visitNode(u.argument);
            },

            .assignment_expression => |ae| {
                if (ae.left != .null) {
                    switch (self.tree.data(ae.left)) {
                        .identifier_reference => |id| {
                            const name = self.tree.string(id.name);
                            if (std.mem.eql(u8, name, "location")) {
                                try self.changes.addAssignment(
                                    span,
                                    name,
                                    self.tree.span(ae.right),
                                    ae.operator.toString(),
                                );
                            }
                        },
                        .member_expression => {
                            try self.handleAssignmentTargetMember(ae.left);
                        },
                        .object_pattern, .array_pattern => {
                            if (self.flags.destructure_rewrites) {
                                var restids: std.ArrayList([]const u8) = .empty;
                                var location_assigned = false;
                                try self.recursePattern(ae.left, &restids, true, &location_assigned);
                                if (restids.items.len > 0 or location_assigned) {
                                    try self.changes.addWrapObjectAssignment(
                                        span,
                                        restids.items,
                                        location_assigned,
                                    );
                                }
                            }
                        },
                        else => {},
                    }
                }
                try self.visitNode(ae.right);
            },

            // Standard recursive traversal for all remaining AST nodes
            .program => |p| try self.visitStatements(p.body),
            .block_statement => |b| try self.visitStatements(b.body),
            .function_body => try self.visitFunctionBody(idx, false),
            .static_block => |sb| try self.visitStatements(sb.body),
            .expression_statement => |e| try self.visitNode(e.expression),
            .parenthesized_expression => |p| try self.visitNode(p.expression),
            .sequence_expression => |s| try self.visitNodeList(s.expressions),
            .binary_expression => |b| {
                try self.visitNode(b.left);
                try self.visitNode(b.right);
            },
            .logical_expression => |l| {
                try self.visitNode(l.left);
                try self.visitNode(l.right);
            },
            .conditional_expression => |c| {
                try self.visitNode(c.@"test");
                try self.visitNode(c.consequent);
                try self.visitNode(c.alternate);
            },
            .array_expression => |a| try self.visitNodeList(a.elements),
            .spread_element => |s| try self.visitNode(s.argument),
            .chain_expression => |ch| try self.visitNode(ch.expression),
            .tagged_template_expression => |tt| {
                try self.visitNode(tt.tag);
                try self.visitNode(tt.quasi);
            },
            .template_literal => |tl| try self.visitNodeList(tl.expressions),
            .await_expression => |a| try self.visitNode(a.argument),
            .yield_expression => |y| try self.visitNode(y.argument),
            .decorator => |d| try self.visitNode(d.expression),
            .class => |c| {
                try self.visitNodeList(c.decorators);
                try self.visitNode(c.super_class);
                try self.visitNode(c.body);
            },
            .class_body => |cb| try self.visitNodeList(cb.body),
            .method_definition => |md| {
                try self.visitNodeList(md.decorators);
                if (md.computed) try self.visitNode(md.key);
                try self.visitNode(md.value);
            },
            .property_definition => |pd| {
                try self.visitNodeList(pd.decorators);
                if (pd.computed) try self.visitNode(pd.key);
                try self.visitNode(pd.value);
            },
            .if_statement => |i| {
                try self.visitNode(i.@"test");
                try self.visitNode(i.consequent);
                try self.visitNode(i.alternate);
            },
            .switch_statement => |sw| {
                try self.visitNode(sw.discriminant);
                try self.visitNodeList(sw.cases);
            },
            .switch_case => |sc| {
                try self.visitNode(sc.@"test");
                try self.visitStatements(sc.consequent);
            },
            .while_statement => |w| {
                try self.visitNode(w.@"test");
                try self.visitNode(w.body);
            },
            .do_while_statement => |dw| {
                try self.visitNode(dw.body);
                try self.visitNode(dw.@"test");
            },
            .labeled_statement => |ls| try self.visitNode(ls.body),
            .return_statement => |r| try self.visitNode(r.argument),
            .throw_statement => |t| try self.visitNode(t.argument),
            .formal_parameters => |fp| {
                try self.visitNodeList(fp.items);
                try self.visitNode(fp.rest);
            },
            .formal_parameter => |fp| try self.visitNode(fp.pattern),
            .assignment_pattern => |ap| {
                try self.visitNode(ap.left);
                try self.visitNode(ap.right);
            },
            .binding_rest_element => |br| try self.visitNode(br.argument),
            .array_pattern => |ap| {
                try self.visitNodeList(ap.elements);
                try self.visitNode(ap.rest);
            },
            .object_pattern => |op| {
                try self.visitNodeList(op.properties);
                try self.visitNode(op.rest);
            },
            .binding_property => |bp| {
                if (bp.computed) try self.visitNode(bp.key);
                try self.visitNode(bp.value);
            },

            // Leaves / non-runtime nodes
            else => {},
        }
    }
};
