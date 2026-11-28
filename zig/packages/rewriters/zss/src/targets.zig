//! Browser targets and feature compatibility flags (lightningcss parity).
//! Versions are encoded as `(major << 16) | (minor << 8) | patch`.

const std = @import("std");

pub fn ver(major: u8, minor: u8, patch: u8) u32 {
    return (@as(u32, major) << 16) | (@as(u32, minor) << 8) | @as(u32, patch);
}

pub const Targets = struct {
    chrome: ?u32 = null,
    firefox: ?u32 = null,
    safari: ?u32 = null,
    ios_saf: ?u32 = null,
    edge: ?u32 = null,
    opera: ?u32 = null,
    ie: ?u32 = null,
    android: ?u32 = null,
    samsung: ?u32 = null,

    pub const none: Targets = .{};

    /// Modern Snapshot 2026 baseline (Chrome 130+, Firefox 130+, Safari 18+).
    pub const baseline_2026: Targets = .{
        .chrome = ver(130, 0, 0),
        .firefox = ver(130, 0, 0),
        .safari = ver(18, 0, 0),
        .edge = ver(130, 0, 0),
    };

    /// Legacy compatibility targets (triggers nesting, range, color, logical, prefixing).
    pub const legacy_compat: Targets = .{
        .chrome = ver(80, 0, 0),
        .firefox = ver(78, 0, 0),
        .safari = ver(13, 1, 0),
        .ios_saf = ver(13, 4, 0),
    };

    pub fn isAnySet(self: Targets) bool {
        return self.chrome != null or
            self.firefox != null or
            self.safari != null or
            self.ios_saf != null or
            self.edge != null or
            self.opera != null or
            self.ie != null or
            self.android != null or
            self.samsung != null;
    }
};

pub const Features = packed struct(u32) {
    nesting: bool = false,
    media_range_syntax: bool = false,
    not_selector_list: bool = false,
    is_selector: bool = false,
    dir_selector: bool = false,
    lang_selector_list: bool = false,
    logical_properties: bool = false,
    hex_alpha_colors: bool = false,
    space_separated_color_notation: bool = false,
    lab_colors: bool = false,
    oklab_colors: bool = false,
    p3_colors: bool = false,
    color_function: bool = false,
    color_mix: bool = false,
    light_dark: bool = false,
    relative_colors: bool = false,
    double_position_gradients: bool = false,
    clamp_function: bool = false,
    custom_media_queries: bool = false,
    vendor_prefixes: bool = false,
    _pad: u12 = 0,

    pub const empty: Features = .{};
    pub const all: Features = .{
        .nesting = true,
        .media_range_syntax = true,
        .not_selector_list = true,
        .is_selector = true,
        .dir_selector = true,
        .lang_selector_list = true,
        .logical_properties = true,
        .hex_alpha_colors = true,
        .space_separated_color_notation = true,
        .lab_colors = true,
        .oklab_colors = true,
        .p3_colors = true,
        .color_function = true,
        .color_mix = true,
        .light_dark = true,
        .relative_colors = true,
        .double_position_gradients = true,
        .clamp_function = true,
        .custom_media_queries = true,
        .vendor_prefixes = true,
    };
};

pub const Feature = enum {
    nesting,
    media_range_syntax,
    not_selector_list,
    is_selector,
    logical_properties,
    hex_alpha_colors,
    space_separated_color_notation,
    lab_colors,
    oklab_colors,
    p3_colors,
    color_function,
    color_mix,
    light_dark,
    relative_colors,
    double_position_gradients,
    clamp_function,
    custom_media_queries,
    vendor_prefixes,
};

const Support = struct {
    chrome: ?u32 = null,
    firefox: ?u32 = null,
    safari: ?u32 = null,
    ios_saf: ?u32 = null,
    edge: ?u32 = null,
};

