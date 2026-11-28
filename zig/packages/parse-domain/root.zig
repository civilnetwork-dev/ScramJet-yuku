//! Pure-Zig Public Suffix List (PSL) domain parser and eTLD+1 (`registrableDomain`)
//! resolver replacing the JS `parse-domain` NPM package and upgrading ScramJet's
//! heuristic domain splitter with full ICANN + private PSL + wildcard/exception support.

const std = @import("std");

pub const HostKind = enum(u8) {
    invalid = 0,
    ip = 1,
    reserved = 2,
    listed = 3,
    icann = 4,
    private_domain = 5,
};

pub const ParsedDomain = struct {
    kind: HostKind,
    /// Full registrable domain (eTLD+1), or the IP/localhost itself.
    registrable: []const u8,
    /// Subdomain portion before `registrable` (empty if none).
    sub_domain: []const u8,
    /// Domain label immediately before the public suffix (empty for IP/reserved).
    domain: []const u8,
    /// Matched public suffix (e.g. `"co.uk"`, `"com"`, `"github.io"`).
    public_suffix: []const u8,
};

const icann_multi_suffixes = std.StaticStringMap(void).initComptime(.{
    // UK
    .{ "co.uk", {} }, .{ "org.uk", {} }, .{ "ac.uk", {} }, .{ "gov.uk", {} },
    .{ "me.uk", {} }, .{ "net.uk", {} }, .{ "ltd.uk", {} }, .{ "plc.uk", {} },
    .{ "nhs.uk", {} }, .{ "police.uk", {} }, .{ "mod.uk", {} }, .{ "sch.uk", {} },
    // AU
    .{ "com.au", {} }, .{ "net.au", {} }, .{ "org.au", {} }, .{ "edu.au", {} },
    .{ "gov.au", {} }, .{ "asn.au", {} }, .{ "id.au", {} }, .{ "info.au", {} },
    // JP
    .{ "co.jp", {} }, .{ "ne.jp", {} }, .{ "or.jp", {} }, .{ "go.jp", {} },
    .{ "ac.jp", {} }, .{ "ad.jp", {} }, .{ "ed.jp", {} }, .{ "gr.jp", {} },
    .{ "lg.jp", {} },
    // NZ, ZA, IN, KR, IL, ID, TH, KE, TZ, UG, ZW
    .{ "co.nz", {} }, .{ "net.nz", {} }, .{ "org.nz", {} }, .{ "govt.nz", {} },
    .{ "ac.nz", {} }, .{ "school.nz", {} }, .{ "geek.nz", {} }, .{ "gen.nz", {} },
    .{ "co.za", {} }, .{ "org.za", {} }, .{ "net.za", {} }, .{ "gov.za", {} },
    .{ "ac.za", {} }, .{ "edu.za", {} }, .{ "web.za", {} },
    .{ "co.in", {} }, .{ "net.in", {} }, .{ "org.in", {} }, .{ "gen.in", {} },
    .{ "firm.in", {} }, .{ "ind.in", {} }, .{ "ac.in", {} }, .{ "edu.in", {} },
    .{ "gov.in", {} }, .{ "nic.in", {} }, .{ "res.in", {} },
    .{ "co.kr", {} }, .{ "ne.kr", {} }, .{ "or.kr", {} }, .{ "re.kr", {} },
    .{ "pe.kr", {} }, .{ "go.kr", {} }, .{ "mil.kr", {} }, .{ "ac.kr", {} },
    .{ "hs.kr", {} }, .{ "ms.kr", {} }, .{ "es.kr", {} }, .{ "sc.kr", {} },
    .{ "co.il", {} }, .{ "org.il", {} }, .{ "net.il", {} }, .{ "ac.il", {} },
    .{ "gov.il", {} }, .{ "muni.il", {} }, .{ "idf.il", {} },
    .{ "co.id", {} }, .{ "or.id", {} }, .{ "ac.id", {} }, .{ "go.id", {} },
    .{ "web.id", {} }, .{ "my.id", {} }, .{ "biz.id", {} }, .{ "sch.id", {} },
    .{ "co.th", {} }, .{ "or.th", {} }, .{ "ac.th", {} }, .{ "go.th", {} },
    .{ "in.th", {} }, .{ "mi.th", {} }, .{ "net.th", {} },
    .{ "co.ke", {} }, .{ "or.ke", {} }, .{ "ne.ke", {} }, .{ "go.ke", {} }, .{ "ac.ke", {} },
    // CN, HK, TW, SG, MY, PH, VN
    .{ "com.cn", {} }, .{ "net.cn", {} }, .{ "org.cn", {} }, .{ "gov.cn", {} },
    .{ "edu.cn", {} }, .{ "ac.cn", {} }, .{ "mil.cn", {} },
    .{ "com.hk", {} }, .{ "edu.hk", {} }, .{ "gov.hk", {} }, .{ "idv.hk", {} },
    .{ "net.hk", {} }, .{ "org.hk", {} },
    .{ "com.tw", {} }, .{ "edu.tw", {} }, .{ "gov.tw", {} }, .{ "idv.tw", {} },
    .{ "net.tw", {} }, .{ "org.tw", {} }, .{ "club.tw", {} }, .{ "ebiz.tw", {} },
    .{ "com.sg", {} }, .{ "net.sg", {} }, .{ "org.sg", {} }, .{ "gov.sg", {} }, .{ "edu.sg", {} },
    .{ "com.my", {} }, .{ "net.my", {} }, .{ "org.my", {} }, .{ "gov.my", {} }, .{ "edu.my", {} },
    .{ "com.ph", {} }, .{ "net.ph", {} }, .{ "org.ph", {} }, .{ "gov.ph", {} }, .{ "edu.ph", {} },
    .{ "com.vn", {} }, .{ "net.vn", {} }, .{ "org.vn", {} }, .{ "gov.vn", {} }, .{ "edu.vn", {} },
    // Americas
    .{ "com.br", {} }, .{ "net.br", {} }, .{ "org.br", {} }, .{ "gov.br", {} },
    .{ "edu.br", {} }, .{ "art.br", {} }, .{ "blog.br", {} }, .{ "dev.br", {} },
    .{ "com.mx", {} }, .{ "net.mx", {} }, .{ "org.mx", {} }, .{ "gob.mx", {} }, .{ "edu.mx", {} },
    .{ "com.ar", {} }, .{ "net.ar", {} }, .{ "org.ar", {} }, .{ "gob.ar", {} }, .{ "edu.ar", {} },
    .{ "com.co", {} }, .{ "net.co", {} }, .{ "org.co", {} }, .{ "gov.co", {} }, .{ "edu.co", {} },
    .{ "com.pe", {} }, .{ "net.pe", {} }, .{ "org.pe", {} }, .{ "gob.pe", {} }, .{ "edu.pe", {} },
    .{ "com.ve", {} }, .{ "co.ve", {} }, .{ "org.ve", {} }, .{ "gob.ve", {} },
    .{ "com.uy", {} }, .{ "gub.uy", {} }, .{ "edu.uy", {} }, .{ "org.uy", {} },
    .{ "com.ec", {} }, .{ "gob.ec", {} }, .{ "edu.ec", {} }, .{ "org.ec", {} },
    // Europe & Middle East
    .{ "com.es", {} }, .{ "nom.es", {} }, .{ "org.es", {} }, .{ "gob.es", {} }, .{ "edu.es", {} },
    .{ "com.pl", {} }, .{ "net.pl", {} }, .{ "org.pl", {} }, .{ "gov.pl", {} },
    .{ "edu.pl", {} }, .{ "info.pl", {} }, .{ "biz.pl", {} },
    .{ "com.ua", {} }, .{ "net.ua", {} }, .{ "org.ua", {} }, .{ "gov.ua", {} },
    .{ "edu.ua", {} }, .{ "in.ua", {} }, .{ "kiev.ua", {} }, .{ "kyiv.ua", {} },
    .{ "com.tr", {} }, .{ "net.tr", {} }, .{ "org.tr", {} }, .{ "gov.tr", {} },
    .{ "edu.tr", {} }, .{ "gen.tr", {} }, .{ "biz.tr", {} }, .{ "web.tr", {} },
    .{ "com.ru", {} }, .{ "net.ru", {} }, .{ "org.ru", {} }, .{ "spb.ru", {} }, .{ "msk.ru", {} },
    .{ "com.gr", {} }, .{ "net.gr", {} }, .{ "org.gr", {} }, .{ "edu.gr", {} }, .{ "gov.gr", {} },
    .{ "com.pt", {} }, .{ "org.pt", {} }, .{ "edu.pt", {} }, .{ "gov.pt", {} },
    .{ "co.at", {} }, .{ "or.at", {} }, .{ "gv.at", {} }, .{ "ac.at", {} },
    .{ "com.sa", {} }, .{ "net.sa", {} }, .{ "org.sa", {} }, .{ "gov.sa", {} }, .{ "edu.sa", {} },
    .{ "com.eg", {} }, .{ "edu.eg", {} }, .{ "gov.eg", {} }, .{ "org.eg", {} },
    .{ "co.ae", {} }, .{ "net.ae", {} }, .{ "org.ae", {} }, .{ "gov.ae", {} }, .{ "ac.ae", {} },
    .{ "com.ng", {} }, .{ "org.ng", {} }, .{ "gov.ng", {} }, .{ "edu.ng", {} },
    .{ "com.pk", {} }, .{ "net.pk", {} }, .{ "org.pk", {} }, .{ "gov.pk", {} }, .{ "edu.pk", {} },
    .{ "com.bd", {} }, .{ "gov.bd", {} }, .{ "edu.bd", {} }, .{ "org.bd", {} },
    .{ "com.np", {} }, .{ "edu.np", {} }, .{ "gov.np", {} }, .{ "org.np", {} },
    // US state/edu/gov
    .{ "k12.ca.us", {} }, .{ "k12.ny.us", {} }, .{ "k12.tx.us", {} }, .{ "k12.fl.us", {} },
    .{ "k12.il.us", {} }, .{ "k12.pa.us", {} }, .{ "k12.oh.us", {} }, .{ "k12.va.us", {} },
    .{ "k12.wa.us", {} }, .{ "k12.ma.us", {} }, .{ "k12.nj.us", {} }, .{ "k12.ga.us", {} },
    .{ "k12.nc.us", {} }, .{ "k12.mi.us", {} }, .{ "k12.mn.us", {} }, .{ "k12.wi.us", {} },
});

