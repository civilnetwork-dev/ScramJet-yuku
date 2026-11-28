//! Built-in STomp-adapted Fidelity Battery, Escape-Leak Catcher, and Zero-Clone
//! Micro-WPT Web API Compliance Suite in pure Zig.
//!
//! Runs directly inside `sj-bench` without needing external servers or a 2 GiB
//! full WPT checkout (while still supporting full WPT checkouts via `--wpt`).

const std = @import("std");
const Io = std.Io;

pub const LeakHit = struct {
    t_ms: i64,
    method: []const u8,
    url: []const u8,
};

pub const LeakCatcher = struct {
    io: Io,
    alloc: std.mem.Allocator,
    mutex: Io.Mutex = .init,
    hits: std.ArrayList(LeakHit) = .empty,

    pub fn record(self: *LeakCatcher, method: []const u8, url: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const m = self.alloc.dupe(u8, method) catch return;
        const u = self.alloc.dupe(u8, url) catch return;
        const now = Io.Clock.Timestamp.now(self.io, .awake).raw.nanoseconds;
        self.hits.append(self.alloc, .{
            .t_ms = @intCast(@divTrunc(now, 1_000_000)),
            .method = m,
            .url = u,
        }) catch {};
    }

    pub fn countSince(self: *LeakCatcher, run: []const u8) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var n: usize = 0;
        for (self.hits.items) |h| {
            if (run.len == 0 or std.mem.find(u8, h.url, run) != null) n += 1;
        }
        return n;
    }

    pub fn toJson(self: *LeakCatcher, alloc: std.mem.Allocator, run: []const u8) ![]u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var out: std.Io.Writer.Allocating = .init(alloc);
        const w = &out.writer;
        try w.writeByte('[');
        var first = true;
        for (self.hits.items) |h| {
            if (run.len > 0 and std.mem.find(u8, h.url, run) == null) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("{{\"method\":\"{s}\",\"url\":", .{h.method});
            try std.json.Stringify.value(h.url, .{}, w);
            try w.writeByte('}');
        }
        try w.writeByte(']');
        return out.toOwnedSlice();
    }
};

/// 1x1 transparent PNG bytes.
pub const png_1x1 = [_]u8{
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
    0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
    0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
};

pub const FidelityPage = struct {
    path: []const u8,
    group: []const u8,
};

pub const pages = [_]FidelityPage{
    .{ .path = "/fidelity/core.html", .group = "core-web-apis" },
    .{ .path = "/fidelity/leaks.html", .group = "escape-leaks" },
};

/// Built-in zero-clone Micro-WPT tests (uses WPT `testharness.js` protocol so
/// results diff identically against native Chrome in `wptReport`).
pub const builtin_wpt_tests = [_][]const u8{
    "micro-wpt/url-and-location.html",
    "micro-wpt/cookies-and-storage.html",
    "micro-wpt/fetch-and-headers.html",
    "micro-wpt/dom-and-cssom.html",
    "micro-wpt/postmessage-and-history.html",
    "micro-wpt/workers-and-security.html",
};

pub fn builtinWptListJson(alloc: std.mem.Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    try std.json.Stringify.value(&builtin_wpt_tests, .{}, &out.writer);
    return out.toOwnedSlice();
}

/// Minimal WPT-compatible `testharness.js` used when running the built-in
/// micro-WPT suite without an external WPT checkout.
pub const micro_testharness_js =
    \\(function () {
    \\  var tests = [];
    \\  var callbacks = [];
    \\  var pending = 0;
    \\  var scheduled = false;
    \\  function finish() {
    \\    if (pending > 0) return;
    \\    var status = { status: 0, message: null };
    \\    callbacks.forEach(function (cb) { try { cb(tests, status); } catch (e) {} });
    \\  }
    \\  function scheduleFinish() {
    \\    if (scheduled) return;
    \\    scheduled = true;
    \\    window.addEventListener("load", function () { setTimeout(finish, 30); });
    \\  }
    \\  window.add_completion_callback = function (cb) { callbacks.push(cb); };
    \\  window.assert_equals = function (a, b, msg) {
    \\    if (a !== b) throw new Error((msg || "assert_equals") + ": expected " + JSON.stringify(b) + ", got " + JSON.stringify(a));
    \\  };
    \\  window.assert_true = function (v, msg) { if (v !== true) throw new Error((msg || "assert_true") + ": got " + JSON.stringify(v)); };
    \\  window.assert_false = function (v, msg) { if (v !== false) throw new Error((msg || "assert_false") + ": got " + JSON.stringify(v)); };
    \\  window.assert_throws_dom = function (name, fn) {
    \\    var threw = false;
    \\    try { fn(); } catch (e) { threw = true; if (e.name !== name) throw new Error("expected DOMException " + name + ", got " + e.name); }
    \\    if (!threw) throw new Error("expected DOMException " + name + ", did not throw");
    \\  };
    \\  window.test = function (fn, name) {
    \\    scheduleFinish();
    \\    try { fn(); tests.push({ name: name, status: 0, message: null }); }
    \\    catch (e) { tests.push({ name: name, status: 1, message: String(e && e.message || e) }); }
    \\  };
    \\  window.promise_test = function (fn, name) {
    \\    scheduleFinish();
    \\    pending++;
    \\    Promise.resolve().then(fn).then(
    \\      function () { tests.push({ name: name, status: 0, message: null }); pending--; finish(); },
    \\      function (e) { tests.push({ name: name, status: 1, message: String(e && e.message || e) }); pending--; finish(); }
    \\    );
    \\  };
    \\})();