fn featureSupport(f: Feature) Support {
    return switch (f) {
        .nesting => .{ .chrome = ver(120, 0, 0), .firefox = ver(117, 0, 0), .safari = ver(17, 2, 0), .ios_saf = ver(17, 2, 0), .edge = ver(120, 0, 0) },
        .media_range_syntax => .{ .chrome = ver(104, 0, 0), .firefox = ver(63, 0, 0), .safari = ver(16, 4, 0), .ios_saf = ver(16, 4, 0), .edge = ver(104, 0, 0) },
        .not_selector_list => .{ .chrome = ver(88, 0, 0), .firefox = ver(84, 0, 0), .safari = ver(9, 0, 0), .ios_saf = ver(9, 0, 0), .edge = ver(88, 0, 0) },
        .is_selector => .{ .chrome = ver(88, 0, 0), .firefox = ver(78, 0, 0), .safari = ver(14, 0, 0), .ios_saf = ver(14, 0, 0), .edge = ver(88, 0, 0) },
        .logical_properties => .{ .chrome = ver(87, 0, 0), .firefox = ver(66, 0, 0), .safari = ver(14, 1, 0), .ios_saf = ver(14, 5, 0), .edge = ver(87, 0, 0) },
        .hex_alpha_colors => .{ .chrome = ver(62, 0, 0), .firefox = ver(49, 0, 0), .safari = ver(9, 1, 0), .ios_saf = ver(9, 3, 0), .edge = ver(79, 0, 0) },
        .space_separated_color_notation => .{ .chrome = ver(65, 0, 0), .firefox = ver(52, 0, 0), .safari = ver(12, 1, 0), .ios_saf = ver(12, 2, 0), .edge = ver(79, 0, 0) },
        .lab_colors => .{ .chrome = ver(111, 0, 0), .firefox = ver(113, 0, 0), .safari = ver(15, 0, 0), .ios_saf = ver(15, 0, 0), .edge = ver(111, 0, 0) },
        .oklab_colors => .{ .chrome = ver(111, 0, 0), .firefox = ver(113, 0, 0), .safari = ver(15, 4, 0), .ios_saf = ver(15, 4, 0), .edge = ver(111, 0, 0) },
        .p3_colors => .{ .chrome = ver(111, 0, 0), .firefox = ver(113, 0, 0), .safari = ver(10, 0, 0), .ios_saf = ver(10, 0, 0), .edge = ver(111, 0, 0) },
        .color_function => .{ .chrome = ver(111, 0, 0), .firefox = ver(113, 0, 0), .safari = ver(15, 0, 0), .ios_saf = ver(15, 0, 0), .edge = ver(111, 0, 0) },
        .color_mix => .{ .chrome = ver(111, 0, 0), .firefox = ver(113, 0, 0), .safari = ver(16, 2, 0), .ios_saf = ver(16, 2, 0), .edge = ver(111, 0, 0) },
        .light_dark => .{ .chrome = ver(123, 0, 0), .firefox = ver(120, 0, 0), .safari = ver(17, 5, 0), .ios_saf = ver(17, 5, 0), .edge = ver(123, 0, 0) },
        .relative_colors => .{ .chrome = ver(119, 0, 0), .firefox = ver(128, 0, 0), .safari = ver(16, 4, 0), .ios_saf = ver(16, 4, 0), .edge = ver(119, 0, 0) },
        .double_position_gradients => .{ .chrome = ver(72, 0, 0), .firefox = ver(83, 0, 0), .safari = ver(12, 1, 0), .ios_saf = ver(12, 2, 0), .edge = ver(79, 0, 0) },
        .clamp_function => .{ .chrome = ver(79, 0, 0), .firefox = ver(75, 0, 0), .safari = ver(13, 1, 0), .ios_saf = ver(13, 4, 0), .edge = ver(79, 0, 0) },
        .custom_media_queries => .{}, // Not yet native in any browser; always compile when enabled
        .vendor_prefixes => .{ .chrome = ver(130, 0, 0), .firefox = ver(130, 0, 0), .safari = ver(18, 0, 0), .ios_saf = ver(18, 0, 0), .edge = ver(130, 0, 0) },
    };
}

pub const PrefixFlags = packed struct(u8) {
    webkit: bool = false,
    moz: bool = false,
    ms: bool = false,
    o: bool = false,
    _pad: u4 = 0,
};

