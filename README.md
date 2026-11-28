<h1 align="center">Scramjet</h1>
<div align="center">
  <img src="assets/scramjet.png" height="200" />
</div>

<div align="center">
  <a href="https://www.npmjs.com/package/@mercuryworkshop/scramjet"><img src="https://img.shields.io/npm/v/@mercuryworkshop/scramjet.svg?maxAge=3600" alt="npm version" /></a>
  <img src="https://img.shields.io/github/issues/MercuryWorkshop/scramjet?style=flat&color=orange" />
  <img src="https://img.shields.io/github/stars/MercuryWorkshop/scramjet?style=flat&color=orange" />
</div>

---

Scramjet is an experimental interception-based web proxy designed to evade internet censorship and bypass arbitrary browser restrictions.<br><br>
Scramjet allows you to sandbox arbitrary web content, bypass CORS restrictions on loading websites, and instrument and debug websites inside the browser itself. This is accomplished through a combination of interception, rewriting, and sandboxing techniques. You can learn more about the technical details <a href="https://developer.puter.com/blog/how-I-ported-the-web-to-the-web/"><strong>here</strong></a>.<br><br>

<div align="center">
 <a href="https://github.com/MercuryWorkshop/scramjet/wiki">Documentation</a> | <a href="https://scramjet.mercurywork.shop">Playground</a> | <a href="https://discord.gg/tmApqGqfX2">Discord</a>
</div>

## Supported Sites

Some of the popular websites that Scramjet supports include:

- [Google](https://google.com)
- [Youtube](https://youtube.com)
- [Instagram](https://instagram.com)
- [ChatGPT](https://chatgpt.com)
- [Reddit](https://reddit.com)
- [Twitter](https://twitter.com)
- [Discord](https://discord.com)
- [Spotify](https://spotify.com)
- [GeForce NOW](https://play.geforcenow.com/)
- [now.gg](https://now.gg)

## The package

Everything ships in the one package, `@mercuryworkshop/scramjet`:

| Import                                   | What it is                                                                           |
| ---------------------------------------- | ------------------------------------------------------------------------------------ |
| `@mercuryworkshop/scramjet`              | the core, read off the `$scramjet` global that `dist/scramjet.js` sets               |
| `@mercuryworkshop/scramjet/bundled`      | the core as a self-contained ES module                                               |
| `@mercuryworkshop/scramjet/bundled-wasm` | the same, with `scramjet.wasm` inlined                                               |
| `@mercuryworkshop/scramjet/controller`   | the controller, read off the `$scramjetController` global (`dist/controller.api.js`) |
| `@mercuryworkshop/scramjet/utils`        | the utils (`HttpCachePlugin` and the rest)                                           |
| `@mercuryworkshop/scramjet/rpc`          | the RPC helper the controller, service worker and frames talk over                   |
| `@mercuryworkshop/scramjet/path`         | `scramjetPath`, the `dist/` directory to serve                                       |

The page loads `scramjet.js` and then `controller.api.js` as classic scripts,
and the service worker imports `controller.sw.js`; `scramjet.wasm` is fetched
by the controller.

### The rewriters

JavaScript, CSS and HTML are rewritten by Zig compiled to WebAssembly
(`dist/scramjet.wasm`), in `zig/packages/rewriters`:

- **JavaScript**: [Yuku](https://github.com/yuku-toolchain/yuku) parses, and
  `rewriters/js` rewrites. It is a port of the Rust/oxc rewriter, with the
  escapes that one let through closed (see
  `zig/packages/rewriters/js/tests/1*.js`).
- **CSS**: a fork of [zss](https://github.com/chadwain/zss) tokenizes, so a
  `url(` inside a string or a comment is left alone, and `image-set()`
  strings are rewritten too. zss also carries a lightningcss-compatible
  transform (minify, lowering for browser targets, CSS modules), exported as
  `transformCss`.
- **HTML**: a fork of [rem](https://github.com/chadwain/rem) builds exactly
  the DOM htmlparser2 builds (`tests/core/rem-parity.spec.ts`), several times
  faster.

The TypeScript side of the bridge is `src/zig`.

## Development

### Dependencies

- [Bun](https://bun.sh) 1.4 (package manager, scripts)
- Node.js 24 (Runway runs on it)
- [Zig](https://ziglang.org) `0.17.0-dev.1756` or newer, for the WebAssembly

### Building

```sh
bun install
bun run build        # zig build wasm, rolldown, then the type declarations
```

`bun run zig:build` builds only `dist/scramjet.wasm`, `bun run build:js` only
the bundles, and `bun run dev` rebuilds the bundles on change.

### Checks

```sh
bun run test         # vitest: unit, parser parity, rewriter fixtures, package layout
bun run zig:test     # every Zig package's own tests
bun run typecheck
bun run lint         # oxlint, with scramjet's own rules (tools/oxlint)
bun run format       # oxfmt
bun run analyze      # fallow: unused code, cycles, duplication
bun run test:runway  # the Runway browser suite (needs `bunx playwright install chromium`)
```
