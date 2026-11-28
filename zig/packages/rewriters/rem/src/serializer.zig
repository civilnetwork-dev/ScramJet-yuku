//! HTML/XML/SVG/MathML DOM serializer with full dom-serializer + ScramJet V3 parity.

const std = @import("std");
const dom_tree = @import("dom_tree.zig");
const Node = dom_tree.Node;
const Attr = dom_tree.Attr;

pub const XmlMode = enum(u2) {
    html = 0,
    xml = 1,
    foreign = 2,
};

/// Escapes XML-reserved ASCII bytes and encodes all non-ASCII scalar values as `&#x<hex>;`.
pub fn encodeXml(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try appendXmlEncoded(&out, alloc, input);
    return out.toOwnedSlice(alloc);
}

pub fn appendXmlEncoded(out: *std.ArrayList(u8), alloc: std.mem.Allocator, input: []const u8) !void {
    var last: usize = 0;
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b < 0x80) {
            const esc: ?[]const u8 = switch (b) {
                '"' => "&quot;",
                '&' => "&amp;",
                '\'' => "&apos;",
                '<' => "&lt;",
                '>' => "&gt;",
                else => null,
            };
            if (esc) |rep| {
                if (i > last) try out.appendSlice(alloc, input[last..i]);
                try out.appendSlice(alloc, rep);
                i += 1;
                last = i;
                continue;
            }
            i += 1;
        } else {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            const seq_len = std.unicode.utf8ByteSequenceLength(b) catch 1;
            const cp: u21 = if (i + seq_len <= input.len)
                std.unicode.utf8Decode(input[i .. i + seq_len]) catch b
            else
                b;
            var hex_buf: [16]u8 = undefined;
            const formatted = std.fmt.bufPrint(&hex_buf, "&#x{x};", .{cp}) catch unreachable;
            try out.appendSlice(alloc, formatted);
            i += if (i + seq_len <= input.len) seq_len else 1;
            last = i;
        }
    }
    if (last < input.len) try out.appendSlice(alloc, input[last..]);
}

/// Escapes `"`, `&`, and U+00A0 (non-breaking space) for HTML attribute values.
pub fn escapeAttribute(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try appendEscapedAttribute(&out, alloc, input);
    return out.toOwnedSlice(alloc);
}

pub fn appendEscapedAttribute(out: *std.ArrayList(u8), alloc: std.mem.Allocator, input: []const u8) !void {
    var last: usize = 0;
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b == '"') {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&quot;");
            i += 1;
            last = i;
        } else if (b == '&') {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&amp;");
            i += 1;
            last = i;
        } else if (b == 0xC2 and i + 1 < input.len and input[i + 1] == 0xA0) {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
            last = i;
        } else {
            i += 1;
        }
    }
    if (last < input.len) try out.appendSlice(alloc, input[last..]);
}

/// Escapes `&`, `<`, `>`, and U+00A0 for HTML text nodes.
pub fn escapeText(alloc: std.mem.Allocator, input: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try appendEscapedText(&out, alloc, input);
    return out.toOwnedSlice(alloc);
}

pub fn appendEscapedText(out: *std.ArrayList(u8), alloc: std.mem.Allocator, input: []const u8) !void {
    var last: usize = 0;
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b == '&') {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&amp;");
            i += 1;
            last = i;
        } else if (b == '<') {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&lt;");
            i += 1;
            last = i;
        } else if (b == '>') {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&gt;");
            i += 1;
            last = i;
        } else if (b == 0xC2 and i + 1 < input.len and input[i + 1] == 0xA0) {
            if (i > last) try out.appendSlice(alloc, input[last..i]);
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
            last = i;
        } else {
            i += 1;
        }
    }
    if (last < input.len) try out.appendSlice(alloc, input[last..]);
}

pub fn adjustForeignTagName(name: []const u8) []const u8 {
    return svg_tag_adjustments.get(name) orelse name;
}

pub fn adjustForeignAttrName(name: []const u8) []const u8 {
    return foreign_attr_adjustments.get(name) orelse name;
}

