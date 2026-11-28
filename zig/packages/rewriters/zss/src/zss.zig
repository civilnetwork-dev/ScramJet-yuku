//! ZSS-2026: Fork of thalaico/zss (originally chadwain/zss) adapted for Zig 0.17,
//! CSS Snapshot 2026, full lightningcss feature parity, and ScramJet CSS URL rewriting.

pub const debug = @import("debug.zig");
pub const math = @import("math.zig");
pub const meta = @import("meta.zig");
pub const unicode = @import("unicode.zig");
pub const stack = @import("stack.zig");
pub const Stack = stack.Stack;
pub const SegmentedUtf8String = @import("SegmentedUtf8String.zig");
pub const Utf8StringInterner = @import("Utf8StringInterner.zig");

pub const syntax = @import("syntax.zig");
pub const media = @import("media.zig");
pub const font_face = @import("font_face.zig");
pub const values = struct {
    pub const calc = @import("values/calc.zig");
    pub const types = @import("values/types.zig");
};

// Snapshot 2026 + lightningcss-parity toolchain & ScramJet CSS rewriter
pub const targets = @import("targets.zig");
pub const color = @import("color.zig");
pub const stylesheet = @import("stylesheet.zig");
pub const transform = @import("transform.zig");
pub const printer = @import("printer.zig");
pub const rewriter = @import("rewriter.zig");

pub const log = @import("std").log.scoped(.zss);

// Re-export primary ergonomic API
pub const Targets = targets.Targets;
pub const Features = targets.Features;
pub const TransformOptions = transform.Options;
pub const TransformResult = transform.Result;
pub const BundleOptions = transform.BundleOptions;
pub const UrlRewriteFn = rewriter.UrlRewriteFn;
pub const rewriteCss = rewriter.rewriteCss;
pub const unrewriteCss = rewriter.unrewriteCss;
pub const cssMayHoldUrl = rewriter.cssMayHoldUrl;

pub fn transformCss(
    allocator: @import("std").mem.Allocator,
    css: []const u8,
    options: TransformOptions,
) !TransformResult {
    return transform.transformCss(allocator, css, options);
}

comptime {
    if (@import("builtin").is_test) {
        _ = syntax;
        _ = media;
        _ = font_face;
        _ = targets;
        _ = color;
        _ = stylesheet;
        _ = transform;
        _ = printer;
        _ = rewriter;
    }
}
