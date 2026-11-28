//! Arena-backed DOM tree and streaming builder for Rem's htmlparser2-compatible
//! parsing and serialization pipeline.

const std = @import("std");
const htmlparser2 = @import("htmlparser2.zig");

pub const NodeKind = enum(u8) {
    root = 0,
    text = 1,
    directive = 2,
    comment = 3,
    cdata = 4,
    tag = 5,
};

pub const Attr = struct {
    name: []const u8,
    value: []const u8,
};

pub const Node = struct {
    kind: NodeKind,
    parent: ?*Node = null,
    /// Element tag name (for `.tag`) or instruction target (for `.directive`).
    name: []const u8 = "",
    /// Payload text for `.text`, `.comment`, or `.directive`.
    data: std.ArrayList(u8) = .empty,
    /// Ordered attributes for `.tag` (insertion order preserved; first wins).
    attrs: std.ArrayList(Attr) = .empty,
    /// Ordered child nodes for `.root`, `.tag`, and `.cdata`.
    children: std.ArrayList(*Node) = .empty,

    pub fn appendChild(self: *Node, alloc: std.mem.Allocator, child: *Node) !void {
        child.parent = self;
        try self.children.append(alloc, child);
    }

    pub fn insertChildrenAt(self: *Node, alloc: std.mem.Allocator, index: usize, nodes: []const *Node) !void {
        for (nodes) |n| n.parent = self;
        try self.children.insertSlice(alloc, index, nodes);
    }

    pub fn prependChildren(self: *Node, alloc: std.mem.Allocator, nodes: []const *Node) !void {
        try self.insertChildrenAt(alloc, 0, nodes);
    }

    pub fn replaceChild(self: *Node, index: usize, replacement: *Node) void {
        replacement.parent = self;
        self.children.items[index] = replacement;
    }

    pub fn getAttr(self: *const Node, attr_name: []const u8) ?[]const u8 {
        for (self.attrs.items) |a| {
            if (std.mem.eql(u8, a.name, attr_name)) return a.value;
        }
        return null;
    }

    pub fn hasAttr(self: *const Node, attr_name: []const u8) bool {
        return self.getAttr(attr_name) != null;
    }

    /// Inserts attribute only if not already present (HTML first-attribute-wins rule).
    pub fn setAttrIfMissing(self: *Node, alloc: std.mem.Allocator, attr_name: []const u8, value: []const u8) !void {
        if (self.hasAttr(attr_name)) return;
        try self.attrs.append(alloc, .{
            .name = try alloc.dupe(u8, attr_name),
            .value = try alloc.dupe(u8, value),
        });
    }

    /// Updates an existing attribute in place or appends it at the end.
    pub fn setAttr(self: *Node, alloc: std.mem.Allocator, attr_name: []const u8, value: []const u8) !void {
        for (self.attrs.items) |*a| {
            if (std.mem.eql(u8, a.name, attr_name)) {
                a.value = try alloc.dupe(u8, value);
                return;
            }
        }
        try self.attrs.append(alloc, .{
            .name = try alloc.dupe(u8, attr_name),
            .value = try alloc.dupe(u8, value),
        });
    }

    /// Removes `old_name` and places `new_name = value` in its exact slot (for ScramJet mirrors).
    pub fn replaceAttrKey(self: *Node, alloc: std.mem.Allocator, old_name: []const u8, new_name: []const u8, value: []const u8) !void {
        var found: ?usize = null;
        var i: usize = 0;
        while (i < self.attrs.items.len) {
            if (std.mem.eql(u8, self.attrs.items[i].name, old_name)) {
                self.attrs.items[i] = .{
                    .name = try alloc.dupe(u8, new_name),
                    .value = try alloc.dupe(u8, value),
                };
                found = i;
                i += 1;
            } else if (std.mem.eql(u8, self.attrs.items[i].name, new_name)) {
                _ = self.attrs.orderedRemove(i);
            } else {
                i += 1;
            }
        }
        if (found == null) {
            try self.setAttr(alloc, new_name, value);
        }
    }

    pub fn removeAttr(self: *Node, attr_name: []const u8) bool {
        for (self.attrs.items, 0..) |a, idx| {
            if (std.mem.eql(u8, a.name, attr_name)) {
                _ = self.attrs.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }
};

/// Owns all nodes in a parsed DOM via an internal arena for single-call cleanup.
pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    root: *Node,

    pub fn init(backing: std.mem.Allocator) !Document {
        var arena = std.heap.ArenaAllocator.init(backing);
        errdefer arena.deinit();
        const root = try arena.allocator().create(Node);
        root.* = .{ .kind = .root };
        return .{ .arena = arena, .root = root };
    }

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
    }

    pub fn alloc(self: *Document) std.mem.Allocator {
        return self.arena.allocator();
    }

    pub fn createElement(self: *Document, tag_name: []const u8) !*Node {
        const a = self.arena.allocator();
        const node = try a.create(Node);
        node.* = .{
            .kind = .tag,
            .name = try a.dupe(u8, tag_name),
        };
        return node;
    }

    pub fn createText(self: *Document, content: []const u8) !*Node {
        const a = self.arena.allocator();
        const node = try a.create(Node);
        node.* = .{ .kind = .text };
        if (content.len > 0) try node.data.appendSlice(a, content);
        return node;
    }

    pub fn createComment(self: *Document, content: []const u8) !*Node {
        const a = self.arena.allocator();
        const node = try a.create(Node);
        node.* = .{ .kind = .comment };
        if (content.len > 0) try node.data.appendSlice(a, content);
        return node;
    }

    pub fn createDirective(self: *Document, target: []const u8, raw_data: []const u8) !*Node {
        const a = self.arena.allocator();
        const node = try a.create(Node);
        node.* = .{
            .kind = .directive,
            .name = try a.dupe(u8, target),
        };
        if (raw_data.len > 0) try node.data.appendSlice(a, raw_data);
        return node;
    }

    pub fn createCdata(self: *Document) !*Node {
        const a = self.arena.allocator();
        const node = try a.create(Node);
        node.* = .{ .kind = .cdata };
        const txt = try self.createText("");
        try node.appendChild(a, txt);
        return node;
    }
};

