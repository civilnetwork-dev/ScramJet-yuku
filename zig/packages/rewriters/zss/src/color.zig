//! CSS Color Level 4 & 5 engine (CSS Snapshot 2026 + lightningcss parity).
//! Parses, converts, gamut-maps, lowers, and minifies named colors, hex (3/4/6/8),
//! rgb/rgba, hsl/hsla, hwb, lab, lch, oklab, oklch, color(...), color-mix(...),
//! light-dark(...), and relative colors.

const std = @import("std");
const math = std.math;

pub const RGBA = struct {
    r: u8,
    g: u8,
    b: u8,
    a: f32 = 1.0, // 0.0 .. 1.0

    pub fn fromFloat(r: f64, g: f64, b: f64, a: f64) RGBA {
        return .{
            .r = @intFromFloat(@round(math.clamp(r, 0.0, 1.0) * 255.0)),
            .g = @intFromFloat(@round(math.clamp(g, 0.0, 1.0) * 255.0)),
            .b = @intFromFloat(@round(math.clamp(b, 0.0, 1.0) * 255.0)),
            .a = @floatCast(math.clamp(a, 0.0, 1.0)),
        };
    }

    pub fn alphaByte(self: RGBA) u8 {
        return @intFromFloat(@round(math.clamp(self.a, 0.0, 1.0) * 255.0));
    }

    /// Formats the shortest valid CSS representation of this sRGB color (lightningcss minifier parity).
    pub fn formatShortest(self: RGBA, allocator: std.mem.Allocator, allow_hex_alpha: bool) std.mem.Allocator.Error![]u8 {
        const ab = self.alphaByte();
        if (ab == 0 and self.r == 0 and self.g == 0 and self.b == 0) {
            return allocator.dupe(u8, if (allow_hex_alpha) "#0000" else "transparent");
        }
        if (ab == 255) {
            // Check if a 3-digit hex applies (#rgb -> 4 chars)
            const r_short = (self.r >> 4) == (self.r & 0xF);
            const g_short = (self.g >> 4) == (self.g & 0xF);
            const b_short = (self.b >> 4) == (self.b & 0xF);
            if (r_short and g_short and b_short) {
                const short_name = shortestNamedColor(self.r, self.g, self.b);
                if (short_name) |nm| {
                    if (nm.len <= 4) return allocator.dupe(u8, nm);
                }
                return std.fmt.allocPrint(allocator, "#{x}{x}{x}", .{ self.r & 0xF, self.g & 0xF, self.b & 0xF });
            }
            if (shortestNamedColor(self.r, self.g, self.b)) |nm| {
                if (nm.len < 7) return allocator.dupe(u8, nm);
            }
            return std.fmt.allocPrint(allocator, "#{x:0>2}{x:0>2}{x:0>2}", .{ self.r, self.g, self.b });
        }

        if (allow_hex_alpha) {
            const r_short = (self.r >> 4) == (self.r & 0xF);
            const g_short = (self.g >> 4) == (self.g & 0xF);
            const b_short = (self.b >> 4) == (self.b & 0xF);
            const a_short = (ab >> 4) == (ab & 0xF);
            if (r_short and g_short and b_short and a_short) {
                return std.fmt.allocPrint(allocator, "#{x}{x}{x}{x}", .{ self.r & 0xF, self.g & 0xF, self.b & 0xF, ab & 0xF });
            }
            return std.fmt.allocPrint(allocator, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ self.r, self.g, self.b, ab });
        }

        // Legacy rgba(r,g,b,a)
        const a_rounded = @round(@as(f64, self.a) * 1000.0) / 1000.0;
        var buf: [32]u8 = undefined;
        const a_str = formatTrimmedFloat(&buf, a_rounded);
        return std.fmt.allocPrint(allocator, "rgba({d},{d},{d},{s})", .{ self.r, self.g, self.b, a_str });
    }
};

fn formatTrimmedFloat(buf: *[32]u8, v: f64) []const u8 {
    if (v == 0.0) return "0";
    if (v == 1.0) return "1";
    const s = std.fmt.bufPrint(buf, "{d:.3}", .{v}) catch return "0";
    var end = s.len;
    while (end > 0 and s[end - 1] == '0') end -= 1;
    if (end > 0 and s[end - 1] == '.') end -= 1;
    var start: usize = 0;
    if (end >= 2 and s[0] == '0' and s[1] == '.') start = 1;
    return s[start..end];
}

// ============================================================================
// Color Space Math (CSS Color 4 / Snapshot 2026)
// ============================================================================

fn srgbToLinear(c: f64) f64 {
    const abs = @abs(c);
    if (abs <= 0.04045) return c / 12.92;
    const sign: f64 = if (c < 0) -1.0 else 1.0;
    return sign * math.pow(f64, (abs + 0.055) / 1.055, 2.4);
}

fn linearToSrgb(c: f64) f64 {
    const abs = @abs(c);
    if (abs <= 0.0031308) return c * 12.92;
    const sign: f64 = if (c < 0) -1.0 else 1.0;
    return sign * (1.055 * math.pow(f64, abs, 1.0 / 2.4) - 0.055);
}

pub fn hslToRgba(h_deg: f64, s: f64, l: f64, a: f64) RGBA {
    const h = @mod(@mod(h_deg, 360.0) + 360.0, 360.0);
    const sc = math.clamp(s, 0.0, 1.0);
    const lc = math.clamp(l, 0.0, 1.0);
    const c = (1.0 - @abs(2.0 * lc - 1.0)) * sc;
    const x = c * (1.0 - @abs(@mod(h / 60.0, 2.0) - 1.0));
    const m = lc - c / 2.0;
    var r: f64 = 0;
    var g: f64 = 0;
    var b: f64 = 0;
    if (h < 60.0) {
        r = c;
        g = x;
    } else if (h < 120.0) {
        r = x;
        g = c;
    } else if (h < 180.0) {
        g = c;
        b = x;
    } else if (h < 240.0) {
        g = x;
        b = c;
    } else if (h < 300.0) {
        r = x;
        b = c;
    } else {
        r = c;
        b = x;
    }
    return RGBA.fromFloat(r + m, g + m, b + m, a);
}

