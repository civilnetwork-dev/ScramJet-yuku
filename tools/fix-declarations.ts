/**
 * Makes `dist/types` usable from outside this repository, after
 * `tsc -p tsconfig.types.json` has written it:
 *
 * - the path aliases (`@/`, `@client/`, `@rewriters/`, `@zig/`) only mean
 *   something with this repository's tsconfig, so they are rewritten to
 *   relative paths, as `tsc-alias` did;
 * - hand-written declarations (`types.d.ts`, `global.d.ts`) are not emitted
 *   by tsc, so the ones the emitted declarations import are copied over.
 */
import {
	copyFileSync,
	existsSync,
	readdirSync,
	readFileSync,
	writeFileSync,
} from "node:fs";
import { dirname, join, relative, resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const src = join(root, "src");
const out = join(root, "dist/types");

const aliases: [string, string][] = [
	["@rewriters/", "core/shared/rewriters/"],
	["@client/", "core/client/"],
	["@zig/", "zig/"],
	["@/", "core/"],
];

function walk(dir: string, files: string[] = []): string[] {
	for (const entry of readdirSync(dir, { withFileTypes: true })) {
		const path = join(dir, entry.name);
		if (entry.isDirectory()) walk(path, files);
		else files.push(path);
	}

	return files;
}

// hand-written declarations, copied where tsc would have put them
for (const file of walk(src)) {
	if (!file.endsWith(".d.ts")) continue;
	const target = join(out, relative(src, file));
	if (existsSync(dirname(target)) && !existsSync(target))
		copyFileSync(file, target);
}

const specifier = /(from\s+|import\s*\(\s*|import\s+)(["'])([^"']+)\2/g;
let rewritten = 0;
for (const file of walk(out)) {
	if (!file.endsWith(".d.ts")) continue;
	const text = readFileSync(file, "utf8");
	const next = text.replace(specifier, (match, lead, quote, spec: string) => {
		const alias = aliases.find(([prefix]) => spec.startsWith(prefix));
		if (!alias) return match;
		let rel = relative(
			dirname(file),
			join(out, alias[1], spec.slice(alias[0].length))
		).replaceAll("\\", "/");
		if (!rel.startsWith(".")) rel = "./" + rel;

		return `${lead}${quote}${rel}${quote}`;
	});
	if (next !== text) {
		writeFileSync(file, next);
		rewritten++;
	}
}

console.log(`fix-declarations: rewrote aliases in ${rewritten} files`);