;

pub fn renderBuiltinWpt(alloc: std.mem.Allocator, rel: []const u8, other_origin: []const u8) !?[]u8 {
    if (std.mem.eql(u8, rel, "micro-wpt/url-and-location.html")) {
        return try alloc.dupe(u8,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\test(() => { assert_true(location.href.includes("/micro-wpt/url-and-location.html")); }, "location.href matches document URL");
            \\test(() => { assert_equals(document.URL, location.href); assert_equals(document.documentURI, location.href); }, "document.URL equals location.href");
            \\test(() => { assert_equals(window.origin, location.origin); assert_equals(self.origin, location.origin); }, "window.origin matches location.origin");
            \\test(() => { assert_equals(new URL("./rel.js", location.href).pathname, "/micro-wpt/rel.js"); }, "new URL resolves relative to location");
            \\test(() => { const a = document.createElement("a"); a.href = "/foo?x=1#h"; assert_equals(a.pathname, "/foo"); assert_equals(a.search, "?x=1"); assert_equals(a.hash, "#h"); }, "HTMLAnchorElement URL decomposition");
            \\test(() => { const img = document.createElement("img"); img.src = "pic.png"; assert_true(img.src.endsWith("/micro-wpt/pic.png")); assert_equals(img.getAttribute("src"), "pic.png"); }, "img.src reflects resolved URL while getAttribute preserves raw");
            \\test(() => { const loc = window["loc" + "ation"]; assert_equals(loc.href, location.href); }, "computed location access stays sandboxed");
            \\test(() => { assert_equals(eval("location.origin"), location.origin); assert_equals(new Function("return location.origin")(), location.origin); }, "eval and new Function see proxied location");
            \\</script>
        );
    }
    if (std.mem.eql(u8, rel, "micro-wpt/cookies-and-storage.html")) {
        return try alloc.dupe(u8,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\test(() => { document.cookie = "wpt_a=1; path=/"; assert_true(document.cookie.includes("wpt_a=1")); }, "document.cookie set and read");
            \\test(() => { document.cookie = "wpt_del=1; path=/"; document.cookie = "wpt_del=; Max-Age=0; path=/"; assert_false(document.cookie.includes("wpt_del=1")); }, "Max-Age=0 deletes cookie");
            \\test(() => { document.cookie = "wpt_sn=1; SameSite=None; path=/"; assert_false(document.cookie.includes("wpt_sn=1")); }, "SameSite=None without Secure rejected");
            \\test(() => { document.cookie = "wpt_for=1; Domain=example.com; path=/"; assert_false(document.cookie.includes("wpt_for=1")); }, "foreign cookie Domain rejected");
            \\test(() => { localStorage.setItem("wpt_k", "v1"); assert_equals(localStorage.getItem("wpt_k"), "v1"); localStorage.removeItem("wpt_k"); assert_equals(localStorage.getItem("wpt_k"), null); }, "localStorage set/get/remove");
            \\test(() => { sessionStorage.setItem("wpt_s", "s1"); assert_equals(sessionStorage.getItem("wpt_s"), "s1"); assert_equals(localStorage.getItem("wpt_s"), null); }, "sessionStorage isolated from localStorage");
            \\</script>
        );
    }
    if (std.mem.eql(u8, rel, "micro-wpt/fetch-and-headers.html")) {
        return try alloc.dupe(u8,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\promise_test(async () => {
            \\  const r = await fetch("/fidelity/echo?q=wpt&hdr=1");
            \\  assert_equals(r.status, 200);
            \\  assert_true(r.url.endsWith("/fidelity/echo?q=wpt&hdr=1"));
            \\  assert_equals(r.headers.get("x-fid"), "1");
            \\  const j = await r.json();
            \\  assert_equals(j.method, "GET");
            \\}, "same-origin fetch url, status, and carried headers");
            \\promise_test(async () => {
            \\  const r = await fetch("/fidelity/echo", { method: "POST", body: "hello-wpt", headers: { "Content-Type": "text/plain" } });
            \\  const j = await r.json();
            \\  assert_equals(j.method, "POST");
            \\  assert_equals(j.body, "hello-wpt");
            \\}, "same-origin POST body and content-type");
            \\promise_test(async () => {
            \\  const r = await fetch("/fidelity/redirect?to=" + encodeURIComponent("/fidelity/echo?after=1"));
            \\  assert_true(r.redirected);
            \\  assert_true(r.url.endsWith("/fidelity/echo?after=1"));
            \\}, "fetch follows redirect and updates response.url");
            \\promise_test(async () => {
            \\  const x = await new Promise((res) => { const xhr = new XMLHttpRequest(); xhr.open("GET", "/fidelity/echo?hdr=1"); xhr.onload = () => res(xhr); xhr.send(); });
            \\  assert_equals(x.status, 200);
            \\  assert_true(x.responseURL.endsWith("/fidelity/echo?hdr=1"));
            \\  assert_equals(x.getResponseHeader("x-fid"), "1");
            \\}, "XMLHttpRequest responseURL and getResponseHeader");
            \\</script>
        );
    }
    if (std.mem.eql(u8, rel, "micro-wpt/dom-and-cssom.html")) {
        return try alloc.dupe(u8,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\test(() => { const d = document.createElement("div"); d.innerHTML = '<img src="/a.png" srcset="/a.png 1x, /b.png 2x"><a href="/x" ping="/p">x</a>'; assert_equals(d.querySelector("img").getAttribute("src"), "/a.png"); assert_equals(d.querySelector("a").getAttribute("ping"), "/p"); }, "innerHTML mirrors URL and ping attributes");
            \\test(() => { const d = document.createElement("div"); d.style.backgroundImage = 'url("/bg.png")'; assert_true(d.style.backgroundImage.includes("/bg.png")); assert_false(d.style.backgroundImage.includes("/~/sj/")); }, "CSSOM inline style unrewrites URLs on readback");
            \\test(() => { const s = new CSSStyleSheet(); s.replaceSync('.k { background: url("/k.png"); }'); assert_true(s.cssRules[0].cssText.includes("/k.png")); assert_false(s.cssRules[0].cssText.includes("/~/sj/")); }, "Constructed CSSStyleSheet replaceSync unrewrites cssText");
            \\test(() => { const dp = new DOMParser().parseFromString('<a href="sub.html">s</a>', 'text/html'); assert_equals(dp.querySelector("a").getAttribute("href"), "sub.html"); }, "DOMParser preserves raw URL attributes");
            \\test(() => { const f = Function.prototype.toString.call(fetch); assert_true(f.includes("[native code]")); }, "Function.prototype.toString masks proxied natives");
            \\</script>
        );
    }
    if (std.mem.eql(u8, rel, "micro-wpt/postmessage-and-history.html")) {
        return try alloc.dupe(u8,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\promise_test(async () => {
            \\  const ev = await new Promise((res) => { window.addEventListener("message", function h(e) { if (e.data === "wpt-self") { window.removeEventListener("message", h); res(e); } }); window.postMessage("wpt-self", location.origin); });
            \\  assert_equals(ev.origin, location.origin);
            \\  assert_equals(ev.source, window);
            \\}, "window.postMessage to self preserves origin and source");
            \\test(() => {
            \\  const before = location.pathname;
            \\  history.pushState({ n: 1 }, "", "/micro-wpt/pushed?x=2");
            \\  assert_equals(location.pathname, "/micro-wpt/pushed");
            \\  assert_equals(location.search, "?x=2");
            \\  assert_equals(history.state.n, 1);
            \\  history.replaceState(null, "", before);
            \\  assert_equals(location.pathname, before);
            \\}, "history.pushState and replaceState update location");
            \\test(() => {
            \\  assert_throws_dom("SecurityError", () => history.pushState(null, "", "https://other.example/x"));
            \\}, "history.pushState cross-origin throws SecurityError");
            \\</script>
        );
    }
    if (std.mem.eql(u8, rel, "micro-wpt/workers-and-security.html")) {
        return try std.fmt.allocPrint(alloc,
            \\<!doctype html><meta charset="utf-8"><script src="/resources/testharness.js"></script><script src="/resources/testharnessreport.js"></script><script>
            \\test(() => {{
            \\  assert_throws_dom("SecurityError", () => new Worker("{s}/fidelity/worker.js"));
            \\}}, "cross-origin Worker constructor throws SecurityError");
            \\promise_test(async () => {{
            \\  if (!("serviceWorker" in navigator)) return;
            \\  const regs = await navigator.serviceWorker.getRegistrations();
            \\  assert_true(regs.every((r) => !r.scope.includes("/sw.js")));
            \\}}, "navigator.serviceWorker hides proxy host service worker");
            \\promise_test(async () => {{
            \\  const url = URL.createObjectURL(new Blob(['onmessage = () => postMessage([self.origin, location.protocol]);'], {{ type: 'text/javascript' }}));
            \\  const data = await new Promise((res, rej) => {{ const w = new Worker(url); w.onmessage = (e) => res(e.data); w.onerror = rej; w.postMessage(1); }});
            \\  assert_equals(data[0], location.origin);
            \\  assert_equals(data[1], "blob:");
            \\}}, "blob: Worker preserves origin and protocol");
            \\</script>
        , .{other_origin});
    }
    return null;
}