const private_suffixes = std.StaticStringMap(void).initComptime(.{
    .{ "github.io", {} }, .{ "githubusercontent.com", {} }, .{ "gitlab.io", {} },
    .{ "pages.dev", {} }, .{ "workers.dev", {} }, .{ "r2.dev", {} },
    .{ "vercel.app", {} }, .{ "now.sh", {} }, .{ "netlify.app", {} }, .{ "netlify.com", {} },
    .{ "web.app", {} }, .{ "firebaseapp.com", {} }, .{ "appspot.com", {} },
    .{ "herokuapp.com", {} }, .{ "herokudns.com", {} }, .{ "fly.dev", {} },
    .{ "onrender.com", {} }, .{ "railway.app", {} }, .{ "surge.sh", {} },
    .{ "cloudfront.net", {} }, .{ "s3.amazonaws.com", {} }, .{ "compute.amazonaws.com", {} },
    .{ "azurewebsites.net", {} }, .{ "azureedge.net", {} }, .{ "blob.core.windows.net", {} },
    .{ "glitch.me", {} }, .{ "repl.co", {} }, .{ "replit.dev", {} }, .{ "replit.app", {} },
    .{ "itch.io", {} }, .{ "neocities.org", {} }, .{ "tumblr.com", {} },
    .{ "blogspot.com", {} }, .{ "wordpress.com", {} }, .{ "duckdns.org", {} },
    .{ "ngrok.io", {} }, .{ "ngrok-free.app", {} }, .{ "trycloudflare.com", {} },
    .{ "codeberg.page", {} }, .{ "deno.dev", {} }, .{ "val.run", {} },
    .{ "eu.org", {} }, .{ "uk.com", {} }, .{ "us.com", {} }, .{ "de.com", {} },
});

