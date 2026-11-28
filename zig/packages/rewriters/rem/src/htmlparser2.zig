//! Streaming HTML/XML tokenizer and parser with full htmlparser2 + ScramJet V3
//! feature parity (chunked streaming, pause/resume, foreign SVG/MathML context,
//! scripting-controlled <noscript>, RCDATA/RAWTEXT/PLAINTEXT, implied closes,
//! entity decoding, and byte-exact event offsets).

const std = @import("std");
const entities = @import("entities.zig");
const dom_tree = @import("dom_tree.zig");
const serializer = @import("serializer.zig");
const Attr = dom_tree.Attr;

pub const ForeignContext = enum(u2) {
    html = 0,
    svg = 1,
    math = 2,
};

pub const QuoteStyle = enum(u2) {
    none = 0,
    unquoted = 1,
    single = 2,
    double = 3,
};

pub const ParserOptions = struct {
    xml_mode: bool = false,
    decode_entities: bool = true,
    lower_case_tags: ?bool = null,
    lower_case_attribute_names: ?bool = null,
    recognize_cdata: ?bool = null,
    recognize_self_closing: ?bool = null,
    starting_foreign_context: ForeignContext = .html,
    scripting_enabled: bool = true,
};

const TokState = enum {
    text,
    before_tag_name,
    in_tag_name,
    in_self_closing_tag,
    before_closing_tag_name,
    in_closing_tag_name,
    after_closing_tag_name,
    before_attr_name,
    in_attr_name,
    after_attr_name,
    before_attr_value,
    in_attr_val_dq,
    in_attr_val_sq,
    in_attr_val_nq,
    before_decl,
    in_decl,
    in_pi,
    before_comment,
    cdata_seq,
    decl_seq,
    in_special_comment,
    in_comment_like,
    special_start_seq,
    in_special_tag,
    in_plain_text,
    in_entity,
};

const SeqKind = enum {
    none,
    cdata_end,
    comment_end,
    doctype,
    iframe_end,
    noembed_end,
    noscript_end,
    noframes_end,
    plaintext,
    script_end,
    style_end,
    title_end,
    textarea_end,
    xmp_end,

    fn bytes(self: SeqKind) []const u8 {
        return switch (self) {
            .none => "",
            .cdata_end => "]]>",
            .comment_end => "--!>",
            .doctype => "doctype",
            .iframe_end => "</iframe",
            .noembed_end => "</noembed",
            .noscript_end => "</noscript",
            .noframes_end => "</noframes",
            .plaintext => "</plaintext",
            .script_end => "</script",
            .style_end => "</style",
            .title_end => "</title",
            .textarea_end => "</textarea",
            .xmp_end => "</xmp",
        };
    }

    fn isRcdata(self: SeqKind) bool {
        return self == .title_end or self == .textarea_end;
    }
};

const CDATA_PREFIX = "CDATA[";

fn isWs(b: u8) bool {
    return b == ' ' or b == '\n' or b == '\t' or b == 0x0C or b == '\r';
}

fn isTagBreak(b: u8) bool {
    return b == '/' or b == '>' or isWs(b);
}

fn isAlpha(b: u8) bool {
    return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z');
}

fn specialStartFor(lower: u8) SeqKind {
    return switch (lower) {
        'i' => .iframe_end,
        'n' => .noembed_end,
        'p' => .plaintext,
        's' => .script_end,
        't' => .title_end,
        'x' => .xmp_end,
        else => .none,
    };
}

fn impliesCloseCheck(opening: []const u8, top_of_stack: []const u8) bool {
    const Group = enum { p_only, heading, form_ctrl, table_sec, ddt, rtp, tr_set, th_only, td_set, body_set, same, optgroup_set };
    const map = std.StaticStringMap(Group).initComptime(.{
        .{ "p", .p_only },
        .{ "address", .p_only },
        .{ "article", .p_only },
        .{ "aside", .p_only },
        .{ "blockquote", .p_only },
        .{ "details", .p_only },
        .{ "div", .p_only },
        .{ "dl", .p_only },
        .{ "fieldset", .p_only },
        .{ "figcaption", .p_only },
        .{ "figure", .p_only },
        .{ "footer", .p_only },
        .{ "form", .p_only },
        .{ "header", .p_only },
        .{ "hr", .p_only },
        .{ "main", .p_only },
        .{ "nav", .p_only },
        .{ "ol", .p_only },
        .{ "pre", .p_only },
        .{ "section", .p_only },
        .{ "table", .p_only },
        .{ "ul", .p_only },
        .{ "h1", .heading },
        .{ "h2", .heading },
        .{ "h3", .heading },
        .{ "h4", .heading },
        .{ "h5", .heading },
        .{ "h6", .heading },
        .{ "select", .form_ctrl },
        .{ "input", .form_ctrl },
        .{ "output", .form_ctrl },
        .{ "button", .form_ctrl },
        .{ "datalist", .form_ctrl },
        .{ "textarea", .form_ctrl },
        .{ "tbody", .table_sec },
        .{ "tfoot", .table_sec },
        .{ "dd", .ddt },
        .{ "dt", .ddt },
        .{ "rt", .rtp },
        .{ "rp", .rtp },
        .{ "tr", .tr_set },
        .{ "th", .th_only },
        .{ "td", .td_set },
        .{ "body", .body_set },
        .{ "a", .same },
        .{ "li", .same },
        .{ "option", .same },
        .{ "optgroup", .optgroup_set },
    });

    const grp = map.get(opening) orelse return false;
    return switch (grp) {
        .p_only => std.mem.eql(u8, top_of_stack, "p"),
        .same => std.mem.eql(u8, top_of_stack, opening),
        .th_only => std.mem.eql(u8, top_of_stack, "th"),
        .tr_set => std.mem.eql(u8, top_of_stack, "tr") or std.mem.eql(u8, top_of_stack, "th") or std.mem.eql(u8, top_of_stack, "td"),
        .td_set => std.mem.eql(u8, top_of_stack, "thead") or std.mem.eql(u8, top_of_stack, "th") or std.mem.eql(u8, top_of_stack, "td"),
        .body_set => std.mem.eql(u8, top_of_stack, "head") or std.mem.eql(u8, top_of_stack, "link") or std.mem.eql(u8, top_of_stack, "script"),
        .table_sec => std.mem.eql(u8, top_of_stack, "thead") or std.mem.eql(u8, top_of_stack, "tbody"),
        .ddt => std.mem.eql(u8, top_of_stack, "dd") or std.mem.eql(u8, top_of_stack, "dt"),
        .rtp => std.mem.eql(u8, top_of_stack, "rt") or std.mem.eql(u8, top_of_stack, "rp"),
        .optgroup_set => std.mem.eql(u8, top_of_stack, "optgroup") or std.mem.eql(u8, top_of_stack, "option"),
        .heading => std.mem.eql(u8, top_of_stack, "p") or
            (top_of_stack.len == 2 and top_of_stack[0] == 'h' and top_of_stack[1] >= '1' and top_of_stack[1] <= '6'),
        .form_ctrl => std.mem.eql(u8, top_of_stack, "input") or
            std.mem.eql(u8, top_of_stack, "option") or
            std.mem.eql(u8, top_of_stack, "optgroup") or
            std.mem.eql(u8, top_of_stack, "select") or
            std.mem.eql(u8, top_of_stack, "button") or
            std.mem.eql(u8, top_of_stack, "datalist") or
            std.mem.eql(u8, top_of_stack, "textarea"),
    };
}

