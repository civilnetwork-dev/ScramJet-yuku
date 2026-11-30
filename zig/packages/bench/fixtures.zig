//! The local pages the speed scenarios load, generated rather than stored:
//!
//! - `article.html`: a long text page with a stylesheet, a script and images,
//!   the shape of a news article or a docs page;
//! - `many.html`: 200 subresources, 100 images, 50 scripts and 50
//!   stylesheets, each its own request;
//! - `spa.html`: a single-page app that makes 20 `pushState` navigations,
//!   each rendering a list, and puts the mean time of one in its title;
//! - `corpus.html`: every script of the rewrite corpus, so a load is mostly
//!   fetching and rewriting real-world JavaScript.

const std = @import("std");

const lorem =
    "Scramjet rewrites the web as it loads: every script, stylesheet and document " ++
    "passes through the rewriter before the page sees it, so the cost of a load is " ++
    "the network plus the rewrite. This paragraph is filler that a reader would skim. ";

fn svg(alloc: std.mem.Allocator, n: usize) ![]u8 {
    return std.fmt.allocPrint(alloc,
        \\<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="64" height="64" fill="hsl({d},60%,50%)"/></svg>
    , .{(n * 37) % 360});
}

fn article(alloc: std.mem.Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeAll(
        \\<!doctype html><html lang="en"><head><meta charset="utf-8">
        \\<title>An article</title><link rel="stylesheet" href="article.css">
        \\<script src="article.js" defer></script></head><body><main><h1>An article</h1>
    );
    for (0..60) |i| {
        if (i % 12 == 0) try w.print("<h2>Section {d}</h2><img src=\"img/{d}.svg\" alt=\"\">", .{ i / 12, i / 12 });
        try w.print("<p>{s}<a href=\"#s{d}\">a link</a> {s}</p>", .{ lorem, i, lorem });
    }
    try w.writeAll("</main></body></html>");
    return out.toOwnedSlice();
}

const article_css =
    \\body { font: 16px/1.6 system-ui, sans-serif; max-width: 70ch; margin: auto; }
    \\h1, h2 { line-height: 1.2; } img { display: block; width: 64px; height: 64px; }
    \\main { background: url(img/9.svg) no-repeat right top; }
    \\a { color: #2255cc; } a:hover { text-decoration: underline; }
;

const article_js =
    \\// what a page script does on load: read where it is, touch the DOM
    \\document.addEventListener("DOMContentLoaded", () => {
    \\  const links = document.querySelectorAll("a");
    \\  for (const a of links) a.dataset.from = location.pathname;
    \\  const note = document.createElement("p");
    \\  note.textContent = `${links.length} links on ${location.host}`;
    \\  document.body.append(note);
    \\});
;

fn many(alloc: std.mem.Allocator) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeAll("<!doctype html><html><head><meta charset=\"utf-8\"><title>200 subresources</title>");
    for (0..50) |i| try w.print("<link rel=\"stylesheet\" href=\"m/c{d}.css\">", .{i});
    try w.writeAll("</head><body>");
    for (0..100) |i| try w.print("<img src=\"m/i{d}.svg\" width=\"16\" height=\"16\" alt=\"\">", .{i});
    for (0..50) |i| try w.print("<script src=\"m/s{d}.js\"></script>", .{i});
    try w.writeAll("</body></html>");
    return out.toOwnedSlice();
}

const spa_html =
    \\<!doctype html><html><head><meta charset="utf-8"><title>spa</title></head>
    \\<body><nav></nav><main id="view"></main><script src="spa.js"></script></body></html>
;

const spa_js =
    \\// a router: each navigation pushes a state and renders a list of 200 items
    \\const view = document.getElementById("view");
    \\function render(n) {
    \\  const ul = document.createElement("ul");
    \\  for (let i = 0; i < 200; i++) {
    \\    const li = document.createElement("li");
    \\    const a = document.createElement("a");
    \\    a.href = `?page=${n}&item=${i}`;
    \\    a.textContent = `page ${n} item ${i}`;
    \\    li.append(a);
    \\    ul.append(li);
    \\  }
    \\  view.replaceChildren(ul);
    \\}
    \\addEventListener("popstate", () => render(new URLSearchParams(location.search).get("page")));
    \\addEventListener("load", async () => {
    \\  const navigations = 20;
    \\  let work = 0;
    \\  for (let n = 1; n <= navigations; n++) {
    \\    const t = performance.now();
    \\    history.pushState({ n }, "", `?page=${n}`);
    \\    render(new URLSearchParams(location.search).get("page"));
    \\    // force the layout the render causes, so it is timed with it
    \\    void view.offsetHeight;
    \\    work += performance.now() - t;
    \\    // paint between navigations as a real app would, untimed: the wait is
    \\    // the display's frame period, the same with or without a proxy
    \\    await new Promise((r) => requestAnimationFrame(() => r()));
    \\  }
    \\  document.title = "done:" + (work / navigations).toFixed(3);
    \\});