pub fn shouldCompile(
    targets: Targets,
    include: Features,
    exclude: Features,
    feature: Feature,
) bool {
    const inc = switch (feature) {
        inline else => |f| @field(include, @tagName(f)),
    };
    const exc = switch (feature) {
        inline else => |f| @field(exclude, @tagName(f)),
    };
    if (exc) return false;
    if (inc) return true;
    if (!targets.isAnySet()) return false;

    const sup = featureSupport(feature);
    if (targets.chrome) |v| {
        if (sup.chrome == null or v < sup.chrome.?) return true;
    }
    if (targets.firefox) |v| {
        if (sup.firefox == null or v < sup.firefox.?) return true;
    }
    if (targets.safari) |v| {
        if (sup.safari == null or v < sup.safari.?) return true;
    }
    if (targets.ios_saf) |v| {
        if (sup.ios_saf == null or v < sup.ios_saf.?) return true;
    }
    if (targets.edge) |v| {
        if (sup.edge == null or v < sup.edge.?) return true;
    }
    if (targets.ie != null) return true;
    return false;
}

/// Returns which vendor prefixes are needed for a given CSS property under `targets`.
pub fn propertyPrefixes(targets: Targets, prop: []const u8) PrefixFlags {
    if (!targets.isAnySet()) return .{};
    var out: PrefixFlags = .{};

    const need_webkit = (targets.safari != null and targets.safari.? < ver(18, 0, 0)) or
        (targets.ios_saf != null and targets.ios_saf.? < ver(18, 0, 0)) or
        (targets.chrome != null and targets.chrome.? < ver(100, 0, 0));
    const need_moz = targets.firefox != null and targets.firefox.? < ver(100, 0, 0);
    const need_ms = targets.ie != null or (targets.edge != null and targets.edge.? < ver(79, 0, 0));

    if (std.ascii.eqlIgnoreCase(prop, "user-select")) {
        if (targets.safari != null or targets.ios_saf != null or need_webkit) out.webkit = true;
        if (need_moz) out.moz = true;
        if (need_ms) out.ms = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "backdrop-filter")) {
        if (targets.safari != null and targets.safari.? < ver(18, 0, 0)) out.webkit = true;
        if (targets.ios_saf != null and targets.ios_saf.? < ver(18, 0, 0)) out.webkit = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "appearance")) {
        if (need_webkit) out.webkit = true;
        if (need_moz) out.moz = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "clip-path")) {
        if (need_webkit) out.webkit = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "hyphens")) {
        if (targets.safari != null and targets.safari.? < ver(17, 0, 0)) out.webkit = true;
        if (targets.ios_saf != null and targets.ios_saf.? < ver(17, 0, 0)) out.webkit = true;
        if (need_ms) out.ms = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "tab-size")) {
        if (need_moz) out.moz = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "box-decoration-break")) {
        if (targets.chrome != null or targets.safari != null or targets.ios_saf != null) out.webkit = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "print-color-adjust")) {
        if (targets.chrome != null or targets.safari != null or targets.ios_saf != null) out.webkit = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "text-size-adjust")) {
        if (targets.ios_saf != null or need_webkit) out.webkit = true;
        if (need_moz) out.moz = true;
        if (need_ms) out.ms = true;
    } else if (std.ascii.startsWithIgnoreCase(prop, "mask-") or std.ascii.eqlIgnoreCase(prop, "mask")) {
        if (targets.chrome != null and targets.chrome.? < ver(120, 0, 0)) out.webkit = true;
        if (targets.safari != null and targets.safari.? < ver(15, 4, 0)) out.webkit = true;
        if (targets.ios_saf != null and targets.ios_saf.? < ver(15, 4, 0)) out.webkit = true;
    } else if (std.ascii.eqlIgnoreCase(prop, "text-decoration-skip-ink") or
        std.ascii.eqlIgnoreCase(prop, "line-clamp"))
    {
        if (need_webkit) out.webkit = true;
    }

    return out;
}

test "targets shouldCompile" {
    try std.testing.expect(shouldCompile(Targets.legacy_compat, .empty, .empty, .nesting));
    try std.testing.expect(shouldCompile(Targets.legacy_compat, .empty, .empty, .media_range_syntax));
    try std.testing.expect(shouldCompile(Targets.legacy_compat, .empty, .empty, .oklab_colors));
    try std.testing.expect(!shouldCompile(Targets.baseline_2026, .empty, .empty, .nesting));
    try std.testing.expect(!shouldCompile(Targets.baseline_2026, .empty, .empty, .oklab_colors));
    try std.testing.expect(shouldCompile(Targets.none, .{ .nesting = true }, .empty, .nesting));
    try std.testing.expect(!shouldCompile(Targets.legacy_compat, .empty, .{ .nesting = true }, .nesting));
}