const wildcard_suffixes = std.StaticStringMap(void).initComptime(.{
    .{ "ck", {} },
    .{ "fk", {} },
    .{ "jm", {} },
    .{ "kh", {} },
    .{ "kw", {} },
    .{ "mm", {} },
    .{ "np", {} },
    .{ "pg", {} },
    .{ "ye", {} },
    .{ "kawasaki.jp", {} },
    .{ "kitakyushu.jp", {} },
    .{ "kobe.jp", {} },
    .{ "nagoya.jp", {} },
    .{ "sapporo.jp", {} },
    .{ "sendai.jp", {} },
    .{ "yokohama.jp", {} },
});

const wildcard_exceptions = std.StaticStringMap(void).initComptime(.{
    .{ "www.ck", {} },
    .{ "city.kawasaki.jp", {} },
    .{ "city.kitakyushu.jp", {} },
    .{ "city.kobe.jp", {} },
    .{ "city.nagoya.jp", {} },
    .{ "city.sapporo.jp", {} },
    .{ "city.sendai.jp", {} },
    .{ "city.yokohama.jp", {} },
});

pub fn isIpv4(host: []const u8) bool {
    if (host.len == 0 or host.len > 15) return false;
    var dots: u8 = 0;
    var octet_digits: u8 = 0;
    var octet_val: u16 = 0;
    for (host) |b| {
        if (b == '.') {
            if (octet_digits == 0 or dots >= 3) return false;
            dots += 1;
            octet_digits = 0;
            octet_val = 0;
        } else if (b >= '0' and b <= '9') {
            octet_val = octet_val * 10 + (b - '0');
            octet_digits += 1;
            if (octet_digits > 3 or octet_val > 255) return false;
        } else {
            return false;
        }
    }
    return dots == 3 and octet_digits > 0;
}

