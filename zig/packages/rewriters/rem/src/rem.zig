//! Rem-HP2: Fork of chadwain/rem ported to Zig 0.17 with zero external deps,
//! extended with full htmlparser2 + domhandler + dom-serializer feature parity
//! (including ScramJet's V3 HTML/XML/SVG/MathML/noscript/mirror patches).

// Core WHATWG HTML5 spec-compliant parser (forked from chadwain/rem)
pub const entities = @import("entities.zig");
pub const token = @import("token.zig");
pub const Tokenizer = @import("Tokenizer.zig");
pub const Dom = @import("Dom.zig");
pub const tree_construction = @import("tree_construction.zig");
pub const Parser = @import("Parser.zig");
pub const util = @import("util.zig");

// Streaming htmlparser2-parity engine, DOM builder, and serializer
pub const dom_tree = @import("dom_tree.zig");
pub const htmlparser2 = @import("htmlparser2.zig");
pub const serializer = @import("serializer.zig");

pub const Document = dom_tree.Document;
pub const Element = dom_tree.Element;
pub const Node = dom_tree.Node;
pub const NodeKind = dom_tree.NodeKind;
pub const DomBuilder = dom_tree.DomBuilder;
pub const ParserOptions = htmlparser2.ParserOptions;
pub const ForeignContext = htmlparser2.ForeignContext;
pub const StreamParser = htmlparser2.StreamParser;
pub const XmlMode = serializer.XmlMode;
pub const parseDocument = dom_tree.parseDocument;
pub const render = serializer.render;
pub const encodeXml = serializer.encodeXml;
pub const escapeAttribute = serializer.escapeAttribute;
pub const escapeText = serializer.escapeText;

comptime {
    if (@import("builtin").is_test) {
        _ = entities;
        _ = dom_tree;
        _ = htmlparser2;
        _ = serializer;
        _ = Parser;
        _ = Dom;
    }
}

test "WHATWG rem.Parser parses HTML5 with embedded entities.Matcher" {
    const std = @import("std");
    const a = std.testing.allocator;
    const html = "<!DOCTYPE html><html><body><p>Hello &amp; &NotGreaterFullEqual; &#x41;</p></body></html>";
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(a);
    var view = try std.unicode.Utf8View.init(html);
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| try cps.append(a, cp);

    var dom = Dom{ .allocator = a };
    defer dom.deinit();
    var parser = try Parser.init(&dom, cps.items, a, .ignore, false);
    defer parser.deinit();
    try parser.run();

    const doc = parser.getDocument();
    try std.testing.expect(doc.doctype != null);
    try std.testing.expectEqualStrings("html", doc.doctype.?.name);
    try std.testing.expect(doc.element != null);
    try std.testing.expectEqual(Dom.ElementType.html_html, doc.element.?.element_type);
}
