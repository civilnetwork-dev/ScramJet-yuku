//! Pure-Zig SemVer 2.0.0 parser, comparator, and range evaluator replacing `semver`.

const std = @import("std");

pub const SemVer = struct {
    major: u64,
    minor: u64,
    patch: u64,
    prerelease: []const u8 = "",
    build: []const u8 = "",

    pub fn parse(raw: []const u8) ?SemVer {
        var s = std.mem.trim(u8, raw, " \t\r\n");
        if (s.len == 0) return null;
        if (s[0] == 'v' or s[0] == 'V' or s[0] == '=') s = s[1..];
        if (s.len == 0) return null;

        var build: []const u8 = "";
        if (std.mem.findScalar(u8, s, '+')) |plus| {
            build = s[plus + 1 ..];
            s = s[0..plus];
            if (build.len == 0) return null;
        }

        var pre: []const u8 = "";
        if (std.mem.findScalar(u8, s, '-')) |dash| {
            pre = s[dash + 1 ..];
            s = s[0..dash];
            if (pre.len == 0) return null;
        }

        var it = std.mem.splitScalar(u8, s, '.');
        const maj_s = it.next() orelse return null;
        const min_s = it.next() orelse return null;
        const pat_s = it.next() orelse return null;
        if (it.next() != null) return null;

        const maj = parseNumericId(maj_s) orelse return null;
        const min = parseNumericId(min_s) orelse return null;
        const pat = parseNumericId(pat_s) orelse return null;

        if (pre.len > 0) {
            var pre_it = std.mem.splitScalar(u8, pre, '.');
            while (pre_it.next()) |id| {
                if (id.len == 0) return null;
                for (id) |b| {
                    if (!std.ascii.isAlphanumeric(b) and b != '-') return null;
                }
            }
        }

        return .{
            .major = maj,
            .minor = min,
            .patch = pat,
            .prerelease = pre,
            .build = build,
        };
    }

    pub fn order(a: SemVer, b: SemVer) std.math.Order {
        if (a.major != b.major) return std.math.order(a.major, b.major);
        if (a.minor != b.minor) return std.math.order(a.minor, b.minor);
        if (a.patch != b.patch) return std.math.order(a.patch, b.patch);

        if (a.prerelease.len == 0 and b.prerelease.len == 0) return .eq;
        if (a.prerelease.len == 0) return .gt;
        if (b.prerelease.len == 0) return .lt;

        var ia = std.mem.splitScalar(u8, a.prerelease, '.');
        var ib = std.mem.splitScalar(u8, b.prerelease, '.');
        while (true) {
            const pa = ia.next();
            const pb = ib.next();
            if (pa == null and pb == null) return .eq;
            if (pa == null) return .lt;
            if (pb == null) return .gt;
            const sa = pa.?;
            const sb = pb.?;
            const na = parseAllDigits(sa);
            const nb = parseAllDigits(sb);
            const ord: std.math.Order = if (na != null and nb != null)
                std.math.order(na.?, nb.?)
            else if (na != null)
                .lt
            else if (nb != null)
                .gt
            else
                std.mem.order(u8, sa, sb);
            if (ord != .eq) return ord;
        }
    }

    /// ScramJet controller/utils compatibility check: prereleases must match exactly;
    /// stable releases match when `major.minor` match (any patch).
    pub fn isRuntimeCompatible(expected: SemVer, actual: SemVer) bool {
        if (expected.prerelease.len > 0 or actual.prerelease.len > 0) {
            return expected.order(actual) == .eq;
        }
        return expected.major == actual.major and expected.minor == actual.minor;
    }
};

fn parseNumericId(s: []const u8) ?u64 {
    if (s.len == 0) return null;
    if (s.len > 1 and s[0] == '0') return null;
    return parseAllDigits(s);
}

fn parseAllDigits(s: []const u8) ?u64 {
    if (s.len == 0) return null;
    var val: u64 = 0;
    for (s) |b| {
        if (b < '0' or b > '9') return null;
        val = std.math.mul(u64, val, 10) catch return null;
        val = std.math.add(u64, val, b - '0') catch return null;
    }
    return val;
}

