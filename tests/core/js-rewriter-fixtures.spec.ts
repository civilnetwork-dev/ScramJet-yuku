/**
 * The JS rewriter's fixtures (`zig/packages/rewriters/js/tests/*.js`), each
 * rewritten by the Zig build and run as a classic script in a realm of its
 * own, with the runtime's helpers stubbed as the Rust rewriter's test runner
 * stubbed them. A fixture fails by calling `fail()`, or by letting anything
 * reach the real `location` setter.
 *
 * 10 to 15 are escapes the Rust rewriter let through and the Zig one closes.
 */
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import vm from "node:vm";
import { beforeAll, describe, expect, it } from "vitest";
import { setWasmBytes } from "../../src/zig/wasm";
import { zigRewriteJs } from "../../src/zig/packages";

const fixtures = resolve("zig/packages/rewriters/js/tests");

const options = {
	prefix: "/scrammedjet/",
	wrapfn: "$wrap",
	wrappropertybase: "$sj_",
	wrappropertyfn: "$prop",
	callfn: "$call",
	cleanrestfn: "$clean",
	importfn: "$import",
	rewritefn: "$rewrite",
	metafn: "$meta",
	pushsourcemapfn: "$pushsourcemap",
	registerrealmfn: "$registerrealm",
	trysetfn: "$tryset",
	templocid: "$temploc",
	tempreceiverid: "$tempreceiver",
	tempcalleeid: "$tempcallee",
	tempunusedid: "$tempunused",
	sourcemaps: false,
	destructureRewrites: true,
	incumbency: "none",
	sourcetag: "glongle1",
	scriptId: "0",
};

// what the runtime is, cut down to what the fixtures can observe: `$wrap`
// hides the window, `top` and `location`, and the `$sj_` properties read
// through it, as `client/shared/wrap.ts` defines them on Object.prototype
const RUNTIME = `
const self = window;
function $wrap(val) {
	if (val === window || val == "location" || val == top) return "";
	return val;
}
function $prop(prop) {
	if (prop === "location" || prop === "top" || prop === "eval" || prop === "parent") return "$sj_" + prop;
	return prop;
}
for (const p of ["location", "top", "parent", "eval"]) {
	Object.defineProperty(Object.prototype, "$sj_" + p, {
		get() { return $wrap(this[p]); },
		set(v) {
			// the window's location is navigated through the proxy
			if (p === "location" && (this === window || this === globalThis)) {
				lastSet = v;
				return;
			}
			this[p] = v;
		},
		configurable: true,
	});
}
function assert(val) { if (!val) fail(); }
var lastSet;
function $tryset(target, op, value) {
	if (target == "location") { lastSet = value; return true; }
	return false;
}
function $clean() {}
function check(val) {
	if (val === window || val === top || val === "location") fail();
}
`;

function run(code: string) {
	// a realm with an ordinary global object, so that a `var location` at the
	// top level is the no-op it is on a window
	const global = vm.createContext(vm.constants.DONT_CONTEXTIFY);
	vm.runInContext(
		`
		globalThis.window = {};
		globalThis.top = {};
		globalThis.parent = globalThis.top;
		globalThis.fail = () => { throw new Error("fail"); };
		const setter = () => { throw new Error("fail: window.location got set"); };
		Object.defineProperty(globalThis, "location", { get: () => "location", set: setter });
		Object.defineProperty(window, "location", { get: () => "location", set: setter });
		`,
		global
	);
	vm.runInContext(RUNTIME, global);
	vm.runInContext(code, global, { timeout: 5000 });
}

beforeAll(() => {
	setWasmBytes(readFileSync(resolve("dist/scramjet.wasm")));
});

describe("JS rewriter fixtures", () => {
	for (const file of readdirSync(fixtures).filter((f) => f.endsWith(".js"))) {
		it(file, () => {
			const source = readFileSync(join(fixtures, file), "utf8");
			const { js } = zigRewriteJs(
				options,
				source,
				"https://google.com/glorngle/si.js",
				file,
				false,
				(url) => encodeURIComponent(url)
			);
			const rewritten = new TextDecoder().decode(js);
			expect(rewritten).not.toBe(source);
			expect(() => run(rewritten)).not.toThrow();
		});
	}
});