/// Streaming HTML/XML parser driving any handler implementing `DomBuilder`-style hooks
/// (optional hooks supported via `@hasDecl` so custom event recorders also work).
pub const StreamParser = struct {
    alloc: std.mem.Allocator,
    opts: ParserOptions,
    html_mode: bool,
    lower_tags: bool,
    lower_attrs: bool,
    recognize_self_closing: bool,
    recognize_cdata: bool,

    // Tokenizer state
    state: TokState = .text,
    base_state: TokState = .text,
    cur_seq: SeqKind = .none,
    seq_idx: usize = 0,
    is_special: bool = false,
    running: bool = true,
    ended: bool = false,

    // Rolling chunk storage (supports multi-chunk slices & pause/resume)
    chunks: std.ArrayList([]u8) = .empty,
    write_idx: usize = 0,
    buf_offset: usize = 0,
    cur_chunk: []const u8 = "",
    cur_chunk_offset: usize = 0,
    idx: usize = 0,
    section_start: isize = 0,
    entity_start: usize = 0,
    entity_dec: entities.StreamDecoder,

    // Parser state
    start_index: usize = 0,
    end_index: usize = 0,
    open_tag_start: usize = 0,
    tag_name: std.ArrayList(u8) = .empty,
    has_active_tag: bool = false,
    attr_name: std.ArrayList(u8) = .empty,
    attr_val: std.ArrayList(u8) = .empty,
    pending_attrs: std.ArrayList(Attr) = .empty,
    open_stack: std.ArrayList([]u8) = .empty,
    foreign_stack: std.ArrayList(ForeignContext) = .empty,
    scratch: std.ArrayList(u8) = .empty,

    pub fn init(alloc: std.mem.Allocator, opts: ParserOptions) StreamParser {
        const html_mode = !opts.xml_mode;
        return .{
            .alloc = alloc,
            .opts = opts,
            .html_mode = html_mode,
            .lower_tags = opts.lower_case_tags orelse html_mode,
            .lower_attrs = opts.lower_case_attribute_names orelse html_mode,
            .recognize_self_closing = opts.recognize_self_closing orelse !html_mode,
            .recognize_cdata = opts.recognize_cdata orelse opts.xml_mode,
            .entity_dec = entities.StreamDecoder.init(opts.xml_mode),
        };
    }

    pub fn deinit(self: *StreamParser) void {
        self.clearBuffers();
        self.chunks.deinit(self.alloc);
        self.tag_name.deinit(self.alloc);
        self.attr_name.deinit(self.alloc);
        self.attr_val.deinit(self.alloc);
        self.clearPendingAttrs();
        self.pending_attrs.deinit(self.alloc);
        self.clearOpenStack();
        self.open_stack.deinit(self.alloc);
        self.foreign_stack.deinit(self.alloc);
        self.scratch.deinit(self.alloc);
    }

    fn clearBuffers(self: *StreamParser) void {
        for (self.chunks.items) |c| self.alloc.free(c);
        self.chunks.clearRetainingCapacity();
    }

    fn clearPendingAttrs(self: *StreamParser) void {
        for (self.pending_attrs.items) |a| {
            self.alloc.free(a.name);
            self.alloc.free(a.value);
        }
        self.pending_attrs.clearRetainingCapacity();
    }

    fn clearOpenStack(self: *StreamParser) void {
        for (self.open_stack.items) |name| self.alloc.free(name);
        self.open_stack.clearRetainingCapacity();
    }

    fn ensureForeignInit(self: *StreamParser) !void {
        if (self.foreign_stack.items.len == 0) {
            try self.foreign_stack.append(self.alloc, self.opts.starting_foreign_context);
        }
    }

    pub fn reset(self: *StreamParser, handler: anytype) !void {
        if (@hasDecl(@TypeOf(handler.*), "onReset")) {
            try handler.onReset();
        }
        self.state = .text;
        self.base_state = .text;
        self.cur_seq = .none;
        self.seq_idx = 0;
        self.is_special = false;
        self.running = true;
        self.ended = false;
        self.clearBuffers();
        self.write_idx = 0;
        self.buf_offset = 0;
        self.cur_chunk = "";
        self.cur_chunk_offset = 0;
        self.idx = 0;
        self.section_start = 0;
        self.entity_start = 0;
        self.start_index = 0;
        self.end_index = 0;
        self.open_tag_start = 0;
        self.tag_name.clearRetainingCapacity();
        self.has_active_tag = false;
        self.attr_name.clearRetainingCapacity();
        self.attr_val.clearRetainingCapacity();
        self.clearPendingAttrs();
        self.clearOpenStack();
        self.foreign_stack.clearRetainingCapacity();
        try self.foreign_stack.append(self.alloc, self.opts.starting_foreign_context);
    }

    pub fn pause(self: *StreamParser) void {
        self.running = false;
    }

    pub fn resumeStream(self: *StreamParser, handler: anytype) !void {
        try self.ensureForeignInit();
        self.running = true;
        if (self.idx < self.cur_chunk_offset + self.cur_chunk.len) {
            try self.runLoop(handler);
        }
        while (self.running and self.write_idx < self.chunks.items.len) {
            const next_chunk = self.chunks.items[self.write_idx];
            self.write_idx += 1;
            self.cur_chunk_offset += self.cur_chunk.len;
            self.cur_chunk = next_chunk;
            try self.runLoop(handler);
        }
        if (self.running and self.ended) {
            try self.finish(handler);
        }
    }

    pub fn write(self: *StreamParser, chunk: []const u8, handler: anytype) !void {
        if (self.ended) return error.WriteAfterEnd;
        try self.ensureForeignInit();
        const copy = try self.alloc.dupe(u8, chunk);
        try self.chunks.append(self.alloc, copy);
        if (self.running) {
            self.cur_chunk_offset += self.cur_chunk.len;
            self.cur_chunk = copy;
            self.write_idx += 1;
            try self.runLoop(handler);
        }
    }

    pub fn end(self: *StreamParser, handler: anytype) !void {
        if (self.ended) return error.EndAfterEnd;
        try self.ensureForeignInit();
        self.ended = true;
        if (self.running) {
            try self.finish(handler);
        }
    }

    fn isInForeignContext(self: *const StreamParser) bool {
        if (self.foreign_stack.items.len == 0) return self.opts.starting_foreign_context != .html;
        return self.foreign_stack.items[self.foreign_stack.items.len - 1] != .html;
    }

    fn currentForeign(self: *const StreamParser) ForeignContext {
        if (self.foreign_stack.items.len == 0) return self.opts.starting_foreign_context;
        return self.foreign_stack.items[self.foreign_stack.items.len - 1];
    }

    fn isVoidElement(self: *const StreamParser, name: []const u8) bool {
        return self.html_mode and serializer.html_void_tags.has(name);
    }

    fn isTagStartChar(self: *const StreamParser, b: u8) bool {
        return if (self.opts.xml_mode) !isTagBreak(b) else isAlpha(b);
    }

    /// Reads bytes spanning `[start, end_pos)` across buffered chunks into `self.scratch`.
    fn sliceRange(self: *StreamParser, start: usize, end_pos: usize) ![]const u8 {
        if (start >= end_pos) return "";

        while (self.chunks.items.len > 0 and start >= self.buf_offset + self.chunks.items[0].len) {
            const first = self.chunks.orderedRemove(0);
            self.buf_offset += first.len;
            self.write_idx -|= 1;
            // Don't free cur_chunk while still scanning it; instead only shift chunks strictly before cur_chunk_offset
            if (first.ptr == self.cur_chunk.ptr) {
                self.cur_chunk = "";
            }
            self.alloc.free(first);
        }

        if (self.chunks.items.len == 0) return "";
        const c0 = self.chunks.items[0];
        const rel_start = start - self.buf_offset;
        if (end_pos <= self.buf_offset + c0.len) {
            return c0[rel_start .. end_pos - self.buf_offset];
        }

        self.scratch.clearRetainingCapacity();
        try self.scratch.appendSlice(self.alloc, c0[rel_start..]);
        var pos = self.buf_offset + c0.len;
        var ci: usize = 1;
        while (pos < end_pos and ci < self.chunks.items.len) : (ci += 1) {
            const c = self.chunks.items[ci];
            const take = @min(c.len, end_pos - pos);
            try self.scratch.appendSlice(self.alloc, c[0..take]);
            pos += take;
        }
        return self.scratch.items;
    }

    fn fastForwardTo(self: *StreamParser, target: u8) bool {
        const limit = self.cur_chunk_offset + self.cur_chunk.len;
        const next_pos = self.idx + 1;
        if (next_pos >= limit) {
            self.idx = limit -| 1;
            return false;
        }
        const rel = next_pos - self.cur_chunk_offset;
        if (std.mem.findScalarPos(u8, self.cur_chunk, rel, target)) |found| {
            self.idx = self.cur_chunk_offset + found;
            return true;
        }
        self.idx = limit - 1;
        return false;
    }

    fn enterTagBody(self: *StreamParser) void {
        if (self.cur_seq == .plaintext) {
            self.cur_seq = .none;
            self.state = .in_plain_text;
        } else if (self.is_special) {
            self.state = .in_special_tag;
            self.seq_idx = 0;
        } else {
            self.state = .text;
        }
    }

    fn startEntity(self: *StreamParser) void {
        self.base_state = self.state;
        self.state = .in_entity;
        self.entity_start = self.idx;
        const mode: entities.Mode = if (self.opts.xml_mode)
            .xml_strict
        else if (self.base_state == .text or self.base_state == .in_special_tag)
            .html_text
        else
            .html_attr;
        self.entity_dec.begin(mode);
    }

    fn runLoop(self: *StreamParser, handler: anytype) !void {
        const limit = self.cur_chunk_offset + self.cur_chunk.len;
        while (self.idx < limit and self.running) {
            const c = self.cur_chunk[self.idx - self.cur_chunk_offset];
            switch (self.state) {
                .text => try self.onStateText(c, handler),
                .in_plain_text => {
                    self.idx = limit - 1;
                },
                .special_start_seq => try self.onStateSpecialStart(c, handler),
                .in_special_tag => try self.onStateInSpecialTag(c, handler),
                .cdata_seq => try self.onStateCdataSeq(c, handler),
                .decl_seq => try self.onStateDeclSeq(c, handler),
                .in_attr_val_dq => try self.onStateAttrQuoted(c, '"', handler),
                .in_attr_val_sq => try self.onStateAttrQuoted(c, '\'', handler),
                .in_attr_val_nq => try self.onStateAttrUnquoted(c, handler),
                .in_attr_name => try self.onStateAttrName(c, handler),
                .in_comment_like => try self.onStateCommentLike(c, handler),
                .in_special_comment => try self.onStateSpecialComment(c, handler),
                .before_attr_name => try self.onStateBeforeAttrName(c, handler),
                .in_tag_name => try self.onStateInTagName(c, handler),
                .in_closing_tag_name => try self.onStateInClosingTagName(c, handler),
                .before_tag_name => try self.onStateBeforeTagName(c, handler),
                .after_attr_name => try self.onStateAfterAttrName(c, handler),
                .before_attr_value => try self.onStateBeforeAttrValue(c, handler),
                .before_closing_tag_name => self.onStateBeforeClosingTagName(c),
                .after_closing_tag_name => self.onStateAfterClosingTagName(c),
                .in_self_closing_tag => try self.onStateSelfClosing(c, handler),
                .in_decl => try self.onStateInDecl(c, handler),
                .before_decl => try self.onStateBeforeDecl(c, handler),
                .before_comment => try self.onStateBeforeComment(c, handler),
                .in_pi => try self.onStateInPi(c, handler),
                .in_entity => try self.onStateEntity(handler),
            }
            self.idx += 1;
        }
        try self.flushChunkTail(handler);
    }

    fn flushChunkTail(self: *StreamParser, handler: anytype) !void {
        if (!self.running or self.section_start < 0) return;
        const sec: usize = @intCast(self.section_start);
        if (sec == self.idx) return;
        if (self.state == .text or self.state == .in_plain_text or (self.state == .in_special_tag and self.seq_idx == 0)) {
            try self.emitTextRange(sec, self.idx, handler);
            self.section_start = @intCast(self.idx);
        } else if (self.state == .in_attr_val_dq or self.state == .in_attr_val_sq or self.state == .in_attr_val_nq) {
            try self.appendAttrData(sec, self.idx);
            self.section_start = @intCast(self.idx);
        }
    }

    fn finish(self: *StreamParser, handler: anytype) !void {
        if (self.state == .in_entity) {
            const consumed = self.entity_dec.flushEof();
            if (consumed > 0) {
                try self.emitDecodedEntity(self.entity_dec.output, handler);
            }
            self.state = self.base_state;
        }

        const end_pos = self.cur_chunk_offset + self.cur_chunk.len;
        const handled_comment = blk: {
            if (self.state != .in_comment_like) break :blk false;
            const sec: usize = if (self.section_start >= 0) @intCast(self.section_start) else end_pos;
            if (self.cur_seq == .cdata_end) {
                if (self.opts.xml_mode) {
                    if (sec < end_pos) try self.emitCdata(sec, end_pos, 0, handler);
                } else {
                    const cdata_start = sec -| (CDATA_PREFIX.len + 1);
                    try self.emitCommentRange(cdata_start, end_pos, 0, handler);
                }
            } else {
                const trim = if (self.opts.xml_mode) 0 else @min(self.seq_idx, SeqKind.comment_end.bytes().len - 1);
                try self.emitCommentRange(sec, end_pos, trim, handler);
            }
            break :blk true;
        };

        const handled_decl = if (handled_comment) true else blk: {
            const sec: usize = if (self.section_start >= 0) @intCast(self.section_start) else end_pos;
            if (self.opts.xml_mode) {
                switch (self.state) {
                    .in_special_comment, .before_comment, .cdata_seq, .decl_seq, .in_decl => {
                        try self.emitTextRange(sec, end_pos, handler);
                        break :blk true;
                    },
                    else => break :blk false,
                }
            }
            switch (self.state) {
                .before_decl, .in_special_comment, .before_comment, .cdata_seq => {
                    try self.emitCommentRange(sec, end_pos, 0, handler);
                    break :blk true;
                },
                .decl_seq => {
                    if (self.seq_idx != SeqKind.doctype.bytes().len) {
                        try self.emitCommentRange(sec, end_pos, 0, handler);
                    }
                    break :blk true;
                },
                .in_decl => break :blk true,
                else => break :blk false,
            }
        };

        if (!handled_decl and self.section_start >= 0) {
            const sec: usize = @intCast(self.section_start);
            if (sec < end_pos) {
                switch (self.state) {
                    .in_tag_name,
                    .before_attr_name,
                    .before_attr_value,
                    .after_attr_name,
                    .in_attr_name,
                    .in_attr_val_sq,
                    .in_attr_val_dq,
                    .in_attr_val_nq,
                    .in_closing_tag_name,
                    => {},
                    else => try self.emitTextRange(sec, end_pos, handler),
                }
            }
        }

        // Close any still-open elements in reverse order
        self.end_index = self.start_index;
        while (self.open_stack.items.len > 0) {
            const name = self.open_stack.pop().?;
            defer self.alloc.free(name);
            self.callCloseTag(name, true, handler);
        }
        if (@hasDecl(@TypeOf(handler.*), "onEnd")) {
            handler.onEnd();
        }
    }

    // --- Tokenizer states ---

    fn onStateText(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '<' or (!self.opts.decode_entities and self.fastForwardTo('<'))) {
            if (self.section_start >= 0) {
                const sec: usize = @intCast(self.section_start);
                if (self.idx > sec) {
                    try self.emitTextRange(sec, self.idx, handler);
                }
            }
            self.state = .before_tag_name;
            self.section_start = @intCast(self.idx);
        } else if (self.opts.decode_entities and c == '&') {
            self.startEntity();
        }
    }

    fn onStateSpecialStart(self: *StreamParser, c: u8, handler: anytype) !void {
        const lower = c | 0x20;
        const seq = self.cur_seq.bytes();
        if (self.seq_idx < seq.len) {
            if (lower == seq[self.seq_idx]) {
                self.seq_idx += 1;
                return;
            }
            if (self.seq_idx == 3) {
                if (self.cur_seq == .script_end and lower == SeqKind.style_end.bytes()[3]) {
                    self.cur_seq = .style_end;
                    self.seq_idx = 4;
                    return;
                }
                if (self.cur_seq == .title_end and lower == SeqKind.textarea_end.bytes()[3]) {
                    self.cur_seq = .textarea_end;
                    self.seq_idx = 4;
                    return;
                }
            } else if (self.seq_idx == 4 and self.cur_seq == .noembed_end) {
                if (lower == SeqKind.noframes_end.bytes()[4]) {
                    self.cur_seq = .noframes_end;
                    self.seq_idx = 5;
                    return;
                }
                if (lower == SeqKind.noscript_end.bytes()[4] and self.opts.scripting_enabled) {
                    self.cur_seq = .noscript_end;
                    self.seq_idx = 5;
                    return;
                }
            }
        } else if (isTagBreak(c)) {
            self.seq_idx = 0;
            self.state = .in_tag_name;
            try self.onStateInTagName(c, handler);
            return;
        }

        self.is_special = false;
        self.cur_seq = .none;
        self.seq_idx = 0;
        self.state = .in_tag_name;
        try self.onStateInTagName(c, handler);
    }

    fn onStateInSpecialTag(self: *StreamParser, c: u8, handler: anytype) !void {
        const seq = self.cur_seq.bytes();
        if (self.seq_idx == seq.len) {
            if (isTagBreak(c)) {
                const end_of_text = self.idx - seq.len;
                if (self.section_start >= 0) {
                    const sec: usize = @intCast(self.section_start);
                    if (sec < end_of_text) {
                        const saved = self.idx;
                        self.idx = end_of_text;
                        try self.emitTextRange(sec, end_of_text, handler);
                        self.idx = saved;
                    }
                }
                self.is_special = false;
                self.section_start = @intCast(end_of_text + 2);
                try self.onStateInClosingTagName(c, handler);
                return;
            }
            self.seq_idx = 0;
        }

        if ((c | 0x20) == seq[self.seq_idx]) {
            self.seq_idx += 1;
        } else if (self.seq_idx == 0) {
            if (self.cur_seq.isRcdata()) {
                if (self.opts.decode_entities and c == '&') self.startEntity();
            } else if (self.fastForwardTo('<')) {
                self.seq_idx = 1;
            }
        } else {
            self.seq_idx = if (c == '<') 1 else 0;
        }
    }

    fn onStateBeforeTagName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '!') {
            self.state = .before_decl;
            self.section_start = @intCast(self.idx + 1);
        } else if (c == '?') {
            if (self.opts.xml_mode) {
                self.state = .in_pi;
                self.seq_idx = 0;
                self.section_start = @intCast(self.idx + 1);
            } else {
                self.state = .in_special_comment;
                self.section_start = @intCast(self.idx);
            }
        } else if (self.isTagStartChar(c)) {
            self.section_start = @intCast(self.idx);
            const spec = if (self.opts.xml_mode or self.isInForeignContext())
                SeqKind.none
            else
                specialStartFor(c | 0x20);
            if (spec == .none) {
                self.state = .in_tag_name;
            } else {
                self.is_special = true;
                self.cur_seq = spec;
                self.seq_idx = 3;
                self.state = .special_start_seq;
            }
        } else if (c == '/') {
            self.state = .before_closing_tag_name;
        } else {
            self.state = .text;
            try self.onStateText(c, handler);
        }
    }

    fn onStateInTagName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (isTagBreak(c)) {
            const sec: usize = @intCast(self.section_start);
            try self.handleOpenTagName(sec, self.idx, handler);
            self.section_start = -1;
            self.state = .before_attr_name;
            try self.onStateBeforeAttrName(c, handler);
        }
    }

    fn onStateBeforeClosingTagName(self: *StreamParser, c: u8) void {
        if (isWs(c)) {
            if (!self.opts.xml_mode) {
                self.state = .in_special_comment;
                self.section_start = @intCast(self.idx);
            }
        } else if (c == '>') {
            self.state = .text;
            if (!self.opts.xml_mode) self.section_start = @intCast(self.idx + 1);
        } else {
            self.state = if (self.isTagStartChar(c)) .in_closing_tag_name else .in_special_comment;
            self.section_start = @intCast(self.idx);
        }
    }

    fn onStateInClosingTagName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (isTagBreak(c)) {
            const sec: usize = @intCast(self.section_start);
            try self.handleCloseTag(sec, self.idx, handler);
            self.section_start = -1;
            self.state = .after_closing_tag_name;
            self.onStateAfterClosingTagName(c);
        }
    }

    fn onStateAfterClosingTagName(self: *StreamParser, c: u8) void {
        if (c == '>' or self.fastForwardTo('>')) {
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        }
    }

    fn onStateBeforeAttrName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '>') {
            try self.handleOpenTagEnd(self.idx, handler);
            self.enterTagBody();
            self.section_start = @intCast(self.idx + 1);
        } else if (c == '/') {
            self.state = .in_self_closing_tag;
        } else if (!isWs(c)) {
            self.state = .in_attr_name;
            self.section_start = @intCast(self.idx);
        }
    }

    fn onStateSelfClosing(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '>') {
            try self.handleSelfClosingTag(self.idx, handler);
            self.section_start = @intCast(self.idx + 1);
            if (!self.recognize_self_closing) {
                self.enterTagBody();
                return;
            }
            self.state = .text;
            self.is_special = false;
            self.cur_seq = .none;
        } else if (!isWs(c)) {
            self.state = .before_attr_name;
            try self.onStateBeforeAttrName(c, handler);
        }
    }

    fn onStateAttrName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '=' or isTagBreak(c)) {
            const sec: usize = @intCast(self.section_start);
            try self.handleAttrName(sec, self.idx);
            self.section_start = @intCast(self.idx);
            self.state = .after_attr_name;
            try self.onStateAfterAttrName(c, handler);
        }
    }

    fn onStateAfterAttrName(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '=') {
            self.state = .before_attr_value;
        } else if (c == '/' or c == '>') {
            const sec: usize = @intCast(self.section_start);
            try self.handleAttrEnd(.none, sec, handler);
            self.section_start = -1;
            self.state = .before_attr_name;
            try self.onStateBeforeAttrName(c, handler);
        } else if (!isWs(c)) {
            const sec: usize = @intCast(self.section_start);
            try self.handleAttrEnd(.none, sec, handler);
            self.state = .in_attr_name;
            self.section_start = @intCast(self.idx);
        }
    }

    fn onStateBeforeAttrValue(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '"') {
            self.state = .in_attr_val_dq;
            self.section_start = @intCast(self.idx + 1);
        } else if (c == '\'') {
            self.state = .in_attr_val_sq;
            self.section_start = @intCast(self.idx + 1);
        } else if (!isWs(c)) {
            self.section_start = @intCast(self.idx);
            self.state = .in_attr_val_nq;
            try self.onStateAttrUnquoted(c, handler);
        }
    }

    fn onStateAttrQuoted(self: *StreamParser, c: u8, quote: u8, handler: anytype) !void {
        if (c == quote or (!self.opts.decode_entities and self.fastForwardTo(quote))) {
            const sec: usize = @intCast(self.section_start);
            try self.appendAttrData(sec, self.idx);
            self.section_start = -1;
            try self.handleAttrEnd(if (quote == '"') .double else .single, self.idx + 1, handler);
            self.state = .before_attr_name;
        } else if (self.opts.decode_entities and c == '&') {
            self.startEntity();
        }
    }

    fn onStateAttrUnquoted(self: *StreamParser, c: u8, handler: anytype) !void {
        if (isWs(c) or c == '>') {
            const sec: usize = @intCast(self.section_start);
            try self.appendAttrData(sec, self.idx);
            self.section_start = -1;
            try self.handleAttrEnd(.unquoted, self.idx, handler);
            self.state = .before_attr_name;
            try self.onStateBeforeAttrName(c, handler);
        } else if (self.opts.decode_entities and c == '&') {
            self.startEntity();
        }
    }

    fn onStateBeforeDecl(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '[') {
            self.state = .cdata_seq;
            self.seq_idx = 0;
        } else if (self.opts.xml_mode) {
            self.state = if (c == '-') .before_comment else .in_decl;
        } else if ((c | 0x20) == 'd') {
            self.state = .decl_seq;
            self.cur_seq = .doctype;
            self.seq_idx = 1;
        } else if (c == '>') {
            const sec: usize = @intCast(self.section_start);
            try self.emitCommentRange(sec, self.idx, 0, handler);
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        } else if (c == '-') {
            self.state = .before_comment;
        } else {
            self.state = .in_special_comment;
        }
    }

    fn onStateDeclSeq(self: *StreamParser, c: u8, handler: anytype) !void {
        const seq = self.cur_seq.bytes();
        if (self.seq_idx == seq.len) {
            self.state = .in_decl;
            try self.onStateInDecl(c, handler);
        } else if ((c | 0x20) == seq[self.seq_idx]) {
            self.seq_idx += 1;
        } else if (c == '>') {
            const sec: usize = @intCast(self.section_start);
            try self.emitCommentRange(sec, self.idx, 0, handler);
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        } else {
            self.state = .in_special_comment;
        }
    }

    fn onStateInDecl(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '>' or self.fastForwardTo('>')) {
            const sec: usize = @intCast(self.section_start);
            try self.emitDeclaration(sec, self.idx, handler);
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        }
    }

    fn onStateInPi(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '?') {
            self.seq_idx = 1;
        } else if (c == '>' and self.seq_idx == 1) {
            const sec: usize = @intCast(self.section_start);
            try self.emitPi(sec, self.idx, handler);
            self.seq_idx = 0;
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        } else {
            self.seq_idx = if (self.fastForwardTo('?')) 1 else 0;
        }
    }

    fn onStateBeforeComment(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '-') {
            self.state = .in_comment_like;
            self.cur_seq = .comment_end;
            self.seq_idx = 0;
            self.section_start = @intCast(self.idx + 1);
        } else if (self.opts.xml_mode) {
            self.state = .in_decl;
        } else if (c == '>') {
            const sec: usize = @intCast(self.section_start);
            try self.emitCommentRange(sec, self.idx, 0, handler);
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        } else {
            self.state = .in_special_comment;
        }
    }

    fn onStateSpecialComment(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == '>' or self.fastForwardTo('>')) {
            const sec: usize = @intCast(self.section_start);
            try self.emitCommentRange(sec, self.idx, 0, handler);
            self.state = .text;
            self.section_start = @intCast(self.idx + 1);
        }
    }

    fn onStateCdataSeq(self: *StreamParser, c: u8, handler: anytype) !void {
        if (c == CDATA_PREFIX[self.seq_idx]) {
            self.seq_idx += 1;
            if (self.seq_idx == CDATA_PREFIX.len) {
                self.state = .in_comment_like;
                self.cur_seq = .cdata_end;
                self.seq_idx = 0;
                self.section_start = @intCast(self.idx + 1);
            }
        } else {
            self.seq_idx = 0;
            if (self.opts.xml_mode) {
                self.state = .in_decl;
                try self.onStateInDecl(c, handler);
            } else {
                self.state = .in_special_comment;
                try self.onStateSpecialComment(c, handler);
            }
        }
    }

    fn onStateCommentLike(self: *StreamParser, c: u8, handler: anytype) !void {
        const seq = self.cur_seq.bytes();
        const sec: usize = @intCast(self.section_start);

        if (!self.opts.xml_mode and self.cur_seq == .comment_end and self.seq_idx <= 1 and
            self.idx == sec + self.seq_idx and c == '>')
        {
            try self.emitCommentRange(sec, self.idx, self.seq_idx, handler);
            self.seq_idx = 0;
            self.section_start = @intCast(self.idx + 1);
            self.state = .text;
        } else if (self.cur_seq == .comment_end and self.seq_idx == 2 and c == '>') {
            try self.emitCommentRange(sec, self.idx, 2, handler);
            self.seq_idx = 0;
            self.section_start = @intCast(self.idx + 1);
            self.state = .text;
        } else if (self.cur_seq == .comment_end and self.seq_idx == seq.len - 1 and c != '>') {
            self.seq_idx = if (c == '-') 1 else 0;
        } else if (c == seq[self.seq_idx]) {
            self.seq_idx += 1;
            if (self.seq_idx == seq.len) {
                if (self.cur_seq == .cdata_end) {
                    try self.emitCdata(sec, self.idx, 2, handler);
                } else {
                    try self.emitCommentRange(sec, self.idx, 3, handler);
                }
                self.seq_idx = 0;
                self.section_start = @intCast(self.idx + 1);
                self.state = .text;
            }
        } else if (self.seq_idx == 0) {
            if (self.fastForwardTo(seq[0])) self.seq_idx = 1;
        } else if (c != seq[self.seq_idx - 1]) {
            self.seq_idx = 0;
        }
    }

    fn onStateEntity(self: *StreamParser, handler: anytype) !void {
        const rel = self.idx - self.cur_chunk_offset;
        const consumed = self.entity_dec.feed(self.cur_chunk, rel);
        if (consumed >= 0) {
            self.state = self.base_state;
            if (consumed == 0) {
                self.idx -= 1;
            } else {
                try self.emitDecodedEntity(self.entity_dec.output, handler);
            }
        } else {
            if (rel < self.cur_chunk.len and self.cur_chunk[rel] == '&') {
                self.state = self.base_state;
                self.idx -= 1;
                return;
            }
            self.idx = self.cur_chunk_offset + self.cur_chunk.len - 1;
        }
    }

    fn emitDecodedEntity(self: *StreamParser, dec: entities.DecodedScalar, handler: anytype) !void {
        var utf8_buf: [8]u8 = undefined;
        var utf8_len: usize = 0;
        const n1 = std.unicode.utf8Encode(dec.first, utf8_buf[0..4]) catch std.unicode.utf8Encode(0xFFFD, utf8_buf[0..4]) catch unreachable;
        utf8_len += n1;
        if (dec.second) |cp2| {
            const n2 = std.unicode.utf8Encode(cp2, utf8_buf[utf8_len .. utf8_len + 4]) catch std.unicode.utf8Encode(0xFFFD, utf8_buf[utf8_len .. utf8_len + 4]) catch unreachable;
            utf8_len += n2;
        }
        const utf8 = utf8_buf[0..utf8_len];

        const sec: usize = if (self.section_start >= 0) @intCast(self.section_start) else self.entity_start;
        if (self.base_state != .text and self.base_state != .in_special_tag) {
            if (sec < self.entity_start) {
                try self.appendAttrData(sec, self.entity_start);
            }
            const next_pos = self.entity_start + dec.consumed;
            self.section_start = @intCast(next_pos);
            self.idx = next_pos - 1;
            try self.attr_val.appendSlice(self.alloc, utf8);
        } else {
            if (sec < self.entity_start) {
                try self.emitTextRange(sec, self.entity_start, handler);
            }
            const next_pos = self.entity_start + dec.consumed;
            self.section_start = @intCast(next_pos);
            self.idx = next_pos - 1;
            self.end_index = next_pos -| 1;
            try handler.onText(utf8);
            self.start_index = next_pos;
        }
    }

    // --- Parser semantic layer ---

    fn readNormalizedTagName(self: *StreamParser, start: usize, end_pos: usize) ![]const u8 {
        const raw = try self.sliceRange(start, end_pos);
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(self.alloc);
        try buf.ensureTotalCapacity(self.alloc, raw.len);
        for (raw) |b| {
            try buf.append(self.alloc, if (self.lower_tags) std.ascii.toLower(b) else b);
        }
        const name = buf.items;

        if (!(self.lower_tags and self.html_mode)) {
            return try buf.toOwnedSlice(self.alloc);
        }

        if (self.currentForeign() == .svg) {
            if (serializer.svg_tag_adjustments.get(name)) |adj| {
                buf.deinit(self.alloc);
                return try self.alloc.dupe(u8, adj);
            }
            return try buf.toOwnedSlice(self.alloc);
        }

        if (self.foreign_stack.items.len > 1) {
            if (serializer.svg_tag_adjustments.get(name)) |adj| {
                for (self.open_stack.items) |open| {
                    if (std.mem.eql(u8, open, adj)) {
                        buf.deinit(self.alloc);
                        return try self.alloc.dupe(u8, adj);
                    }
                }
            }
        }

        if (!self.isInForeignContext() and std.mem.eql(u8, name, "image")) {
            buf.deinit(self.alloc);
            return try self.alloc.dupe(u8, "img");
        }

        return try buf.toOwnedSlice(self.alloc);
    }

    fn handleOpenTagName(self: *StreamParser, start: usize, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const name = try self.readNormalizedTagName(start, end_pos);
        defer self.alloc.free(name);
        try self.emitOpenTag(name, handler);
    }

    fn emitOpenTag(self: *StreamParser, name: []const u8, handler: anytype) !void {
        self.open_tag_start = self.start_index;
        self.tag_name.clearRetainingCapacity();
        try self.tag_name.appendSlice(self.alloc, name);
        self.clearPendingAttrs();

        // HTML spec ignores nested <form> while one is already open
        if (self.html_mode and std.mem.eql(u8, name, "form")) {
            for (self.open_stack.items) |open| {
                if (std.mem.eql(u8, open, "form")) {
                    self.tag_name.clearRetainingCapacity();
                    self.has_active_tag = false;
                    return;
                }
            }
        }

        if (self.html_mode) {
            while (self.open_stack.items.len > 0) {
                const top = self.open_stack.items[self.open_stack.items.len - 1];
                if (!impliesCloseCheck(name, top)) break;
                self.popElement(true, handler);
            }
        }

        if (!self.isVoidElement(name)) {
            const copy = try self.alloc.dupe(u8, name);
            try self.open_stack.append(self.alloc, copy);
            if (self.html_mode) {
                if (std.mem.eql(u8, name, "svg")) {
                    try self.foreign_stack.append(self.alloc, .svg);
                } else if (std.mem.eql(u8, name, "math")) {
                    try self.foreign_stack.append(self.alloc, .math);
                } else if (serializer.integration_point_tags.has(name)) {
                    try self.foreign_stack.append(self.alloc, .html);
                }
            }
        }

        if (@hasDecl(@TypeOf(handler.*), "onOpenTagName")) {
            try handler.onOpenTagName(name);
        }
        self.has_active_tag = true;
    }

    fn finishOpenTag(self: *StreamParser, is_implied: bool, handler: anytype) !void {
        self.start_index = self.open_tag_start;
        if (self.has_active_tag) {
            try self.callOpenTag(self.tag_name.items, self.pending_attrs.items, is_implied, handler);
            self.clearPendingAttrs();
            self.has_active_tag = false;
        }
        if (self.tag_name.items.len > 0 and self.isVoidElement(self.tag_name.items)) {
            self.callCloseTag(self.tag_name.items, true, handler);
        }
        self.tag_name.clearRetainingCapacity();
    }

    fn handleOpenTagEnd(self: *StreamParser, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        try self.finishOpenTag(false, handler);
        self.start_index = end_pos + 1;
    }

    fn handleSelfClosingTag(self: *StreamParser, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        if (self.recognize_self_closing or self.isInForeignContext()) {
            try self.closeCurrentTag(false, handler);
            self.start_index = end_pos + 1;
        } else {
            try self.handleOpenTagEnd(end_pos, handler);
        }
    }

    fn closeCurrentTag(self: *StreamParser, is_open_implied: bool, handler: anytype) !void {
        const saved_name = try self.alloc.dupe(u8, self.tag_name.items);
        defer self.alloc.free(saved_name);

        try self.finishOpenTag(is_open_implied, handler);
        if (self.open_stack.items.len > 0 and
            std.mem.eql(u8, self.open_stack.items[self.open_stack.items.len - 1], saved_name))
        {
            self.popElement(!is_open_implied, handler);
        }
    }

    fn popElement(self: *StreamParser, implied: bool, handler: anytype) void {
        const name = self.open_stack.pop().?;
        defer self.alloc.free(name);
        if (self.html_mode and
            (std.mem.eql(u8, name, "svg") or std.mem.eql(u8, name, "math") or serializer.integration_point_tags.has(name)))
        {
            if (self.foreign_stack.items.len > 1) {
                _ = self.foreign_stack.pop();
            }
        }
        self.callCloseTag(name, implied, handler);
    }

    fn handleCloseTag(self: *StreamParser, start: usize, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const name = try self.readNormalizedTagName(start, end_pos);
        defer self.alloc.free(name);

        // </p> and </br> break out of foreign content in HTML mode (ScramJet V3 patch)
        if (self.html_mode and self.isInForeignContext() and
            (std.mem.eql(u8, name, "p") or std.mem.eql(u8, name, "br")))
        {
            while (self.open_stack.items.len > 0 and self.isInForeignContext()) {
                self.popElement(true, handler);
            }
        }

        if (!self.isVoidElement(name)) {
            var found_idx: ?usize = null;
            var i: usize = self.open_stack.items.len;
            while (i > 0) {
                i -= 1;
                if (std.mem.eql(u8, self.open_stack.items[i], name)) {
                    found_idx = i;
                    break;
                }
            }
            if (found_idx) |pos| {
                const to_pop = self.open_stack.items.len - 1 - pos;
                for (0..to_pop) |_| self.popElement(true, handler);
                self.popElement(false, handler);
            } else if (self.html_mode and std.mem.eql(u8, name, "p")) {
                try self.emitOpenTag("p", handler);
                try self.closeCurrentTag(true, handler);
            }
        } else if (self.html_mode and std.mem.eql(u8, name, "br")) {
            if (@hasDecl(@TypeOf(handler.*), "onOpenTagName")) {
                try handler.onOpenTagName("br");
            }
            try self.callOpenTag("br", &.{}, true, handler);
            self.callCloseTag("br", false, handler);
        }

        self.start_index = end_pos + 1;
    }

    fn handleAttrName(self: *StreamParser, start: usize, end_pos: usize) !void {
        self.start_index = start;
        const raw = try self.sliceRange(start, end_pos);
        self.attr_name.clearRetainingCapacity();
        try self.attr_name.ensureTotalCapacity(self.alloc, raw.len);
        for (raw) |b| {
            try self.attr_name.append(self.alloc, if (self.lower_attrs) std.ascii.toLower(b) else b);
        }
    }

    fn appendAttrData(self: *StreamParser, start: usize, end_pos: usize) !void {
        const slice = try self.sliceRange(start, end_pos);
        if (slice.len > 0) {
            try self.attr_val.appendSlice(self.alloc, slice);
        }
    }

    fn handleAttrEnd(self: *StreamParser, quote: QuoteStyle, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        if (@hasDecl(@TypeOf(handler.*), "onAttribute")) {
            try handler.onAttribute(self.attr_name.items, self.attr_val.items, quote);
        }
        if (self.has_active_tag) {
            var dup = false;
            for (self.pending_attrs.items) |existing| {
                if (std.mem.eql(u8, existing.name, self.attr_name.items)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                try self.pending_attrs.append(self.alloc, .{
                    .name = try self.alloc.dupe(u8, self.attr_name.items),
                    .value = try self.alloc.dupe(u8, self.attr_val.items),
                });
            }
        }
        self.attr_val.clearRetainingCapacity();
    }

    fn emitTextRange(self: *StreamParser, start: usize, end_pos: usize, handler: anytype) !void {
        const slice = try self.sliceRange(start, end_pos);
        self.end_index = end_pos -| 1;
        try handler.onText(slice);
        self.start_index = end_pos;
    }

    fn emitCommentRange(self: *StreamParser, start: usize, end_pos: usize, trim_tail: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const actual_end = end_pos -| trim_tail;
        const slice = if (actual_end > start) try self.sliceRange(start, actual_end) else "";
        try handler.onComment(slice);
        handler.onCommentEnd();
        self.start_index = end_pos + 1;
    }

    fn emitCdata(self: *StreamParser, start: usize, end_pos: usize, trim_tail: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const actual_end = end_pos -| trim_tail;
        const slice = if (actual_end > start) try self.sliceRange(start, actual_end) else "";
        if (!self.html_mode or self.recognize_cdata) {
            try handler.onCdataStart();
            try handler.onText(slice);
            handler.onCdataEnd();
        } else if (self.isInForeignContext()) {
            try handler.onText(slice);
        } else {
            var tmp: std.ArrayList(u8) = .empty;
            defer tmp.deinit(self.alloc);
            try tmp.appendSlice(self.alloc, "[CDATA[");
            try tmp.appendSlice(self.alloc, slice);
            try tmp.appendSlice(self.alloc, "]]");
            try handler.onComment(tmp.items);
            handler.onCommentEnd();
        }
        self.start_index = end_pos + 1;
    }

    fn extractInstructionName(self: *StreamParser, value: []const u8) ![]u8 {
        var cut = value.len;
        for (value, 0..) |b, i| {
            if (isWs(b) or b == '/') {
                cut = i;
                break;
            }
        }
        const out = try self.alloc.dupe(u8, value[0..cut]);
        if (self.lower_tags) {
            for (out) |*b| b.* = std.ascii.toLower(b.*);
        }
        return out;
    }

    fn emitDeclaration(self: *StreamParser, start: usize, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const val = try self.sliceRange(start, end_pos);
        const name_part: []u8 = if (self.html_mode) blk: {
            if (self.lower_tags) break :blk try self.alloc.dupe(u8, "doctype");
            break :blk try self.alloc.dupe(u8, val[0..@min(val.len, 7)]);
        } else try self.extractInstructionName(val);
        defer self.alloc.free(name_part);

        const target = try std.mem.concat(self.alloc, u8, &.{ "!", name_part });
        defer self.alloc.free(target);
        const full = try std.mem.concat(self.alloc, u8, &.{ "!", val });
        defer self.alloc.free(full);

        try handler.onProcessingInstruction(target, full);
        self.start_index = end_pos + 1;
    }

    fn emitPi(self: *StreamParser, start: usize, end_pos: usize, handler: anytype) !void {
        self.end_index = end_pos;
        const val = try self.sliceRange(start, end_pos);
        const name_part = try self.extractInstructionName(val);
        defer self.alloc.free(name_part);

        const target = try std.mem.concat(self.alloc, u8, &.{ "?", name_part });
        defer self.alloc.free(target);
        const full = try std.mem.concat(self.alloc, u8, &.{ "?", val });
        defer self.alloc.free(full);

        try handler.onProcessingInstruction(target, full);
        self.start_index = end_pos + 1;
    }

    fn callOpenTag(self: *StreamParser, name: []const u8, attrs: []const Attr, is_implied: bool, handler: anytype) !void {
        _ = self;
        const fn_info = @typeInfo(@TypeOf(@TypeOf(handler.*).onOpenTag)).@"fn";
        if (fn_info.param_types.len == 4) {
            try handler.onOpenTag(name, attrs, is_implied);
        } else {
            try handler.onOpenTag(name, attrs);
        }
    }

    fn callCloseTag(self: *StreamParser, name: []const u8, is_implied: bool, handler: anytype) void {
        _ = self;
        const fn_info = @typeInfo(@TypeOf(@TypeOf(handler.*).onCloseTag)).@"fn";
        if (fn_info.param_types.len == 3) {
            handler.onCloseTag(name, is_implied);
        } else {
            handler.onCloseTag();
        }
    }
};