pub const svg_tag_adjustments = std.StaticStringMap([]const u8).initComptime(.{
    .{ "textpath", "textPath" },
    .{ "radialgradient", "radialGradient" },
    .{ "lineargradient", "linearGradient" },
    .{ "glyphref", "glyphRef" },
    .{ "foreignobject", "foreignObject" },
    .{ "feturbulence", "feTurbulence" },
    .{ "fetile", "feTile" },
    .{ "fespotlight", "feSpotLight" },
    .{ "fespecularlighting", "feSpecularLighting" },
    .{ "fepointlight", "fePointLight" },
    .{ "feoffset", "feOffset" },
    .{ "femorphology", "feMorphology" },
    .{ "femergenode", "feMergeNode" },
    .{ "femerge", "feMerge" },
    .{ "feimage", "feImage" },
    .{ "fegaussianblur", "feGaussianBlur" },
    .{ "fefuncr", "feFuncR" },
    .{ "fefuncg", "feFuncG" },
    .{ "fefuncb", "feFuncB" },
    .{ "fefunca", "feFuncA" },
    .{ "feflood", "feFlood" },
    .{ "fedropshadow", "feDropShadow" },
    .{ "fedistantlight", "feDistantLight" },
    .{ "fedisplacementmap", "feDisplacementMap" },
    .{ "fediffuselighting", "feDiffuseLighting" },
    .{ "feconvolvematrix", "feConvolveMatrix" },
    .{ "fecomposite", "feComposite" },
    .{ "fecomponenttransfer", "feComponentTransfer" },
    .{ "fecolormatrix", "feColorMatrix" },
    .{ "feblend", "feBlend" },
    .{ "clippath", "clipPath" },
    .{ "animatetransform", "animateTransform" },
    .{ "animatemotion", "animateMotion" },
    .{ "animatecolor", "animateColor" },
    .{ "altglyphitem", "altGlyphItem" },
    .{ "altglyphdef", "altGlyphDef" },
    .{ "altglyph", "altGlyph" },
});

const foreign_attr_adjustments = std.StaticStringMap([]const u8).initComptime(.{
    .{ "zoomandpan", "zoomAndPan" },
    .{ "ychannelselector", "yChannelSelector" },
    .{ "xchannelselector", "xChannelSelector" },
    .{ "viewtarget", "viewTarget" },
    .{ "viewbox", "viewBox" },
    .{ "textlength", "textLength" },
    .{ "targety", "targetY" },
    .{ "targetx", "targetX" },
    .{ "tablevalues", "tableValues" },
    .{ "systemlanguage", "systemLanguage" },
    .{ "surfacescale", "surfaceScale" },
    .{ "stitchtiles", "stitchTiles" },
    .{ "stddeviation", "stdDeviation" },
    .{ "startoffset", "startOffset" },
    .{ "spreadmethod", "spreadMethod" },
    .{ "specularexponent", "specularExponent" },
    .{ "specularconstant", "specularConstant" },
    .{ "requiredfeatures", "requiredFeatures" },
    .{ "requiredextensions", "requiredExtensions" },
    .{ "repeatdur", "repeatDur" },
    .{ "repeatcount", "repeatCount" },
    .{ "refy", "refY" },
    .{ "refx", "refX" },
    .{ "primitiveunits", "primitiveUnits" },
    .{ "preserveaspectratio", "preserveAspectRatio" },
    .{ "preservealpha", "preserveAlpha" },
    .{ "pointsatz", "pointsAtZ" },
    .{ "pointsaty", "pointsAtY" },
    .{ "pointsatx", "pointsAtX" },
    .{ "patternunits", "patternUnits" },
    .{ "patterntransform", "patternTransform" },
    .{ "patterncontentunits", "patternContentUnits" },
    .{ "pathlength", "pathLength" },
    .{ "numoctaves", "numOctaves" },
    .{ "maskunits", "maskUnits" },
    .{ "maskcontentunits", "maskContentUnits" },
    .{ "markerwidth", "markerWidth" },
    .{ "markerunits", "markerUnits" },
    .{ "markerheight", "markerHeight" },
    .{ "limitingconeangle", "limitingConeAngle" },
    .{ "lengthadjust", "lengthAdjust" },
    .{ "keytimes", "keyTimes" },
    .{ "keysplines", "keySplines" },
    .{ "keypoints", "keyPoints" },
    .{ "kernelunitlength", "kernelUnitLength" },
    .{ "kernelmatrix", "kernelMatrix" },
    .{ "gradientunits", "gradientUnits" },
    .{ "gradienttransform", "gradientTransform" },
    .{ "glyphref", "glyphRef" },
    .{ "filterunits", "filterUnits" },
    .{ "edgemode", "edgeMode" },
    .{ "diffuseconstant", "diffuseConstant" },
    .{ "clippathunits", "clipPathUnits" },
    .{ "calcmode", "calcMode" },
    .{ "baseprofile", "baseProfile" },
    .{ "basefrequency", "baseFrequency" },
    .{ "attributetype", "attributeType" },
    .{ "attributename", "attributeName" },
    .{ "definitionurl", "definitionURL" },
});

const rawtext_tags = std.StaticStringMap(void).initComptime(.{
    .{ "style", {} },
    .{ "script", {} },
    .{ "xmp", {} },
    .{ "iframe", {} },
    .{ "noembed", {} },
    .{ "noframes", {} },
    .{ "plaintext", {} },
    .{ "noscript", {} },
});

pub const html_void_tags = std.StaticStringMap(void).initComptime(.{
    .{ "area", {} },
    .{ "base", {} },
    .{ "basefont", {} },
    .{ "br", {} },
    .{ "col", {} },
    .{ "command", {} },
    .{ "embed", {} },
    .{ "frame", {} },
    .{ "hr", {} },
    .{ "img", {} },
    .{ "input", {} },
    .{ "isindex", {} },
    .{ "keygen", {} },
    .{ "link", {} },
    .{ "meta", {} },
    .{ "param", {} },
    .{ "source", {} },
    .{ "track", {} },
    .{ "wbr", {} },
});