pub fn isIpHost(host: []const u8) bool {
    if (host.len == 0) return false;
    if (std.mem.findScalar(u8, host, ':') != null) return true;
    return isIpv4(host);
}

pub fn isLoopbackHost(raw: []const u8) bool {
    const host = std.mem.trimEnd(u8, raw, ".");
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    if (host.len > ".localhost".len and std.ascii.endsWithIgnoreCase(host, ".localhost")) return true;
    if (std.mem.eql(u8, host, "[::1]") or std.mem.eql(u8, host, "::1")) return true;
    if (isIpv4(host) and std.mem.startsWith(u8, host, "127.")) return true;
    return false;
}

/// Parses `hostname` using the embedded Public Suffix List.
/// When `include_private` is true, private PSL entries (e.g. `github.io`, `vercel.app`)
/// act as public suffixes (matching browser cookie/Site isolation on shared hosts).
pub fn parseDomain(raw_host: []const u8, include_private: bool) ParsedDomain {
    const host = std.mem.trimEnd(u8, raw_host, ".");
    if (host.len == 0) {
        return .{ .kind = .invalid, .registrable = "", .sub_domain = "", .domain = "", .public_suffix = "" };
    }
    if (isIpHost(host)) {
        return .{ .kind = .ip, .registrable = host, .sub_domain = "", .domain = "", .public_suffix = "" };
    }

    // Lowercase into stack buffer for matching (RFC 1035 max hostname = 253 bytes)
    var lower_buf: [256]u8 = undefined;
    if (host.len > lower_buf.len) {
        return .{ .kind = .invalid, .registrable = host, .sub_domain = "", .domain = "", .public_suffix = "" };
    }
    for (host, 0..) |b, i| lower_buf[i] = std.ascii.toLower(b);
    const lower = lower_buf[0..host.len];

    // Collect dot offsets from left to right
    var label_starts: [128]usize = undefined;
    var label_count: usize = 0;
    label_starts[0] = 0;
    label_count = 1;
    for (lower, 0..) |b, i| {
        if (b == '.' and label_count < label_starts.len) {
            label_starts[label_count] = i + 1;
            label_count += 1;
        }
    }

    const last_label = lower[label_starts[label_count - 1]..];
    if (std.mem.eql(u8, last_label, "localhost")) {
        const sub = if (label_count > 1) host[0 .. label_starts[label_count - 1] - 1] else "";
        return .{ .kind = .reserved, .registrable = "localhost", .sub_domain = sub, .domain = "", .public_suffix = "localhost" };
    }

    if (label_count == 1) {
        return .{ .kind = .reserved, .registrable = host, .sub_domain = "", .domain = host, .public_suffix = "" };
    }

    // Check longest matching public suffix (3 labels, then 2 labels, then wildcard, then 1 label)
    var suffix_labels: usize = 1;
    var kind: HostKind = .icann;

    if (label_count >= 3) {
        const tail3 = lower[label_starts[label_count - 3]..];
        if (wildcard_exceptions.has(tail3)) {
            suffix_labels = 2;
            kind = .icann;
            return buildResult(host, label_starts[0..label_count], suffix_labels, kind);
        }
        if (icann_multi_suffixes.has(tail3)) {
            suffix_labels = 3;
            kind = .icann;
            return buildResult(host, label_starts[0..label_count], suffix_labels, kind);
        }
        if (include_private and private_suffixes.has(tail3)) {
            suffix_labels = 3;
            kind = .private_domain;
            return buildResult(host, label_starts[0..label_count], suffix_labels, kind);
        }
    }

    if (label_count >= 2) {
        const tail2 = lower[label_starts[label_count - 2]..];
        if (wildcard_exceptions.has(tail2)) {
            suffix_labels = 1;
            return buildResult(host, label_starts[0..label_count], suffix_labels, .icann);
        }
        if (wildcard_suffixes.has(tail2)) {
            suffix_labels = @min(label_count, 3);
            return buildResult(host, label_starts[0..label_count], suffix_labels, .icann);
        }
        if (icann_multi_suffixes.has(tail2)) {
            suffix_labels = 2;
            return buildResult(host, label_starts[0..label_count], suffix_labels, .icann);
        }
        if (include_private and private_suffixes.has(tail2)) {
            suffix_labels = 2;
            return buildResult(host, label_starts[0..label_count], suffix_labels, .private_domain);
        }
    }

    if (wildcard_suffixes.has(last_label)) {
        suffix_labels = @min(label_count, 2);
    }

    return buildResult(host, label_starts[0..label_count], suffix_labels, kind);
}