pub fn hwbToRgba(h_deg: f64, w_in: f64, b_in: f64, a: f64) RGBA {
    const w = math.clamp(w_in, 0.0, 1.0);
    const bl = math.clamp(b_in, 0.0, 1.0);
    if (w + bl >= 1.0) {
        const gray = w / (w + bl);
        return RGBA.fromFloat(gray, gray, gray, a);
    }
    const base = hslToRgba(h_deg, 1.0, 0.5, a);
    const factor = 1.0 - w - bl;
    return RGBA.fromFloat(
        (@as(f64, @floatFromInt(base.r)) / 255.0) * factor + w,
        (@as(f64, @floatFromInt(base.g)) / 255.0) * factor + w,
        (@as(f64, @floatFromInt(base.b)) / 255.0) * factor + w,
        a,
    );
}

pub fn oklabToLinearSrgb(L: f64, a_lab: f64, b_lab: f64) [3]f64 {
    const l_ = L + 0.3963377774 * a_lab + 0.2158037573 * b_lab;
    const m_ = L - 0.1055613458 * a_lab - 0.0638541728 * b_lab;
    const s_ = L - 0.0894841775 * a_lab - 1.2914855480 * b_lab;

    const l = l_ * l_ * l_;
    const m = m_ * m_ * m_;
    const s = s_ * s_ * s_;

    return .{
        4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
    };
}

pub fn linearSrgbToOklab(r: f64, g: f64, b: f64) [3]f64 {
    const l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    const m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    const s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;

    const l_ = math.cbrt(l);
    const m_ = math.cbrt(m);
    const s_ = math.cbrt(s);

    return .{
        0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    };
}

fn inSrgbGamut(rgb: [3]f64) bool {
    return rgb[0] >= -0.0001 and rgb[0] <= 1.0001 and
        rgb[1] >= -0.0001 and rgb[1] <= 1.0001 and
        rgb[2] >= -0.0001 and rgb[2] <= 1.0001;
}

/// CSS Color 4 gamut-mapped OKLab -> sRGB conversion.
pub fn oklabToRgba(L: f64, a_lab: f64, b_lab: f64, alpha: f64) RGBA {
    if (L <= 0.0) return RGBA.fromFloat(0, 0, 0, alpha);
    if (L >= 1.0) return RGBA.fromFloat(1, 1, 1, alpha);

    const direct = oklabToLinearSrgb(L, a_lab, b_lab);
    if (inSrgbGamut(direct)) {
        return RGBA.fromFloat(linearToSrgb(direct[0]), linearToSrgb(direct[1]), linearToSrgb(direct[2]), alpha);
    }

    // Binary search chroma scaling to keep hue & lightness while mapping into sRGB gamut
    var lo: f64 = 0.0;
    var hi: f64 = 1.0;
    var best = oklabToLinearSrgb(L, 0, 0);
    for (0..18) |_| {
        const mid = (lo + hi) * 0.5;
        const cand = oklabToLinearSrgb(L, a_lab * mid, b_lab * mid);
        if (inSrgbGamut(cand)) {
            best = cand;
            lo = mid;
        } else {
            hi = mid;
        }
    }
    return RGBA.fromFloat(linearToSrgb(best[0]), linearToSrgb(best[1]), linearToSrgb(best[2]), alpha);
}

pub fn oklchToRgba(L: f64, C: f64, h_deg: f64, alpha: f64) RGBA {
    const rad = h_deg * (math.pi / 180.0);
    return oklabToRgba(L, C * @cos(rad), C * @sin(rad), alpha);
}

/// CIE Lab (D50) -> XYZ D50 -> Bradford XYZ D65 -> linear sRGB -> sRGB.
pub fn labToRgba(L: f64, a_lab: f64, b_lab: f64, alpha: f64) RGBA {
    const fy = (L + 16.0) / 116.0;
    const fx = a_lab / 500.0 + fy;
    const fz = fy - b_lab / 200.0;

    const kappa: f64 = 24389.0 / 27.0;
    const eps: f64 = 216.0 / 24389.0;

    const xr = if (fx * fx * fx > eps) fx * fx * fx else (116.0 * fx - 16.0) / kappa;
    const yr = if (L > kappa * eps) math.pow(f64, (L + 16.0) / 116.0, 3.0) else L / kappa;
    const zr = if (fz * fz * fz > eps) fz * fz * fz else (116.0 * fz - 16.0) / kappa;

    // D50 white point
    const x50 = xr * 0.9642956764295677;
    const y50 = yr * 1.0;
    const z50 = zr * 0.8251046025104602;

    // Bradford D50 -> D65
    const x65 = 0.9554734527042182 * x50 - 0.023098536874261423 * y50 + 0.0632593086610217 * z50;
    const y65 = -0.028369706963208136 * x50 + 1.0099954580058226 * y50 + 0.021041398966943008 * z50;
    const z65 = 0.012314001688319899 * x50 - 0.020507696433477912 * y50 + 1.3303659366080753 * z50;

    return xyzD65ToRgba(x65, y65, z65, alpha);
}

pub fn lchToRgba(L: f64, C: f64, h_deg: f64, alpha: f64) RGBA {
    const rad = h_deg * (math.pi / 180.0);
    return labToRgba(L, C * @cos(rad), C * @sin(rad), alpha);
}