/// Evaluates an npm-style SemVer range (`||` union of space-separated comparators:
/// `^`, `~`, `>=`, `<=`, `>`, `<`, `=`, `*`, `x`).
pub fn satisfies(version_str: []const u8, range_str: []const u8) bool {
    const v = SemVer.parse(version_str) orelse return false;
    var or_it = std.mem.splitSequence(u8, range_str, "||");
    while (or_it.next()) |branch_raw| {
        const branch = std.mem.trim(u8, branch_raw, " \t\r\n");
        if (branch.len == 0) continue;
        if (matchesAndBranch(v, branch)) return true;
    }
    return false;
}

fn matchesAndBranch(v: SemVer, branch: []const u8) bool {
    var tok_it = std.mem.tokenizeAny(u8, branch, " \t");
    var had_any = false;
    while (tok_it.next()) |comp| {
        had_any = true;
        if (!matchesComparator(v, comp)) return false;
    }
    return had_any;
}

fn matchesComparator(v: SemVer, comp: []const u8) bool {
    if (std.mem.eql(u8, comp, "*") or std.mem.eql(u8, comp, "x") or std.mem.eql(u8, comp, "X")) return true;
    if (std.mem.startsWith(u8, comp, ">=")) {
        const t = SemVer.parse(comp[2..]) orelse return false;
        return v.order(t) != .lt;
    }
    if (std.mem.startsWith(u8, comp, "<=")) {
        const t = SemVer.parse(comp[2..]) orelse return false;
        return v.order(t) != .gt;
    }
    if (std.mem.startsWith(u8, comp, ">")) {
        const t = SemVer.parse(comp[1..]) orelse return false;
        return v.order(t) == .gt;
    }
    if (std.mem.startsWith(u8, comp, "<")) {
        const t = SemVer.parse(comp[1..]) orelse return false;
        return v.order(t) == .lt;
    }
    if (std.mem.startsWith(u8, comp, "^")) {
        const t = SemVer.parse(comp[1..]) orelse return false;
        if (v.order(t) == .lt) return false;
        const upper: SemVer = if (t.major > 0)
            .{ .major = t.major + 1, .minor = 0, .patch = 0 }
        else if (t.minor > 0)
            .{ .major = 0, .minor = t.minor + 1, .patch = 0 }
        else
            .{ .major = 0, .minor = 0, .patch = t.patch + 1 };
        return v.order(upper) == .lt;
    }
    if (std.mem.startsWith(u8, comp, "~")) {
        const t = SemVer.parse(comp[1..]) orelse return false;
        if (v.order(t) == .lt) return false;
        const upper = SemVer{ .major = t.major, .minor = t.minor + 1, .patch = 0 };
        return v.order(upper) == .lt;
    }
    // Wildcard `2.0.x`
    if (std.mem.endsWith(u8, comp, ".x") or std.mem.endsWith(u8, comp, ".*")) {
        var it = std.mem.splitScalar(u8, comp, '.');
        const maj = parseAllDigits(it.next() orelse return false) orelse return false;
        const min = parseAllDigits(it.next() orelse return false) orelse return false;
        return v.major == maj and v.minor == min and v.prerelease.len == 0;
    }
    const t = SemVer.parse(comp) orelse return false;
    return v.order(t) == .eq;
}

test "SemVer parse, compare, runtime compatibility, and ranges" {
    const a = SemVer.parse("3.0.0-yuku.1+build42").?;
    const b = SemVer.parse("3.0.0-yuku.2").?;
    const c = SemVer.parse("3.0.0").?;
    try std.testing.expectEqual(std.math.Order.lt, a.order(b));
    try std.testing.expectEqual(std.math.Order.lt, b.order(c));
    try std.testing.expect(SemVer.isRuntimeCompatible(a, SemVer.parse("3.0.0-yuku.1").?));
    try std.testing.expect(!SemVer.isRuntimeCompatible(a, b));
    try std.testing.expect(SemVer.isRuntimeCompatible(SemVer.parse("2.4.0").?, SemVer.parse("2.4.99").?));
    try std.testing.expect(satisfies("3.2.1", "^3.0.0"));
    try std.testing.expect(!satisfies("4.0.0", "^3.0.0"));
    try std.testing.expect(satisfies("2.0.5", "2.0.x"));
}