pub const integration_point_tags = std.StaticStringMap(void).initComptime(.{
    .{ "mi", {} },
    .{ "mo", {} },
    .{ "mn", {} },
    .{ "ms", {} },
    .{ "mtext", {} },
    .{ "annotation-xml", {} },
    .{ "foreignObject", {} },
    .{ "desc", {} },
    .{ "title", {} },
});

/// Serializes a DOM node (or document root) to HTML/XML markup.
pub fn render(alloc: std.mem.Allocator, node: *const Node, mode: XmlMode) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try renderInto(&out, alloc, node, mode);
    return out.toOwnedSlice(alloc);
}

pub fn renderInto(out: *std.ArrayList(u8), alloc: std.mem.Allocator, node: *const Node, mode: XmlMode) std.mem.Allocator.Error!void {
    switch (node.kind) {
        .root => {
            for (node.children.items) |child| {
                try renderInto(out, alloc, child, mode);
            }
        },
        .directive => {
            try out.append(alloc, '<');
            try out.appendSlice(alloc, node.data.items);
            try out.append(alloc, '>');
        },
        .comment => {
            try out.appendSlice(alloc, "<!--");
            try out.appendSlice(alloc, node.data.items);
            try out.appendSlice(alloc, "-->");
        },
        .cdata => {
            try out.appendSlice(alloc, "<![CDATA[");
            if (node.children.items.len > 0) {
                try out.appendSlice(alloc, node.children.items[0].data.items);
            }
            try out.appendSlice(alloc, "]]>");
        },
        .text => {
            const raw = node.data.items;
            const unencoded = mode == .html and
                node.parent != null and
                node.parent.?.kind == .tag and
                rawtext_tags.has(node.parent.?.name);
            if (unencoded) {
                try out.appendSlice(alloc, raw);
            } else if (mode != .html) {
                try appendXmlEncoded(out, alloc, raw);
            } else {
                try appendEscapedText(out, alloc, raw);
            }
        },
        .tag => try renderTag(out, alloc, node, mode),
    }
}

fn renderTag(out: *std.ArrayList(u8), alloc: std.mem.Allocator, el: *const Node, parent_mode: XmlMode) std.mem.Allocator.Error!void {
    var mode = parent_mode;
    var tag_name = el.name;

    if (mode == .foreign) {
        tag_name = adjustForeignTagName(tag_name);
        if (el.parent) |p| {
            if (p.kind == .tag and integration_point_tags.has(p.name)) {
                mode = .html;
            }
        }
    }
    if (mode == .html and (std.mem.eql(u8, tag_name, "svg") or std.mem.eql(u8, tag_name, "math"))) {
        mode = .foreign;
    }

    try out.append(alloc, '<');
    try out.appendSlice(alloc, tag_name);

    for (el.attrs.items) |attr| {
        const key = if (mode == .foreign) adjustForeignAttrName(attr.name) else attr.name;
        if (mode == .xml and std.mem.startsWith(u8, key, "scramjet-attr-") and std.mem.findScalar(u8, key, ':') != null) {
            continue;
        }
        try out.append(alloc, ' ');
        try out.appendSlice(alloc, key);
        try out.appendSlice(alloc, "=\"");
        if (mode != .html) {
            try appendXmlEncoded(out, alloc, attr.value);
        } else {
            try appendEscapedAttribute(out, alloc, attr.value);
        }
        try out.append(alloc, '"');
    }

    if (el.children.items.len == 0 and mode != .html) {
        try out.appendSlice(alloc, "/>");
        return;
    }

    try out.append(alloc, '>');
    for (el.children.items) |child| {
        try renderInto(out, alloc, child, mode);
    }

    if (mode != .html or !html_void_tags.has(tag_name)) {
        try out.appendSlice(alloc, "</");
        try out.appendSlice(alloc, tag_name);
        try out.append(alloc, '>');
    }
}

test "escapeText, escapeAttribute, and encodeXml" {
    const a = std.testing.allocator;
    const x1 = try encodeXml(a, "\"'&<>");
    defer a.free(x1);
    try std.testing.expectEqualStrings("&quot;&apos;&amp;&lt;&gt;", x1);

    const x2 = try encodeXml(a, "\u{00FC}\u{00E4}\u{20AC}");
    defer a.free(x2);
    try std.testing.expectEqualStrings("&#xfc;&#xe4;&#x20ac;", x2);

    const x3 = try encodeXml(a, "\u{1F604}a");
    defer a.free(x3);
    try std.testing.expectEqualStrings("&#x1f604;a", x3);

    const t1 = try escapeText(a, "\u{00A0}<>&");
    defer a.free(t1);
    try std.testing.expectEqualStrings("&nbsp;&lt;&gt;&amp;", t1);

    const a1 = try escapeAttribute(a, "\u{00A0}\"&");
    defer a.free(a1);
    try std.testing.expectEqualStrings("&nbsp;&quot;&amp;", a1);
}