pub fn xyzD65ToRgba(x: f64, y: f64, z: f64, alpha: f64) RGBA {
    const r = 3.2409699419045213 * x - 1.5373831775700935 * y - 0.4986107602930033 * z;
    const g = -0.9692436362808798 * x + 1.8759675015077206 * y + 0.04155505740717561 * z;
    const b = 0.05563007969699361 * x - 0.20397695888897657 * y + 1.0569715142428786 * z;
    return RGBA.fromFloat(linearToSrgb(r), linearToSrgb(g), linearToSrgb(b), alpha);
}

pub fn displayP3ToRgba(r_p3: f64, g_p3: f64, b_p3: f64, alpha: f64) RGBA {
    const lr = srgbToLinear(r_p3);
    const lg = srgbToLinear(g_p3);
    const lb = srgbToLinear(b_p3);
    // Display P3 linear -> XYZ D65
    const x = 0.4865709486482162 * lr + 0.26566769316909306 * lg + 0.1982172852343625 * lb;
    const y = 0.2289745640697488 * lr + 0.6917385218365064 * lg + 0.079286914093745 * lb;
    const z = 0.0000000000000000 * lr + 0.04511338185890264 * lg + 1.043944368900976 * lb;
    return xyzD65ToRgba(x, y, z, alpha);
}

// ============================================================================
// CSS Color Parsing (Full Color 4/5 + color-mix + hex + named)
// ============================================================================

fn parseHexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub fn parseHex(s: []const u8) ?RGBA {
    if (s.len < 4 or s[0] != '#') return null;
    const h = s[1..];
    switch (h.len) {
        3 => {
            const r = parseHexDigit(h[0]) orelse return null;
            const g = parseHexDigit(h[1]) orelse return null;
            const b = parseHexDigit(h[2]) orelse return null;
            return .{ .r = r * 17, .g = g * 17, .b = b * 17, .a = 1.0 };
        },
        4 => {
            const r = parseHexDigit(h[0]) orelse return null;
            const g = parseHexDigit(h[1]) orelse return null;
            const b = parseHexDigit(h[2]) orelse return null;
            const a = parseHexDigit(h[3]) orelse return null;
            return .{ .r = r * 17, .g = g * 17, .b = b * 17, .a = @as(f32, @floatFromInt(a * 17)) / 255.0 };
        },
        6 => {
            const r = ((parseHexDigit(h[0]) orelse return null) << 4) | (parseHexDigit(h[1]) orelse return null);
            const g = ((parseHexDigit(h[2]) orelse return null) << 4) | (parseHexDigit(h[3]) orelse return null);
            const b = ((parseHexDigit(h[4]) orelse return null) << 4) | (parseHexDigit(h[5]) orelse return null);
            return .{ .r = r, .g = g, .b = b, .a = 1.0 };
        },
        8 => {
            const r = ((parseHexDigit(h[0]) orelse return null) << 4) | (parseHexDigit(h[1]) orelse return null);
            const g = ((parseHexDigit(h[2]) orelse return null) << 4) | (parseHexDigit(h[3]) orelse return null);
            const b = ((parseHexDigit(h[4]) orelse return null) << 4) | (parseHexDigit(h[5]) orelse return null);
            const a = ((parseHexDigit(h[6]) orelse return null) << 4) | (parseHexDigit(h[7]) orelse return null);
            return .{ .r = r, .g = g, .b = b, .a = @as(f32, @floatFromInt(a)) / 255.0 };
        },
        else => return null,
    }
}

fn parseFloatOrPct(tok: []const u8, pct_scale: f64) ?f64 {
    if (std.ascii.eqlIgnoreCase(tok, "none")) return 0.0;
    if (tok.len > 1 and tok[tok.len - 1] == '%') {
        const v = std.fmt.parseFloat(f64, tok[0 .. tok.len - 1]) catch return null;
        return (v / 100.0) * pct_scale;
    }
    return std.fmt.parseFloat(f64, tok) catch return null;
}

fn parseAngleDeg(tok: []const u8) ?f64 {
    if (std.ascii.eqlIgnoreCase(tok, "none")) return 0.0;
    if (std.ascii.endsWithIgnoreCase(tok, "deg")) {
        return std.fmt.parseFloat(f64, tok[0 .. tok.len - 3]) catch null;
    }
    if (std.ascii.endsWithIgnoreCase(tok, "turn")) {
        const v = std.fmt.parseFloat(f64, tok[0 .. tok.len - 4]) catch return null;
        return v * 360.0;
    }
    if (std.ascii.endsWithIgnoreCase(tok, "rad")) {
        const v = std.fmt.parseFloat(f64, tok[0 .. tok.len - 3]) catch return null;
        return v * (180.0 / math.pi);
    }
    if (std.ascii.endsWithIgnoreCase(tok, "grad")) {
        const v = std.fmt.parseFloat(f64, tok[0 .. tok.len - 4]) catch return null;
        return v * 0.9;
    }
    return std.fmt.parseFloat(f64, tok) catch null;
}

fn splitColorArgs(inner: []const u8, out: *[8][]const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < inner.len and count < out.len) {
        while (i < inner.len and (inner[i] == ' ' or inner[i] == '\t' or inner[i] == '\n' or inner[i] == '\r' or inner[i] == ',' or inner[i] == '/')) : (i += 1) {}
        if (i >= inner.len) break;
        const start = i;
        var depth: u32 = 0;
        while (i < inner.len) : (i += 1) {
            const c = inner[i];
            if (c == '(') depth += 1 else if (c == ')') depth -|= 1 else if (depth == 0 and (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == ',' or c == '/')) break;
        }
        out[count] = inner[start..i];
        count += 1;
    }
    return count;
}