/// Builds a `Document` incrementally from `htmlparser2.StreamParser` callbacks.
pub const DomBuilder = struct {
    doc: Document,
    tag_stack: std.ArrayList(*Node) = .empty,
    last_node: ?*Node = null,
    backing: std.mem.Allocator,

    pub fn init(backing: std.mem.Allocator) !DomBuilder {
        var doc = try Document.init(backing);
        errdefer doc.deinit();
        var stack: std.ArrayList(*Node) = .empty;
        try stack.append(doc.alloc(), doc.root);
        return .{
            .doc = doc,
            .tag_stack = stack,
            .backing = backing,
        };
    }

    pub fn deinit(self: *DomBuilder) void {
        self.doc.deinit();
    }

    pub fn intoDocument(self: *DomBuilder) Document {
        return self.doc;
    }

    pub fn openElements(self: *const DomBuilder) usize {
        return self.tag_stack.items.len -| 1;
    }

    pub fn onReset(self: *DomBuilder) !void {
        self.doc.deinit();
        self.doc = try Document.init(self.backing);
        self.tag_stack = .empty;
        try self.tag_stack.append(self.doc.alloc(), self.doc.root);
        self.last_node = null;
    }

    pub fn onOpenTag(self: *DomBuilder, name: []const u8, attrs: []const Attr) !void {
        const a = self.doc.alloc();
        const el = try self.doc.createElement(name);
        try el.attrs.ensureTotalCapacity(a, attrs.len);
        for (attrs) |attr| {
            try el.attrs.append(a, .{
                .name = try a.dupe(u8, attr.name),
                .value = try a.dupe(u8, attr.value),
            });
        }
        try self.addNode(el);
        try self.tag_stack.append(a, el);
    }

    pub fn onCloseTag(self: *DomBuilder) void {
        self.last_node = null;
        if (self.tag_stack.items.len > 1) {
            _ = self.tag_stack.pop();
        }
    }

    pub fn onText(self: *DomBuilder, chunk: []const u8) !void {
        if (self.last_node) |last| {
            if (last.kind == .text) {
                try last.data.appendSlice(self.doc.alloc(), chunk);
                return;
            }
        }
        const node = try self.doc.createText(chunk);
        try self.addNode(node);
        self.last_node = node;
    }

    pub fn onComment(self: *DomBuilder, chunk: []const u8) !void {
        if (self.last_node) |last| {
            if (last.kind == .comment) {
                try last.data.appendSlice(self.doc.alloc(), chunk);
                return;
            }
        }
        const node = try self.doc.createComment(chunk);
        try self.addNode(node);
        self.last_node = node;
    }

    pub fn onCommentEnd(self: *DomBuilder) void {
        self.last_node = null;
    }

    pub fn onCdataStart(self: *DomBuilder) !void {
        const cdata = try self.doc.createCdata();
        try self.addNode(cdata);
        self.last_node = cdata.children.items[0];
    }

    pub fn onCdataEnd(self: *DomBuilder) void {
        self.last_node = null;
    }

    pub fn onProcessingInstruction(self: *DomBuilder, target: []const u8, raw_data: []const u8) !void {
        const pi = try self.doc.createDirective(target, raw_data);
        try self.addNode(pi);
    }

    fn addNode(self: *DomBuilder, node: *Node) !void {
        const parent = self.tag_stack.items[self.tag_stack.items.len - 1];
        try parent.appendChild(self.doc.alloc(), node);
        self.last_node = null;
    }
};

/// Parses a complete HTML or XML string into an owned arena-backed `Document`.
pub fn parseDocument(
    backing: std.mem.Allocator,
    input: []const u8,
    options: htmlparser2.ParserOptions,
) !Document {
    var builder = try DomBuilder.init(backing);
    errdefer builder.deinit();

    var parser = htmlparser2.StreamParser.init(backing, options);
    defer parser.deinit();

    try parser.write(input, &builder);
    try parser.end(&builder);
    return builder.intoDocument();
}
