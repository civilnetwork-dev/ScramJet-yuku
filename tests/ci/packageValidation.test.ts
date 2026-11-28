/**
 * The package as `bun run build` leaves it: every file the exports map and the
 * bin point at, with sourcemaps beside the bundles and declarations for every
 * typed entry. Run after a build (`bun run prepack`).
 */

import { existsSync, readFileSync } from "node:fs";
import { glob } from "glob";
import { describe, expect, it } from "vitest";

const pkg = JSON.parse(readFileSync("package.json", "utf8"));

/** every file `exports` and `bin` name, by condition */
function packageTargets(): string[] {
	const targets = new Set<string>();
	const visit = (value: unknown) => {
		if (typeof value === "string") targets.add(value.replace(/^\.\//, ""));
		else if (value && typeof value === "object")
			Object.values(value).forEach(visit);
	};
	visit(pkg.exports);
	visit(pkg.bin);

	return [...targets].filter((t) => t !== "package.json");
}

const BUNDLES = [
	"dist/scramjet.js",
	"dist/scramjet.mjs",
	"dist/scramjet_bundled.js",
	"dist/scramjet_bundled.mjs",
	"dist/controller.api.js",
	"dist/controller.inject.js",
	"dist/controller.sw.js",
	"dist/scramjet-utils.js",
	"dist/scramjet-utils.mjs",
	"dist/rpc.mjs",
	"dist/rewrite.worker.js",
];

describe("the built package", () => {
	it("has every file its exports and bin point at", () => {
		expect(packageTargets().filter((t) => !existsSync(t))).toEqual([]);
	});

	it("has every bundle, the stubs and the wasm", () => {
		const files = [
			...BUNDLES,
			"dist/scramjet-external.mjs",
			"dist/controller-external.mjs",
			"dist/scramjet.wasm",
		];
		expect(files.filter((f) => !existsSync(f))).toEqual([]);
	});

	it("has a sourcemap for every bundle", () => {
		expect(
			BUNDLES.map((f) => `${f}.map`).filter((m) => !existsSync(m))
		).toEqual([]);
	});

	it("has declarations without the repository's path aliases", async () => {
		const declarations = await glob("dist/types/**/*.d.ts");
		expect(declarations.length).toBeGreaterThan(0);
		const aliased = declarations.filter((file) =>
			/from ["'](@\/|@client\/|@rewriters\/|@zig\/)/.test(
				readFileSync(file, "utf8")
			)
		);
		expect(aliased).toEqual([]);
	});

	it("loads the controller and the utils next to the core, not with a copy of it", () => {
		// the core is ~400KB minified; a controller that bundled it would be too
		for (const file of ["dist/controller.api.js", "dist/scramjet-utils.js"]) {
			expect(readFileSync(file).byteLength).toBeLessThan(64 * 1024);
		}
	});

	it("ships a valid wasm binary", () => {
		const wasm = readFileSync("dist/scramjet.wasm");
		expect([...wasm.subarray(0, 4)]).toEqual([0x00, 0x61, 0x73, 0x6d]);
		expect(WebAssembly.validate(wasm)).toBe(true);
	});

	it("leaves no TC39 decorator unlowered", () => {
		for (const file of BUNDLES.filter((f) => !f.includes("create-proxy-app"))) {
			expect(readFileSync(file, "utf8"), file).not.toMatch(
				/@(Arguments|Returns|Type|Constructor)\(/
			);
		}
	});
});