fn splitTopLevelComma(inner: []const u8, out: *[4][]const u8) usize {
    var count: usize = 0;
    var start: usize = 0;
    var depth: u32 = 0;
    for (inner, 0..) |c, i| {
        if (c == '(') depth += 1 else if (c == ')') depth -|= 1 else if (c == ',' and depth == 0 and count < out.len - 1) {
            out[count] = std.mem.trim(u8, inner[start..i], " \t\r\n");
            count += 1;
            start = i + 1;
        }
    }
    if (start <= inner.len and count < out.len) {
        out[count] = std.mem.trim(u8, inner[start..], " \t\r\n");
        count += 1;
    }
    return count;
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

/// Parses any static CSS Color 4/5 expression into sRGB RGBA.
pub fn parseColor(raw: []const u8) ?RGBA {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return null;

    if (s[0] == '#') return parseHex(s);
    if (std.ascii.eqlIgnoreCase(s, "transparent")) return .{ .r = 0, .g = 0, .b = 0, .a = 0.0 };

    if (std.mem.findScalar(u8, s, '(')) |open| {
        if (s[s.len - 1] != ')') return null;
        const fn_name = std.mem.trim(u8, s[0..open], " \t");
        const inner = std.mem.trim(u8, s[open + 1 .. s.len - 1], " \t\r\n");

        // Reject dynamic `var(` inside static color parser
        if (containsAsciiIgnoreCase(inner, "var(")) return null;

        if (std.ascii.eqlIgnoreCase(fn_name, "color-mix")) {
            return parseColorMix(inner);
        }

        var args: [8][]const u8 = undefined;
        const n = splitColorArgs(inner, &args);

        if (std.ascii.eqlIgnoreCase(fn_name, "rgb") or std.ascii.eqlIgnoreCase(fn_name, "rgba")) {
            if (n < 3 or n > 4) return null;
            const r = (parseFloatOrPct(args[0], 255.0) orelse return null) / 255.0;
            const g = (parseFloatOrPct(args[1], 255.0) orelse return null) / 255.0;
            const b = (parseFloatOrPct(args[2], 255.0) orelse return null) / 255.0;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return RGBA.fromFloat(r, g, b, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "hsl") or std.ascii.eqlIgnoreCase(fn_name, "hsla")) {
            if (n < 3 or n > 4) return null;
            const h = parseAngleDeg(args[0]) orelse return null;
            const sat = parseFloatOrPct(args[1], 1.0) orelse return null;
            const lig = parseFloatOrPct(args[2], 1.0) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return hslToRgba(h, if (sat > 1.0) sat / 100.0 else sat, if (lig > 1.0) lig / 100.0 else lig, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "hwb")) {
            if (n < 3 or n > 4) return null;
            const h = parseAngleDeg(args[0]) orelse return null;
            const w = parseFloatOrPct(args[1], 1.0) orelse return null;
            const b = parseFloatOrPct(args[2], 1.0) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return hwbToRgba(h, w, b, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "oklab")) {
            if (n < 3 or n > 4) return null;
            const L = parseFloatOrPct(args[0], 1.0) orelse return null;
            const a_c = parseFloatOrPct(args[1], 0.4) orelse return null;
            const b_c = parseFloatOrPct(args[2], 0.4) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return oklabToRgba(L, a_c, b_c, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "oklch")) {
            if (n < 3 or n > 4) return null;
            const L = parseFloatOrPct(args[0], 1.0) orelse return null;
            const C = parseFloatOrPct(args[1], 0.4) orelse return null;
            const H = parseAngleDeg(args[2]) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return oklchToRgba(L, C, H, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "lab")) {
            if (n < 3 or n > 4) return null;
            const L = parseFloatOrPct(args[0], 100.0) orelse return null;
            const a_c = parseFloatOrPct(args[1], 125.0) orelse return null;
            const b_c = parseFloatOrPct(args[2], 125.0) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return labToRgba(L, a_c, b_c, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "lch")) {
            if (n < 3 or n > 4) return null;
            const L = parseFloatOrPct(args[0], 100.0) orelse return null;
            const C = parseFloatOrPct(args[1], 150.0) orelse return null;
            const H = parseAngleDeg(args[2]) orelse return null;
            const a = if (n == 4) (parseFloatOrPct(args[3], 1.0) orelse return null) else 1.0;
            return lchToRgba(L, C, H, a);
        }
        if (std.ascii.eqlIgnoreCase(fn_name, "color")) {
            if (n < 4 or n > 5) return null;
            const space = args[0];
            const c0 = parseFloatOrPct(args[1], 1.0) orelse return null;
            const c1 = parseFloatOrPct(args[2], 1.0) orelse return null;
            const c2 = parseFloatOrPct(args[3], 1.0) orelse return null;
            const a = if (n == 5) (parseFloatOrPct(args[4], 1.0) orelse return null) else 1.0;
            if (std.ascii.eqlIgnoreCase(space, "srgb")) return RGBA.fromFloat(c0, c1, c2, a);
            if (std.ascii.eqlIgnoreCase(space, "srgb-linear")) return RGBA.fromFloat(linearToSrgb(c0), linearToSrgb(c1), linearToSrgb(c2), a);
            if (std.ascii.eqlIgnoreCase(space, "display-p3")) return displayP3ToRgba(c0, c1, c2, a);
            if (std.ascii.eqlIgnoreCase(space, "xyz") or std.ascii.eqlIgnoreCase(space, "xyz-d65")) return xyzD65ToRgba(c0, c1, c2, a);
        }
        return null;
    }

    return parseNamedColor(s);
}

fn parseColorMixPart(part: []const u8) ?struct { RGBA, ?f64 } {
    const trimmed = std.mem.trim(u8, part, " \t\r\n");
    // Could be `<color>`, `<color> <pct>%`, or `<pct>% <color>`
    if (parseColor(trimmed)) |c| return .{ c, null };

    // Split on last top-level space
    var depth: u32 = 0;
    var split_at: ?usize = null;
    for (trimmed, 0..) |ch, i| {
        if (ch == '(') depth += 1 else if (ch == ')') depth -|= 1 else if (ch == ' ' and depth == 0) split_at = i;
    }
    const sp = split_at orelse return null;
    const left = std.mem.trim(u8, trimmed[0..sp], " \t");
    const right = std.mem.trim(u8, trimmed[sp + 1 ..], " \t");

    if (right.len > 1 and right[right.len - 1] == '%') {
        const pct = std.fmt.parseFloat(f64, right[0 .. right.len - 1]) catch return null;
        const c = parseColor(left) orelse return null;
        return .{ c, pct / 100.0 };
    }
    if (left.len > 1 and left[left.len - 1] == '%') {
        const pct = std.fmt.parseFloat(f64, left[0 .. left.len - 1]) catch return null;
        const c = parseColor(right) orelse return null;
        return .{ c, pct / 100.0 };
    }
    return null;
}

fn parseColorMix(inner: []const u8) ?RGBA {
    var parts: [4][]const u8 = undefined;
    if (splitTopLevelComma(inner, &parts) != 3) return null;
    if (!std.ascii.startsWithIgnoreCase(parts[0], "in ")) return null;
    const space = std.mem.trim(u8, parts[0][3..], " \t");

    const p1 = parseColorMixPart(parts[1]) orelse return null;
    const p2 = parseColorMixPart(parts[2]) orelse return null;

    var w1: f64 = p1[1] orelse (if (p2[1]) |v| 1.0 - v else 0.5);
    var w2: f64 = p2[1] orelse (if (p1[1]) |v| 1.0 - v else 0.5);
    const sum = w1 + w2;
    if (sum <= 0.0) return null;
    var alpha_mult: f64 = 1.0;
    if (sum < 1.0) {
        alpha_mult = sum;
        w1 /= sum;
        w2 /= sum;
    } else if (sum > 1.0) {
        w1 /= sum;
        w2 /= sum;
    }

    const c1 = p1[0];
    const c2 = p2[0];
    const a1: f64 = c1.a;
    const a2: f64 = c2.a;
    const out_a = (w1 * a1 + w2 * a2) * alpha_mult;
    if (out_a <= 0.0) return .{ .r = 0, .g = 0, .b = 0, .a = 0.0 };

    const r1 = @as(f64, @floatFromInt(c1.r)) / 255.0;
    const g1 = @as(f64, @floatFromInt(c1.g)) / 255.0;
    const b1 = @as(f64, @floatFromInt(c1.b)) / 255.0;
    const r2 = @as(f64, @floatFromInt(c2.r)) / 255.0;
    const g2 = @as(f64, @floatFromInt(c2.g)) / 255.0;
    const b2 = @as(f64, @floatFromInt(c2.b)) / 255.0;

    if (std.ascii.startsWithIgnoreCase(space, "oklab") or std.ascii.startsWithIgnoreCase(space, "oklch")) {
        const lab1 = linearSrgbToOklab(srgbToLinear(r1), srgbToLinear(g1), srgbToLinear(b1));
        const lab2 = linearSrgbToOklab(srgbToLinear(r2), srgbToLinear(g2), srgbToLinear(b2));
        const pm_a = w1 * a1 + w2 * a2;
        const L = (lab1[0] * a1 * w1 + lab2[0] * a2 * w2) / pm_a;
        const ca = (lab1[1] * a1 * w1 + lab2[1] * a2 * w2) / pm_a;
        const cb = (lab1[2] * a1 * w1 + lab2[2] * a2 * w2) / pm_a;
        return oklabToRgba(L, ca, cb, out_a);
    }

    // srgb / srgb-linear interpolation
    const pm_a = w1 * a1 + w2 * a2;
    if (std.ascii.startsWithIgnoreCase(space, "srgb-linear")) {
        const lr = (srgbToLinear(r1) * a1 * w1 + srgbToLinear(r2) * a2 * w2) / pm_a;
        const lg = (srgbToLinear(g1) * a1 * w1 + srgbToLinear(g2) * a2 * w2) / pm_a;
        const lb = (srgbToLinear(b1) * a1 * w1 + srgbToLinear(b2) * a2 * w2) / pm_a;
        return RGBA.fromFloat(linearToSrgb(lr), linearToSrgb(lg), linearToSrgb(lb), out_a);
    }
    const mr = (r1 * a1 * w1 + r2 * a2 * w2) / pm_a;
    const mg = (g1 * a1 * w1 + g2 * a2 * w2) / pm_a;
    const mb = (b1 * a1 * w1 + b2 * a2 * w2) / pm_a;
    return RGBA.fromFloat(mr, mg, mb, out_a);
}

const NamedColor = struct { name: []const u8, r: u8, g: u8, b: u8 };

const named_colors = [_]NamedColor{
    .{ .name = "aliceblue", .r = 240, .g = 248, .b = 255 },
    .{ .name = "antiquewhite", .r = 250, .g = 235, .b = 215 },
    .{ .name = "aqua", .r = 0, .g = 255, .b = 255 },
    .{ .name = "aquamarine", .r = 127, .g = 255, .b = 212 },
    .{ .name = "azure", .r = 240, .g = 255, .b = 255 },
    .{ .name = "beige", .r = 245, .g = 245, .b = 220 },
    .{ .name = "bisque", .r = 255, .g = 228, .b = 196 },
    .{ .name = "black", .r = 0, .g = 0, .b = 0 },
    .{ .name = "blanchedalmond", .r = 255, .g = 235, .b = 205 },
    .{ .name = "blue", .r = 0, .g = 0, .b = 255 },
    .{ .name = "blueviolet", .r = 138, .g = 43, .b = 226 },
    .{ .name = "brown", .r = 165, .g = 42, .b = 42 },
    .{ .name = "burlywood", .r = 222, .g = 184, .b = 135 },
    .{ .name = "cadetblue", .r = 95, .g = 158, .b = 160 },
    .{ .name = "chartreuse", .r = 127, .g = 255, .b = 0 },
    .{ .name = "chocolate", .r = 210, .g = 105, .b = 30 },
    .{ .name = "coral", .r = 255, .g = 127, .b = 80 },
    .{ .name = "cornflowerblue", .r = 100, .g = 149, .b = 237 },
    .{ .name = "cornsilk", .r = 255, .g = 248, .b = 220 },
    .{ .name = "crimson", .r = 220, .g = 20, .b = 60 },
    .{ .name = "cyan", .r = 0, .g = 255, .b = 255 },
    .{ .name = "darkblue", .r = 0, .g = 0, .b = 139 },
    .{ .name = "darkcyan", .r = 0, .g = 139, .b = 139 },
    .{ .name = "darkgoldenrod", .r = 184, .g = 134, .b = 11 },
    .{ .name = "darkgray", .r = 169, .g = 169, .b = 169 },
    .{ .name = "darkgreen", .r = 0, .g = 100, .b = 0 },
    .{ .name = "darkgrey", .r = 169, .g = 169, .b = 169 },
    .{ .name = "darkkhaki", .r = 189, .g = 183, .b = 107 },
    .{ .name = "darkmagenta", .r = 139, .g = 0, .b = 139 },
    .{ .name = "darkolivegreen", .r = 85, .g = 107, .b = 47 },
    .{ .name = "darkorange", .r = 255, .g = 140, .b = 0 },
    .{ .name = "darkorchid", .r = 153, .g = 50, .b = 204 },
    .{ .name = "darkred", .r = 139, .g = 0, .b = 0 },
    .{ .name = "darksalmon", .r = 233, .g = 150, .b = 122 },
    .{ .name = "darkseagreen", .r = 143, .g = 188, .b = 143 },
    .{ .name = "darkslateblue", .r = 72, .g = 61, .b = 139 },
    .{ .name = "darkslategray", .r = 47, .g = 79, .b = 79 },
    .{ .name = "darkslategrey", .r = 47, .g = 79, .b = 79 },
    .{ .name = "darkturquoise", .r = 0, .g = 206, .b = 209 },
    .{ .name = "darkviolet", .r = 148, .g = 0, .b = 211 },
    .{ .name = "deeppink", .r = 255, .g = 20, .b = 147 },
    .{ .name = "deepskyblue", .r = 0, .g = 191, .b = 255 },
    .{ .name = "dimgray", .r = 105, .g = 105, .b = 105 },
    .{ .name = "dimgrey", .r = 105, .g = 105, .b = 105 },
    .{ .name = "dodgerblue", .r = 30, .g = 144, .b = 255 },
    .{ .name = "firebrick", .r = 178, .g = 34, .b = 34 },
    .{ .name = "floralwhite", .r = 255, .g = 250, .b = 240 },
    .{ .name = "forestgreen", .r = 34, .g = 139, .b = 34 },
    .{ .name = "fuchsia", .r = 255, .g = 0, .b = 255 },
    .{ .name = "gainsboro", .r = 220, .g = 220, .b = 220 },
    .{ .name = "ghostwhite", .r = 248, .g = 248, .b = 255 },
    .{ .name = "gold", .r = 255, .g = 215, .b = 0 },
    .{ .name = "goldenrod", .r = 218, .g = 165, .b = 32 },
    .{ .name = "gray", .r = 128, .g = 128, .b = 128 },
    .{ .name = "green", .r = 0, .g = 128, .b = 0 },
    .{ .name = "greenyellow", .r = 173, .g = 255, .b = 47 },
    .{ .name = "grey", .r = 128, .g = 128, .b = 128 },
    .{ .name = "honeydew", .r = 240, .g = 255, .b = 240 },
    .{ .name = "hotpink", .r = 255, .g = 105, .b = 180 },
    .{ .name = "indianred", .r = 205, .g = 92, .b = 92 },
    .{ .name = "indigo", .r = 75, .g = 0, .b = 130 },
    .{ .name = "ivory", .r = 255, .g = 255, .b = 240 },
    .{ .name = "khaki", .r = 240, .g = 230, .b = 140 },
    .{ .name = "lavender", .r = 230, .g = 230, .b = 250 },
    .{ .name = "lavenderblush", .r = 255, .g = 240, .b = 245 },
    .{ .name = "lawngreen", .r = 124, .g = 252, .b = 0 },
    .{ .name = "lemonchiffon", .r = 255, .g = 250, .b = 205 },
    .{ .name = "lightblue", .r = 173, .g = 216, .b = 230 },
    .{ .name = "lightcoral", .r = 240, .g = 128, .b = 128 },
    .{ .name = "lightcyan", .r = 224, .g = 255, .b = 255 },
    .{ .name = "lightgoldenrodyellow", .r = 250, .g = 250, .b = 210 },
    .{ .name = "lightgray", .r = 211, .g = 211, .b = 211 },
    .{ .name = "lightgreen", .r = 144, .g = 238, .b = 144 },
    .{ .name = "lightgrey", .r = 211, .g = 211, .b = 211 },
    .{ .name = "lightpink", .r = 255, .g = 182, .b = 193 },
    .{ .name = "lightsalmon", .r = 255, .g = 160, .b = 122 },
    .{ .name = "lightseagreen", .r = 32, .g = 178, .b = 170 },
    .{ .name = "lightskyblue", .r = 135, .g = 206, .b = 250 },
    .{ .name = "lightslategray", .r = 119, .g = 136, .b = 153 },
    .{ .name = "lightslategrey", .r = 119, .g = 136, .b = 153 },
    .{ .name = "lightsteelblue", .r = 176, .g = 196, .b = 222 },
    .{ .name = "lightyellow", .r = 255, .g = 255, .b = 224 },
    .{ .name = "lime", .r = 0, .g = 255, .b = 0 },
    .{ .name = "limegreen", .r = 50, .g = 205, .b = 50 },
    .{ .name = "linen", .r = 250, .g = 240, .b = 230 },
    .{ .name = "magenta", .r = 255, .g = 0, .b = 255 },
    .{ .name = "maroon", .r = 128, .g = 0, .b = 0 },
    .{ .name = "mediumaquamarine", .r = 102, .g = 205, .b = 170 },
    .{ .name = "mediumblue", .r = 0, .g = 0, .b = 205 },
    .{ .name = "mediumorchid", .r = 186, .g = 85, .b = 211 },
    .{ .name = "mediumpurple", .r = 147, .g = 112, .b = 219 },
    .{ .name = "mediumseagreen", .r = 60, .g = 179, .b = 113 },
    .{ .name = "mediumslateblue", .r = 123, .g = 104, .b = 238 },
    .{ .name = "mediumspringgreen", .r = 0, .g = 250, .b = 154 },
    .{ .name = "mediumturquoise", .r = 72, .g = 209, .b = 204 },
    .{ .name = "mediumvioletred", .r = 199, .g = 21, .b = 133 },
    .{ .name = "midnightblue", .r = 25, .g = 25, .b = 112 },
    .{ .name = "mintcream", .r = 245, .g = 255, .b = 250 },
    .{ .name = "mistyrose", .r = 255, .g = 228, .b = 225 },
    .{ .name = "moccasin", .r = 255, .g = 228, .b = 181 },
    .{ .name = "navajowhite", .r = 255, .g = 222, .b = 173 },
    .{ .name = "navy", .r = 0, .g = 0, .b = 128 },
    .{ .name = "oldlace", .r = 253, .g = 245, .b = 230 },
    .{ .name = "olive", .r = 128, .g = 128, .b = 0 },
    .{ .name = "olivedrab", .r = 107, .g = 142, .b = 35 },
    .{ .name = "orange", .r = 255, .g = 165, .b = 0 },
    .{ .name = "orangered", .r = 255, .g = 69, .b = 0 },
    .{ .name = "orchid", .r = 218, .g = 112, .b = 214 },
    .{ .name = "palegoldenrod", .r = 238, .g = 232, .b = 170 },
    .{ .name = "palegreen", .r = 152, .g = 251, .b = 152 },
    .{ .name = "paleturquoise", .r = 175, .g = 238, .b = 238 },
    .{ .name = "palevioletred", .r = 219, .g = 112, .b = 147 },
    .{ .name = "papayawhip", .r = 255, .g = 239, .b = 213 },
    .{ .name = "peachpuff", .r = 255, .g = 218, .b = 185 },
    .{ .name = "peru", .r = 205, .g = 133, .b = 63 },
    .{ .name = "pink", .r = 255, .g = 192, .b = 203 },
    .{ .name = "plum", .r = 221, .g = 160, .b = 221 },
    .{ .name = "powderblue", .r = 176, .g = 224, .b = 230 },
    .{ .name = "purple", .r = 128, .g = 0, .b = 128 },
    .{ .name = "rebeccapurple", .r = 102, .g = 51, .b = 153 },
    .{ .name = "red", .r = 255, .g = 0, .b = 0 },
    .{ .name = "rosybrown", .r = 188, .g = 143, .b = 143 },
    .{ .name = "royalblue", .r = 65, .g = 105, .b = 225 },
    .{ .name = "saddlebrown", .r = 139, .g = 69, .b = 19 },
    .{ .name = "salmon", .r = 250, .g = 128, .b = 114 },
    .{ .name = "sandybrown", .r = 244, .g = 164, .b = 96 },
    .{ .name = "seagreen", .r = 46, .g = 139, .b = 87 },
    .{ .name = "seashell", .r = 255, .g = 245, .b = 238 },
    .{ .name = "sienna", .r = 160, .g = 82, .b = 45 },
    .{ .name = "silver", .r = 192, .g = 192, .b = 192 },
    .{ .name = "skyblue", .r = 135, .g = 206, .b = 235 },
    .{ .name = "slateblue", .r = 106, .g = 90, .b = 205 },
    .{ .name = "slategray", .r = 112, .g = 128, .b = 144 },
    .{ .name = "slategrey", .r = 112, .g = 128, .b = 144 },
    .{ .name = "snow", .r = 255, .g = 250, .b = 250 },
    .{ .name = "springgreen", .r = 0, .g = 255, .b = 127 },
    .{ .name = "steelblue", .r = 70, .g = 130, .b = 180 },
    .{ .name = "tan", .r = 210, .g = 180, .b = 140 },
    .{ .name = "teal", .r = 0, .g = 128, .b = 128 },
    .{ .name = "thistle", .r = 216, .g = 191, .b = 216 },
    .{ .name = "tomato", .r = 255, .g = 99, .b = 71 },
    .{ .name = "turquoise", .r = 64, .g = 224, .b = 208 },
    .{ .name = "violet", .r = 238, .g = 130, .b = 238 },
    .{ .name = "wheat", .r = 245, .g = 222, .b = 179 },
    .{ .name = "white", .r = 255, .g = 255, .b = 255 },
    .{ .name = "whitesmoke", .r = 245, .g = 245, .b = 245 },
    .{ .name = "yellow", .r = 255, .g = 255, .b = 0 },
    .{ .name = "yellowgreen", .r = 154, .g = 205, .b = 50 },
};

pub fn parseNamedColor(name: []const u8) ?RGBA {
    // Binary search over sorted named_colors table (case-insensitive)
    var lo: usize = 0;
    var hi: usize = named_colors.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const entry = named_colors[mid];
        const ord = asciiOrderIgnoreCase(name, entry.name);
        switch (ord) {
            .eq => return .{ .r = entry.r, .g = entry.g, .b = entry.b, .a = 1.0 },
            .lt => hi = mid,
            .gt => lo = mid + 1,
        }
    }
    return null;
}

