/**
 * Every bundle the package ships, built in order: the core first, since its
 * ESM build writes the stub (`scramjet-external.mjs`) the controller and the
 * utils take the core from, then the controller, whose IIFE writes the stub
 * the utils take it from. The rolldown CLI runs an array of configs one after
 * another.
 */
import { execSync } from "node:child_process";
import {
	existsSync,
	mkdirSync,
	readFileSync,
	readdirSync,
	writeFileSync,
} from "node:fs";
import { join, relative, resolve } from "node:path";
import ts from "typescript";
import { defineConfig, type Plugin, type RolldownOptions } from "rolldown";
import {
	needsInterceptHeritage,
	rewriteInterceptHeritage,
} from "./tools/intercept-heritage.mjs";

const rootDir = resolve(".");
const distDir = join(rootDir, "dist");
const wasmPath = join(distDir, "scramjet.wasm");
const coreStub = join(distDir, "scramjet-external.mjs");
const controllerStub = join(distDir, "controller-external.mjs");
const dev = process.env.DEV === "1";

const pkg = JSON.parse(readFileSync(join(rootDir, "package.json"), "utf-8"));
const version = pkg.version as string;
const commitHash = (() => {
	try {
		return execSync("git rev-parse --short HEAD", { encoding: "utf-8" }).trim();
	} catch {
		return "unknown";
	}
})();
const buildDate = new Date().toISOString();

const alias = {
	"@rewriters": join(rootDir, "src/core/shared/rewriters"),
	"@client": join(rootDir, "src/core/client"),
	"@zig": join(rootDir, "src/zig"),
	"@": join(rootDir, "src/core"),
};

// one package, one version: what the controller and the utils expect of the
// runtime they load next to is the version they were built with
const define = {
	VERSION: JSON.stringify(version),
	COMMITHASH: JSON.stringify(commitHash),
	BUILDDATE: JSON.stringify(buildDate),
	SCRAMJET_EXPECTED_VERSION: JSON.stringify(version),
	CONTROLLER_EXPECTED_VERSION: JSON.stringify(version),
};

const slash = (id: string) => id.replaceAll("\\", "/");

/** a decorator at the start of a line: a TC39 decorator on a class member */
const DECORATOR = /^[ \t]*@[A-Za-z_$][\w$]*/m;

/**
 * The TypeScript the bundler can't take as it is.
 *
 * - `client.Intercept(class extends X ...)` heritage is turned into a lookup
 *   that reads no global (`tools/intercept-heritage.mjs`).
 * - The interceptors declare their IDL with TC39 (2022-03) decorators, which
 *   rolldown's transformer leaves in place - and no browser parses yet. The
 *   files that have them are lowered by TypeScript, as swc lowered them
 *   under rspack; the rest go through rolldown's own transform.
 */