;

const blank_html =
    \\<!doctype html><html><head><meta charset="utf-8"><title>blank</title></head><body></body></html>
;

const frames_html =
    \\<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Twenty frames</title>
    \\<style>body{margin:8px;font:14px sans-serif}iframe{width:300px;height:250px;border:1px solid #ccc;margin:4px}</style>
    \\</head><body><h1>Twenty ad-like frames</h1><div id="slots"></div><script>
    \\const params = new URLSearchParams(location.search);
    \\const n = Number(params.get("n") || 20);
    \\const other = params.get("other") || location.origin;
    \\let loaded = 0, ready = 0;
    \\const done = () => {
    \\  document.documentElement.setAttribute("data-bench-result", JSON.stringify({ done: true, frames: n, loaded, ready }));
    \\};
    \\addEventListener("message", (event) => {
    \\  if (!event.data || !event.data.ready) return;
    \\  ready++;
    \\  if (loaded === n && ready === n) done();
    \\});
    \\for (let i = 0; i < n; i++) {
    \\  const frame = document.createElement("iframe");
    \\  frame.src = `${other}/fixtures/frame.html?slot=${i}`;
    \\  frame.addEventListener("load", () => {
    \\    loaded++;
    \\    if (loaded === n) setTimeout(done, 100);
    \\  });
    \\  document.getElementById("slots").append(frame);
    \\}
    \\if (!n) done();
    \\</script></body></html>
;

const frame_html =
    \\<!doctype html><html lang="en"><head><meta charset="utf-8"><title>embedded slot</title>
    \\<style>body{margin:0;font:13px sans-serif;background:#f3f0e8}.card{padding:10px}</style>
    \\</head><body><div class="card">
    \\<img id="picture" width="280" height="140" alt=""><p id="copy"></p>
    \\<a id="more" href="/fixtures/article.html">Learn more</a></div>
    \\<script src="/fixtures/m/s7.js"></script><script>
    \\const slot = Number(new URLSearchParams(location.search).get("slot") || 0);
    \\document.getElementById("picture").src = `/fixtures/m/i${slot}.svg`;
    \\document.getElementById("copy").textContent = `Embedded card number ${slot}, with some text to lay out.`;
    \\const canvas = document.createElement("canvas");
    \\canvas.width = 280; canvas.height = 40;
    \\const ctx = canvas.getContext("2d");
    \\ctx.fillStyle = `hsl(${slot * 17}, 60%, 60%)`;
    \\ctx.fillRect(0, 0, 280, 40);
    \\document.querySelector(".card").append(canvas);
    \\const seen = [];
    \\new IntersectionObserver((entries) => seen.push(entries.length)).observe(canvas);
    \\let ticks = 0;
    \\setInterval(() => ticks++, 1000);
    \\addEventListener("message", () => {});
    \\parent.postMessage({ slot, ready: true }, "*");
    \\</script></body></html>
;

const rewrite_html =
    \\<!doctype html><html lang="en"><head><meta charset="utf-8"><title>rewrite throughput</title></head>
    \\<body><p id="status">loading</p><script>
    \\(() => {
    \\  const now = performance.now.bind(performance);
    \\  const stringify = JSON.stringify;
    \\  const root = document.documentElement;
    \\  const head = document.head;
    \\  const status = document.getElementById("status");
    \\  const createElement = document.createElement.bind(document);
    \\  const setTimer = setTimeout, clearTimer = clearTimeout;
    \\  const PER_SCRIPT_TIMEOUT = 120000;
    \\  let current = null;
    \\  const caught = (m) => { if (current && current.threw === null) current.threw = String(m).slice(0, 300); };
    \\  addEventListener("error", (e) => { if (e.target === window || e.target === undefined) caught(e.message || e.error); }, true);
    \\  addEventListener("unhandledrejection", (e) => caught("unhandled rejection: " + e.reason));
    \\  const finish = (res) => { root.dataset.benchResult = stringify(res); status.textContent = res.error ? "error: " + res.error : "done in " + res.total_ms.toFixed(0) + " ms"; };
    \\  const load = (entry) => new Promise((resolve) => {
    \\    const script = createElement("script");
    \\    if (entry.module) script.type = "module";
    \\    const rec = { id: entry.id, bytes: entry.bytes, module: entry.module, ms: null, ok: false, threw: null };
    \\    current = rec;
    \\    let timer;
    \\    const settle = (ok, why) => {
    \\      if (rec.ms !== null) return;
    \\      rec.ms = now() - start;
    \\      rec.ok = ok;
    \\      if (why) rec.threw = why;
    \\      clearTimer(timer);
    \\      resolve(rec);
    \\    };
    \\    script.addEventListener("load", () => settle(true));
    \\    script.addEventListener("error", () => settle(false, rec.threw || "error event"));
    \\    timer = setTimer(() => settle(false, "timeout"), PER_SCRIPT_TIMEOUT);
    \\    script.src = `/corpus/${entry.id}.js?r=${Math.random()}`;
    \\    const start = now();
    \\    head.appendChild(script);
    \\  });
    \\  (async () => {
    \\    const resp = await fetch("/fixtures/scripts.json", { cache: "no-store" });
    \\    if (!resp.ok) throw new Error("scripts.json HTTP " + resp.status);
    \\    const list = await resp.json();
    \\    const scripts = [];
    \\    const start = now();
    \\    for (const entry of list) {
    \\      status.textContent = `${scripts.length + 1}/${list.length} ${entry.id}`;
    \\      scripts.push(await load(entry));
    \\    }
    \\    current = null;
    \\    finish({ done: true, total_ms: now() - start, scripts });
    \\  })().catch((e) => finish({ done: true, error: String(e && e.message || e), total_ms: null, scripts: [] }));
    \\})();
    \\</script></body></html>
;

fn corpusPage(alloc: std.mem.Allocator, corpus_json: []const u8) ![]u8 {
    const Entry = struct { id: []const u8, module: bool };
    const parsed = try std.json.parseFromSlice([]const Entry, alloc, corpus_json, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    try w.writeAll("<!doctype html><html><head><meta charset=\"utf-8\"><title>script corpus</title>");
    for (parsed.value) |e| {
        try w.print("<script src=\"/corpus/{s}.js\"{s}></script>", .{ e.id, if (e.module) " type=\"module\"" else "" });
    }
    try w.writeAll("</head><body><p>corpus</p></body></html>");
    return out.toOwnedSlice();
}

/// The fixture at `name` (relative to `/fixtures/`), or null.
pub fn render(alloc: std.mem.Allocator, name: []const u8, corpus_json: []const u8) !?[]u8 {
    if (std.mem.eql(u8, name, "article.html")) return try article(alloc);
    if (std.mem.eql(u8, name, "article.css")) return try alloc.dupe(u8, article_css);
    if (std.mem.eql(u8, name, "article.js")) return try alloc.dupe(u8, article_js);
    if (std.mem.eql(u8, name, "many.html")) return try many(alloc);
    if (std.mem.eql(u8, name, "spa.html")) return try alloc.dupe(u8, spa_html);
    if (std.mem.eql(u8, name, "spa.js")) return try alloc.dupe(u8, spa_js);
    if (std.mem.eql(u8, name, "blank.html")) return try alloc.dupe(u8, blank_html);
    if (std.mem.eql(u8, name, "frames.html")) return try alloc.dupe(u8, frames_html);
    if (std.mem.eql(u8, name, "frame.html")) return try alloc.dupe(u8, frame_html);
    if (std.mem.eql(u8, name, "rewrite.html")) return try alloc.dupe(u8, rewrite_html);
    if (std.mem.eql(u8, name, "scripts.json")) return try alloc.dupe(u8, corpus_json);
    if (std.mem.eql(u8, name, "corpus.html")) return try corpusPage(alloc, corpus_json);

    if (numbered(name, "img/", ".svg")) |n| return try svg(alloc, n);
    if (numbered(name, "m/i", ".svg")) |n| return try svg(alloc, n);
    if (numbered(name, "m/c", ".css")) |n| return try std.fmt.allocPrint(alloc, ".c{d} {{ color: hsl({d}, 50%, 40%); background: url(i{d}.svg); }}\n", .{ n, (n * 7) % 360, n % 100 });
    if (numbered(name, "m/s", ".js")) |n| return try std.fmt.allocPrint(alloc, "window.__s{d} = (window.__s{d} || 0) + location.pathname.length;\n", .{ n, n });
    return null;
}

fn numbered(name: []const u8, prefix: []const u8, suffix: []const u8) ?usize {
    if (!std.mem.startsWith(u8, name, prefix) or !std.mem.endsWith(u8, name, suffix)) return null;
    if (name.len <= prefix.len + suffix.len) return null;
    return std.fmt.parseInt(usize, name[prefix.len .. name.len - suffix.len], 10) catch null;
}

test "fixtures render" {
    const alloc = std.testing.allocator;
    const page = (try render(alloc, "many.html", "[]")).?;
    defer alloc.free(page);
    try std.testing.expectEqual(@as(usize, 200), std.mem.count(u8, page, "src=\"m/") + std.mem.count(u8, page, "href=\"m/"));
    try std.testing.expect((try render(alloc, "nope.html", "[]")) == null);
    const css = (try render(alloc, "m/c3.css", "[]")).?;
    defer alloc.free(css);
    try std.testing.expect(std.mem.find(u8, css, "url(i3.svg)") != null);
}