// --- Comprehensive htmlparser2 + dom-serializer + ScramJet V3 parity tests ---

fn roundtripHtml(alloc: std.mem.Allocator, input: []const u8, opts: ParserOptions) ![]u8 {
    var doc = try dom_tree.parseDocument(alloc, input, opts);
    defer doc.deinit();
    return serializer.render(alloc, doc.root, if (opts.xml_mode) .xml else .html);
}

test "htmlparser2 parity: HTML/XML/SVG/MathML parsing, entities, foreign breakout, noscript, and serialization" {
    const a = std.testing.allocator;

    // 1. Quotes & attributes & empty values
    {
        const s = try roundtripHtml(a, "<hr class='an \"edge\" case' />", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<hr class=\"an &quot;edge&quot; case\">", s);
    }
    {
        const s = try roundtripHtml(a, "<input checked/><div dropdown-toggle>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<input checked=\"\"><div dropdown-toggle=\"\"></div>", s);
    }
    // 2. Script/style rawtext preserved verbatim
    {
        const raw = "<script>var x = \"<br>\"; if (a < b && c) {}</script><style>a{b:url(x)}</style>";
        const s = try roundtripHtml(a, raw, .{});
        defer a.free(s);
        try std.testing.expectEqualStrings(raw, s);
    }
    // 3. SVG mixed-case, self-closing, foreignObject HTML integration
    {
        const raw = "<svg viewBox=\"0 0 8 8\"><radialGradient/></svg>";
        const s = try roundtripHtml(a, raw, .{});
        defer a.free(s);
        try std.testing.expectEqualStrings(raw, s);
    }
    {
        const raw = "<svg><foreignObject requiredFeatures=\"\"><img src=\"test.png\" viewbox=\"\">text<svg viewBox=\"0 0 8 8\"><circle r=\"3\"/></svg></foreignObject></svg>";
        const s = try roundtripHtml(a, raw, .{});
        defer a.free(s);
        try std.testing.expectEqualStrings(raw, s);
    }
    // 4. SVG </p> breakout + implicit <p>
    {
        const s = try roundtripHtml(a, "<svg><g></p><b>hi</b>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<svg><g/></svg><p></p><b>hi</b>", s);
    }
    // 5. MathML </br> breakout + implicit <br>
    {
        const s = try roundtripHtml(a, "<math><mrow></br><span>x</span>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<math><mrow/></math><br><span>x</span>", s);
    }
    // 6. <noscript> scriptingEnabled true vs false
    {
        const raw = "<noscript><img src=x onerror=y></noscript>";
        const with_js = try roundtripHtml(a, raw, .{ .scripting_enabled = true });
        defer a.free(with_js);
        try std.testing.expectEqualStrings(raw, with_js);

        const no_js = try roundtripHtml(a, raw, .{ .scripting_enabled = false });
        defer a.free(no_js);
        try std.testing.expectEqualStrings("<noscript><img src=\"x\" onerror=\"y\"></noscript>", no_js);
    }
    // 7. Duplicate <form> suppression & image -> img outside SVG
    {
        const s = try roundtripHtml(a, "<form><form><image src=a.png></form>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<form><img src=\"a.png\"></form>", s);
    }
    // 8. XML CDATA & prefixed attributes & scramjet-attr-xlink:href skip in XML mode
    {
        const raw = "<a> <b> <![CDATA[ asdf&asdf ]]> <c/> </b> </a>";
        const s = try roundtripHtml(a, raw, .{ .xml_mode = true });
        defer a.free(s);
        try std.testing.expectEqualStrings(raw, s);
    }
    {
        var doc = try dom_tree.parseDocument(a, "<svg><use xlink:href=\"#t\"/></svg>", .{ .xml_mode = true });
        defer doc.deinit();
        const use_el = doc.root.children.items[0].children.items[0];
        try use_el.setAttr(doc.alloc(), "scramjet-attr-xlink:href", "#orig");
        const s = try serializer.render(a, doc.root, .xml);
        defer a.free(s);
        try std.testing.expectEqualStrings("<svg><use xlink:href=\"#t\"/></svg>", s);
    }
    // 9. Comments (--!>, <!-->, <!--->, bogus comments)
    {
        const s = try roundtripHtml(a, "<!-- --!><img src=x>--><!--->text<!>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<!-- --><img src=\"x\">--&gt;<!---->text<!---->", s);
    }
    // 10. Entities in text & attributes (&timesbar;&NotGreaterFullEqual;&nbsp;&#128;)
    {
        const s = try roundtripHtml(a, "<p a=\"&amp;&quot;\">a &lt; b &amp; &#128;</p>", .{});
        defer a.free(s);
        try std.testing.expectEqualStrings("<p a=\"&amp;&quot;\">a &lt; b &amp; \u{20AC}</p>", s);
    }
}