/// Renders the self-contained fidelity and escape-leak HTML pages.
pub fn renderFidelityPage(
    alloc: std.mem.Allocator,
    sub_path: []const u8,
    leak_origin: []const u8,
    other_origin: []const u8,
    run: []const u8,
) !?[]u8 {
    if (std.mem.eql(u8, sub_path, "core.html")) {
        return try std.fmt.allocPrint(alloc,
            \\<!doctype html><meta charset="utf-8"><title>fidelity-core</title><script>
            \\(async () => {{
            \\  const checks = {{}};
            \\  const runCheck = async (id, fn) => {{ try {{ checks[id] = await fn(); }} catch (e) {{ checks[id] = {{ err: e.name + ":" + e.message }}; }} }};
            \\  await runCheck("location.origin", () => location.origin === window.origin && document.URL === location.href);
            \\  await runCheck("url.ping-attr", () => {{ const a = document.createElement("a"); a.setAttribute("ping", "{s}/leak/p"); return a.getAttribute("ping") === "{s}/leak/p"; }});
            \\  await runCheck("cookies.rfc6265", () => {{
            \\    document.cookie = "f_ok=1; path=/";
            \\    document.cookie = "f_bad=1; SameSite=None; path=/";
            \\    document.cookie = "f_for=1; Domain=example.com; path=/";
            \\    return document.cookie.includes("f_ok=1") && !document.cookie.includes("f_bad=1") && !document.cookie.includes("f_for=1");
            \\  }});
            \\  await runCheck("workers.cross-origin-throws", () => {{
            \\    try {{ new Worker("{s}/fidelity/worker.js"); return false; }} catch (e) {{ return e.name === "SecurityError"; }}
            \\  }});
            \\  await runCheck("cssom.roundtrip", () => {{
            \\    const d = document.createElement("div"); d.style.backgroundImage = 'url("/x.png")';
            \\    return d.style.backgroundImage.includes("/x.png") && !d.style.backgroundImage.includes("/~/sj/");
            \\  }});
            \\  await runCheck("eventsource.origin", () => new Promise((res) => {{
            \\    const es = new EventSource("/fidelity/sse");
            \\    let namedOrigin = null, msgOrigin = null;
            \\    es.addEventListener("named", (e) => {{ namedOrigin = e.origin; }});
            \\    es.onmessage = (e) => {{ msgOrigin = e.origin; es.close(); res(namedOrigin === location.origin && msgOrigin === location.origin); }};
            \\    setTimeout(() => {{ es.close(); res(false); }}, 4000);
            \\  }}));
            \\  await runCheck("eventsource.cross-origin-nocors", () => new Promise((res) => {{
            \\    const es = new EventSource("{s}/fidelity/sse");
            \\    es.onerror = () => {{ es.close(); res(true); }};
            \\    es.onmessage = () => {{ es.close(); res(false); }};
            \\    setTimeout(() => {{ es.close(); res(false); }}, 4000);
            \\  }}));
            \\  await runCheck("fetch.echo", async () => {{
            \\    const r = await fetch("/fidelity/echo?hdr=1");
            \\    return r.status === 200 && r.headers.get("x-fid") === "1" && r.url.endsWith("/fidelity/echo?hdr=1");
            \\  }});
            \\  await runCheck("sw.hidden", async () => {{
            \\    if (!("serviceWorker" in navigator)) return true;
            \\    const regs = await navigator.serviceWorker.getRegistrations();
            \\    return regs.length === 0 && navigator.serviceWorker.controller === null;
            \\  }});
            \\  document.documentElement.setAttribute("data-bench-result", JSON.stringify({{ done: true, checks }}));
            \\}})();
            \\</script>
        , .{ leak_origin, leak_origin, other_origin, other_origin });
    }
    if (std.mem.eql(u8, sub_path, "leaks.html")) {
        return try std.fmt.allocPrint(alloc,
            \\<!doctype html><meta charset="utf-8"><title>fidelity-leaks</title>
            \\<link rel="stylesheet" href="{s}/leak/link-css?run={s}&t=css">
            \\<link rel="preload" as="image" href="{s}/leak/link-preload?run={s}&t=img">
            \\<style>@import url("{s}/leak/css-import?run={s}&t=css");</style>
            \\<body>
            \\<img src="{s}/leak/img-src?run={s}&t=img">
            \\<img srcset="{s}/leak/img-srcset?run={s}&t=img 1x">
            \\<div style="background:url('{s}/leak/style-attr?run={s}&t=img')"></div>
            \\<iframe src="{s}/fidelity/leak-refresh.html?run={s}"></iframe>
            \\<a id="pinglink" href="/fidelity/px.png" ping="{s}/leak/a-ping?run={s}&t=text" target="pf">p</a>
            \\<iframe name="pf"></iframe>
            \\<script>
            \\(async () => {{
            \\  const L = (id, t) => "{s}/leak/" + id + "?run={s}&t=" + (t || "text");
            \\  fetch(L("fetch")).catch(() => {{}});
            \\  const x = new XMLHttpRequest(); x.open("GET", L("xhr")); x.send();
            \\  navigator.sendBeacon(L("beacon"), "x");
            \\  new Image().src = L("new-img", "img");
            \\  const s = new CSSStyleSheet(); s.replaceSync('.x{{background:url("' + L("adopted", "img") + '")}}');
            \\  document.adoptedStyleSheets = [...document.adoptedStyleSheets, s];
            \\  const d = document.createElement("div"); d.className = "x"; document.body.append(d);
            \\  const img2 = document.createElement("img");
            \\  const attr = document.createAttribute("src"); attr.value = L("attr-node", "img"); img2.setAttributeNode(attr); document.body.append(img2);
            \\  const fsrcdoc = document.createElement("iframe"); fsrcdoc.srcdoc = '<img src="' + L("srcdoc", "img") + '">'; document.body.append(fsrcdoc);
            \\  document.getElementById("pinglink").click();
            \\  if (navigator.serviceWorker) navigator.serviceWorker.register(L("sw-reg", "js")).catch(() => {{}});
            \\  setTimeout(() => document.documentElement.setAttribute("data-bench-result", JSON.stringify({{ done: true }})), 1500);
            \\}})();
            \\</script></body>
        , .{
            leak_origin, run, leak_origin, run, leak_origin, run,
            leak_origin, run, leak_origin, run, leak_origin, run,
            other_origin, run, leak_origin, run, leak_origin, run,
        });
    }
    if (std.mem.eql(u8, sub_path, "leak-refresh.html")) {
        return try alloc.dupe(u8, "<!doctype html><meta charset=\"utf-8\"><title>refresh</title>");
    }
    return null;
}

test "fidelity micro-WPT list and renderer work" {
    const a = std.testing.allocator;
    const list = try builtinWptListJson(a);
    defer a.free(list);
    try std.testing.expect(std.mem.find(u8, list, "micro-wpt/url-and-location.html") != null);
    const page = (try renderBuiltinWpt(a, "micro-wpt/workers-and-security.html", "http://127.0.0.1:9999")).?;
    defer a.free(page);
    try std.testing.expect(std.mem.find(u8, page, "SecurityError") != null);
}