function sourcePlugin(): Plugin {
	return {
		name: "scramjet-source",
		transform: {
			filter: { id: /\.ts$/ },
			handler(code, id) {
				const file = slash(id);
				if (!file.includes("/src/") || file.endsWith(".d.ts")) return null;

				let out = code;
				if (needsInterceptHeritage(out, file)) {
					out = rewriteInterceptHeritage(out, file);
				}
				if (!DECORATOR.test(out)) return out === code ? null : { code: out };

				const result = ts.transpileModule(out, {
					fileName: file,
					reportDiagnostics: false,
					compilerOptions: {
						target: ts.ScriptTarget.ES2022,
						module: ts.ModuleKind.ESNext,
						experimentalDecorators: false,
						useDefineForClassFields: true,
						sourceMap: true,
						inlineSources: true,
					},
				});

				return {
					code: result.outputText.replace(/\/\/# sourceMappingURL=.*$/m, ""),
					map: result.sourceMapText ? JSON.parse(result.sourceMapText) : null,
				};
			},
		},
	};
}

const CLIENT_MODULES = "virtual:scramjet-client-modules";

/**
 * `virtual:scramjet-client-modules`: every module under the client's `dom/`,
 * `shared/` and `worker/`, each list by path - what rspack's
 * `import.meta.webpackContext` used to hand `ScramjetClient.hook()`.
 */
function clientModulesPlugin(): Plugin {
	const clientDir = join(rootDir, "src/core/client");
	const list = (sub: string): string[] => {
		const dir = join(clientDir, sub);
		if (!existsSync(dir)) return [];

		return readdirSync(dir, { recursive: true, withFileTypes: true })
			.filter(
				(e) => e.isFile() && e.name.endsWith(".ts") && !e.name.endsWith(".d.ts")
			)
			.map((e) => slash(join(e.parentPath, e.name)))
			.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
	};

	return {
		name: "scramjet-client-modules",
		resolveId(id) {
			return id === CLIENT_MODULES ? "\0" + CLIENT_MODULES : null;
		},
		load(id) {
			if (id !== "\0" + CLIENT_MODULES) return null;

			const imports: string[] = [];
			const groups: Record<string, string[]> = {};
			let n = 0;
			for (const group of ["dom", "shared", "worker"]) {
				groups[group] = [];
				for (const file of list(group)) {
					imports.push(`import * as m${n} from ${JSON.stringify(file)};`);
					groups[group].push(`m${n++}`);
				}
			}

			return [
				...imports,
				"export default {",
				...Object.entries(groups).map(
					([group, names]) => `\t${group}: [${names.join(", ")}],`
				),
				"};",
			].join("\n");
		},
	};
}

/**
 * The controller and the utils run next to an already loaded core, and the
 * utils next to a loaded controller: one copy of each per realm. Their
 * imports of the core (`@/index`) and of the controller resolve to the stubs
 * that read `$scramjet` and `$scramjetController` off the global, as they
 * did when each was its own package - never to a second, bundled copy.
 */
function globalStubsPlugin(stubs: {
	core?: boolean;
	controller?: boolean;
}): Plugin {
	return {
		name: "scramjet-global-stubs",
		async resolveId(source, importer, options) {
			if (!importer) return null;
			const from = slash(importer);
			if (from.includes("/src/core/")) return null;

			const resolved = await this.resolve(source, importer, {
				...options,
				skipSelf: true,
			});
			if (!resolved) return null;
			const id = slash(resolved.id);

			if (stubs.core && id.endsWith("/src/core/index.ts")) {
				if (!existsSync(coreStub))
					this.error(
						`${relative(rootDir, coreStub)} is missing: build the core first`
					);

				return coreStub;
			}
			if (
				stubs.controller &&
				id.endsWith("/src/controller/index.ts") &&
				!from.includes("/src/controller/")
			) {
				if (!existsSync(controllerStub))
					this.error(
						`${relative(rootDir, controllerStub)} is missing: build the controller first`
					);

				return controllerStub;
			}

			return null;
		},
	};
}

/**
 * Writes `stubFile`: the exports of the entry being built, read back off the
 * global the IIFE build assigns them to. A bundler consumer that imports the
 * package by name pays nothing for it - the stub is one destructure.
 */
function externalStubPlugin(stubFile: string, globalName: string): Plugin {
	return {
		name: `external-stub-${globalName}`,
		generateBundle(_options, bundle) {
			const names = new Set<string>();
			for (const chunk of Object.values(bundle)) {
				if (chunk.type === "chunk" && chunk.isEntry) {
					for (const name of chunk.exports)
						if (name !== "default") names.add(name);
				}
			}
			if (names.size === 0) this.error(`no exports to write ${stubFile} from`);

			mkdirSync(distDir, { recursive: true });
			writeFileSync(
				stubFile,
				[
					"// AUTO-GENERATED by externalStubPlugin in rolldown.config.ts - do not edit.",
					`// Re-exports of globalThis.${globalName}, which the IIFE bundle sets.`,
					`const __external = /** @type {any} */ (globalThis).${globalName};`,
					"export const {",
					...[...names].sort().map((name) => `\t${name},`),
					"} = __external;",
					"",
				].join("\n")
			);
		},
	};
}

/**
 * An `extend` IIFE assigns its exports to `this[name]`, and `this` is the
 * global only in a classic script run at the top level: scramjet.js
 * evaluated as a module or by strict code has no `this` at all. rspack
 * assigned to `self`; this assigns to `globalThis`, which is the global
 * wherever the bundle runs. The assignment ends the file, past every mapped
 * segment, so the sourcemap stays as it is.
 */
function globalThisPlugin(): Plugin {
	return {
		name: "scramjet-globalthis",
		renderChunk(code, _chunk, options) {
			if (options.format !== "iife" || !options.name) return null;
			const name = options.name;
			const from = new RegExp(
				`this\\.${name.replaceAll("$", "\\$")}( ?= ?)this\\.${name.replaceAll("$", "\\$")}( ?\\|\\| ?\\{\\})`
			);
			if (!from.test(code)) this.error(`no \`this.${name}\` assignment to fix`);

			return {
				code: code.replace(
					from,
					(_m, eq, or) => `globalThis.${name}${eq}globalThis.${name}${or}`
				),
				map: null,
			};
		},
	};
}

type Output = NonNullable<RolldownOptions["output"]>;

function browserBundle(opts: {
	input: string;
	output: Output;
	plugins?: Plugin[];
	wasm?: boolean;
}): RolldownOptions {
	return {
		input: join(rootDir, opts.input),
		platform: "browser",
		resolve: { alias },
		transform: {
			target: "es2022",
			define: {
				...define,
				REWRITERWASM: opts.wasm
					? JSON.stringify(readFileSync(wasmPath).toString("base64"))
					: "undefined",
			},
			inject: { dbg: [join(rootDir, "src/core/log.ts"), "default"] },
		},
		plugins: [
			sourcePlugin(),
			clientModulesPlugin(),
			globalThisPlugin(),
			...(opts.plugins ?? []),
		],
		output: opts.output,
	};
}

/**
 * An IIFE that assigns its exports to `globalThis[name]`. Not a top-level
 * `var`, which would make a NON-CONFIGURABLE property on the global - one
 * `wrap.ts` could never hide from a guest's `for (const k in window)`.
 */
const iife = (file: string, name: string) => ({
	file: join(distDir, file),
	format: "iife" as const,
	name,
	extend: true,
	sourcemap: true,
	minify: !dev,
	strict: false as const,
	// as rspack's `dynamicImportMode: "eager"`: one file per entry
	codeSplitting: false,
});

const esm = (file: string) => ({
	file: join(distDir, file),
	format: "esm" as const,
	sourcemap: true,
	minify: !dev,
	codeSplitting: false,
});

if (!existsSync(wasmPath)) {
	throw new Error(
		`${relative(rootDir, wasmPath)} is missing: build it first with \`bun run zig:build\``
	);
}

const configs: RolldownOptions[] = [
	// the core, as `$scramjet`
	browserBundle({
		input: "src/core/index.ts",
		output: iife("scramjet.js", "$scramjet"),
	}),
	browserBundle({
		input: "src/core/index.ts",
		output: esm("scramjet.mjs"),
		plugins: [externalStubPlugin(coreStub, "$scramjet")],
	}),
	browserBundle({
		input: "src/core/index.ts",
		output: iife("scramjet_bundled.js", "$scramjet"),
		wasm: true,
	}),
	browserBundle({
		input: "src/core/index.ts",
		output: esm("scramjet_bundled.mjs"),
		wasm: true,
	}),

	// the controller, as `$scramjetController`, next to a loaded core
	browserBundle({
		input: "src/controller/index.ts",
		output: iife("controller.api.js", "$scramjetController"),
		plugins: [
			globalStubsPlugin({ core: true }),
			externalStubPlugin(controllerStub, "$scramjetController"),
		],
	}),
	browserBundle({
		input: "src/controller/inject.ts",
		output: iife("controller.inject.js", "$scramjetController"),
		plugins: [globalStubsPlugin({ core: true })],
	}),
	browserBundle({
		input: "src/controller/sw.ts",
		output: iife("controller.sw.js", "$scramjetController"),
		plugins: [globalStubsPlugin({ core: true })],
	}),

	// the utils, as `$scramjetUtils`, next to a loaded core and controller
	browserBundle({
		input: "src/utils/index.ts",
		output: [
			iife("scramjet-utils.js", "$scramjetUtils"),
			esm("scramjet-utils.mjs"),
		],
		plugins: [globalStubsPlugin({ core: true, controller: true })],
	}),

	browserBundle({
		input: "src/rpc/index.ts",
		output: esm("rpc.mjs"),
	}),

	// dedicated off-main-thread WASM rewrite worker for large JS/CSS bundles
	browserBundle({
		input: "src/workers/rewrite.worker.ts",
		output: {
			file: join(distDir, "rewrite.worker.js"),
			format: "iife",
			sourcemap: true,
			minify: !dev,
			strict: false,
			codeSplitting: false,
		},
	}),
];

export default defineConfig(configs);