test "htmlparser2 parity: 5-byte chunked streaming matches single-shot parse and tracks openElements" {
    const a = std.testing.allocator;
    const input = "<!DOCTYPE html><html><head><title>a &amp; b</title></head><body><p>one<p>two<svg viewBox='0 0 1 1'><clippath/><foreignobject><div>x</div></foreignobject></svg></body></html>";

    const single = try roundtripHtml(a, input, .{});
    defer a.free(single);

    var builder = try dom_tree.DomBuilder.init(a);
    defer builder.deinit();
    var parser = StreamParser.init(a, .{});
    defer parser.deinit();

    var i: usize = 0;
    while (i < input.len) : (i += 5) {
        const end_i = @min(i + 5, input.len);
        try parser.write(input[i..end_i], &builder);
    }
    try parser.end(&builder);
    try std.testing.expectEqual(@as(usize, 0), builder.openElements());

    const streamed = try serializer.render(a, builder.doc.root, .html);
    defer a.free(streamed);
    try std.testing.expectEqualStrings(single, streamed);
}

test "htmlparser2 parity: pause/resume and numeric entity backout" {
    const a = std.testing.allocator;
    var builder = try dom_tree.DomBuilder.init(a);
    defer builder.deinit();
    var parser = StreamParser.init(a, .{});
    defer parser.deinit();

    parser.pause();
    try parser.write("id=770&#anchor", &builder);
    try std.testing.expectEqual(@as(usize, 0), builder.doc.root.children.items.len);
    try parser.resumeStream(&builder);
    try parser.end(&builder);

    const out = try serializer.render(a, builder.doc.root, .html);
    defer a.free(out);
    try std.testing.expectEqualStrings("id=770&amp;#anchor", out);
}