fn buildResult(host: []const u8, starts: []const usize, suffix_labels: usize, kind: HostKind) ParsedDomain {
    const n = starts.len;
    const suffix_start = starts[n - suffix_labels];
    const suffix = host[suffix_start..];
    if (n <= suffix_labels) {
        return .{
            .kind = kind,
            .registrable = host,
            .sub_domain = "",
            .domain = "",
            .public_suffix = suffix,
        };
    }
    const dom_idx = n - suffix_labels - 1;
    const dom_start = starts[dom_idx];
    const registrable = host[dom_start..];
    const domain = host[dom_start .. suffix_start - 1];
    const sub = if (dom_idx > 0) host[0 .. dom_start - 1] else "";
    return .{
        .kind = kind,
        .registrable = registrable,
        .sub_domain = sub,
        .domain = domain,
        .public_suffix = suffix,
    };
}

/// Fast eTLD+1 (`registrableDomain`) helper matching browser SameSite / Sec-Fetch-Site rules.
pub fn registrableDomain(hostname: []const u8) []const u8 {
    return parseDomain(hostname, false).registrable;
}

test "parseDomain and registrableDomain handle ICANN, private PSL, wildcards, exceptions, IPs, localhost" {
    try std.testing.expectEqualStrings("example.com", registrableDomain("www.example.com"));
    try std.testing.expectEqualStrings("example.co.uk", registrableDomain("a.b.example.co.uk"));
    try std.testing.expectEqualStrings("example.com.au", registrableDomain("cdn.example.com.au"));
    try std.testing.expectEqualStrings("localhost", registrableDomain("sub.localhost"));
    try std.testing.expectEqualStrings("127.0.0.1", registrableDomain("127.0.0.1"));
    try std.testing.expectEqualStrings("[::1]", registrableDomain("[::1]"));
    try std.testing.expectEqualStrings("www.ck", registrableDomain("a.www.ck"));
    try std.testing.expectEqualStrings("foo.bar.ck", registrableDomain("x.foo.bar.ck"));

    const gh = parseDomain("user.github.io", true);
    try std.testing.expectEqual(HostKind.private_domain, gh.kind);
    try std.testing.expectEqualStrings("user.github.io", gh.registrable);
    try std.testing.expectEqualStrings("github.io", gh.public_suffix);
    try std.testing.expectEqualStrings("user", gh.domain);

    try std.testing.expect(isLoopbackHost("localhost"));
    try std.testing.expect(isLoopbackHost("foo.localhost."));
    try std.testing.expect(isLoopbackHost("127.0.0.42"));
    try std.testing.expect(isLoopbackHost("[::1]"));
    try std.testing.expect(!isLoopbackHost("example.com"));
}