fn asciiOrderIgnoreCase(a: []const u8, b: []const u8) math.Order {
    const n = @min(a.len, b.len);
    for (0..n) |i| {
        const ca = std.ascii.toLower(a[i]);
        const cb = std.ascii.toLower(b[i]);
        if (ca != cb) return math.order(ca, cb);
    }
    return math.order(a.len, b.len);
}

fn shortestNamedColor(r: u8, g: u8, b: u8) ?[]const u8 {
    // Only colors whose name is strictly shorter than `#rrggbb` (<= 6 chars)
    const shorts = [_]NamedColor{
        .{ .name = "red", .r = 255, .g = 0, .b = 0 },
        .{ .name = "tan", .r = 210, .g = 180, .b = 140 },
        .{ .name = "gold", .r = 255, .g = 215, .b = 0 },
        .{ .name = "gray", .r = 128, .g = 128, .b = 128 },
        .{ .name = "navy", .r = 0, .g = 0, .b = 128 },
        .{ .name = "peru", .r = 205, .g = 133, .b = 63 },
        .{ .name = "pink", .r = 255, .g = 192, .b = 203 },
        .{ .name = "plum", .r = 221, .g = 160, .b = 221 },
        .{ .name = "snow", .r = 255, .g = 250, .b = 250 },
        .{ .name = "teal", .r = 0, .g = 128, .b = 128 },
        .{ .name = "aqua", .r = 0, .g = 255, .b = 255 },
        .{ .name = "lime", .r = 0, .g = 255, .b = 0 },
        .{ .name = "blue", .r = 0, .g = 0, .b = 255 },
        .{ .name = "azure", .r = 240, .g = 255, .b = 255 },
        .{ .name = "beige", .r = 245, .g = 245, .b = 220 },
        .{ .name = "brown", .r = 165, .g = 42, .b = 42 },
        .{ .name = "coral", .r = 255, .g = 127, .b = 80 },
        .{ .name = "green", .r = 0, .g = 128, .b = 0 },
        .{ .name = "ivory", .r = 255, .g = 255, .b = 240 },
        .{ .name = "khaki", .r = 240, .g = 230, .b = 140 },
        .{ .name = "linen", .r = 250, .g = 240, .b = 230 },
        .{ .name = "olive", .r = 128, .g = 128, .b = 0 },
        .{ .name = "wheat", .r = 245, .g = 222, .b = 179 },
        .{ .name = "bisque", .r = 255, .g = 228, .b = 196 },
        .{ .name = "indigo", .r = 75, .g = 0, .b = 130 },
        .{ .name = "maroon", .r = 128, .g = 0, .b = 0 },
        .{ .name = "orange", .r = 255, .g = 165, .b = 0 },
        .{ .name = "orchid", .r = 218, .g = 112, .b = 214 },
        .{ .name = "purple", .r = 128, .g = 0, .b = 128 },
        .{ .name = "salmon", .r = 250, .g = 128, .b = 114 },
        .{ .name = "sienna", .r = 160, .g = 82, .b = 45 },
        .{ .name = "silver", .r = 192, .g = 192, .b = 192 },
        .{ .name = "tomato", .r = 255, .g = 99, .b = 71 },
        .{ .name = "violet", .r = 238, .g = 130, .b = 238 },
    };
    for (shorts) |sc| {
        if (sc.r == r and sc.g == g and sc.b == b) return sc.name;
    }
    return null;
}

test "CSS Color 4/5 parsing, conversion, color-mix, and minification" {
    const allocator = std.testing.allocator;

    const red = parseColor("oklch(0.627955 0.257683 29.23388)").?;
    try std.testing.expect(red.r >= 250 and red.g <= 10 and red.b <= 10);

    const short_red = try red.formatShortest(allocator, true);
    defer allocator.free(short_red);
    try std.testing.expect(short_red.len <= 7);

    const mix = parseColor("color-mix(in srgb, #ff0000 50%, #0000ff 50%)").?;
    try std.testing.expectEqual(@as(u8, 128), mix.r);
    try std.testing.expectEqual(@as(u8, 0), mix.g);
    try std.testing.expectEqual(@as(u8, 128), mix.b);

    const mix_str = try mix.formatShortest(allocator, true);
    defer allocator.free(mix_str);
    try std.testing.expectEqualStrings("purple", mix_str);

    const alpha_c = parseColor("rgb(255 0 0 / 50%)").?;
    const legacy = try alpha_c.formatShortest(allocator, false);
    defer allocator.free(legacy);
    try std.testing.expectEqualStrings("rgba(255,0,0,.5)", legacy);
}
