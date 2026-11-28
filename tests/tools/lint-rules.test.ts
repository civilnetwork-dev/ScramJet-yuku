/**
 * The core's own lint rules (`tools/oxlint/*`), run through oxlint as `bun
 * run lint` runs them: every snippet is a file of its own in one directory,
 * linted in a single oxlint run.
 */
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

const plugin = resolve("tools/oxlint/scramjet-core-plugin.mjs").replaceAll(
	"\\",
	"/"
);
const oxlint = resolve("node_modules/oxlint/bin/oxlint");

const DRAIN = 'import { drain } from "@/shared/snapshot";\n';
const brandCheck = (
	body: string,
	iface = "Blob",
	member = `get size() { ${body} }`
) => `client.Intercept(class extends ${iface} { ${member} });`;

type Case = { rule: string; code: string; flagged: boolean };
const cases: Case[] = [];
const add = (rule: string, flagged: boolean, codes: string[]) => {
	for (const code of codes) cases.push({ rule, code, flagged });
};

add(
	"intercept-brand-check",
	true,
	[
		"return 1;",
		"void super.slice; return 1;",
		"new client.native.Blob(this); return 1;",
		"void new client.native.Blob(this).slice; return 1;",
		"if (flag) super.slice(); return 1;",
		"const later = () => super.slice(); return 1;",
		"try { super.slice(); } catch {} return 1;",
		"void super.toString(); return 1;",
		"new client.native.Blob(this).size = 1; return 1;",
		"void new client.native.Node(this).ELEMENT_NODE; return 1;",
		"Reflect_apply(super.slice, other, args); return 1;",
	].map((body) => brandCheck(body))
);
add(
	"intercept-brand-check",
	false,
	[
		"return super.size;",
		"void super.size; return 1;",
		"super.slice(); return 1;",
		"new client.native.Blob(this).slice(); return 1;",
		"void new client.native.Blob(this).size; return 1;",
		"if (flag) return super.size; super.slice(); return 1;",
		"try { return super.size; } catch { throw Error(); }",
		"Reflect_apply(super.slice, this, args); return 1;",
	].map((body) => brandCheck(body))
);
add("intercept-brand-check", false, [
	// lib.dom spells `style` as a get/set accessor pair, not a property
	brandCheck("", "HTMLElement", "get style() { return wrap(super.style); }"),
	// assigning a writable attribute runs its native setter on `this`
	brandCheck(
		"",
		"CSSStyleDeclaration",
		"set cssText(v) { super.cssText = v; touched(this); }"
	),
	// worker-only interfaces come from lib.webworker
	brandCheck(
		"",
		"SharedWorkerGlobalScope",
		"get name() { return strip(super.name); }"
	),
]);
add("intercept-brand-check", true, [
	brandCheck("", "Document", "set title(v) { store(v); }"),
	brandCheck(
		"",
		"Document",
		"get title() { if (mine) return ''; return super.title; }"
	),
]);

add("no-unsafe-iteration", true, [
	"for (const x of xs) f(x);",
	"const [a, b] = pair;",
	"f(...args);",
	"const copy = [...xs];",
	// a local called drain is not the snapshot's
	"const drain = (x) => x; for (const x of drain(xs)) f(x);",
	// drain covers the collection, not destructuring of each element
	DRAIN + "for (const [k, v] of drain(entries)) f(k, v);",
]);
add("no-unsafe-iteration", false, [
	DRAIN + "for (const x of drain(xs)) f(x);",
	"for (let i = 0; i < xs.length; i++) f(xs[i]);",
	"const copy = { ...obj };",
	"const { a, b } = obj;",
]);

add("no-instanceof", true, ["a instanceof B;"]);
add("no-instanceof", false, ["client.box.instanceof(a, 'B');"]);

let dir: string;
const flaggedRules = new Map<number, Set<string>>();

beforeAll(() => {
	dir = mkdtempSync(join(tmpdir(), "scramjet-lint-"));
	cases.forEach((c, i) => writeFileSync(join(dir, `case${i}.ts`), c.code));
	writeFileSync(
		join(dir, ".oxlintrc.json"),
		JSON.stringify({
			jsPlugins: [{ name: "scramjet-core", specifier: plugin }],
			rules: Object.fromEntries(
				[...new Set(cases.map((c) => c.rule))].map((r) => [
					`scramjet-core/${r}`,
					"error",
				])
			),
		})
	);
	const result = spawnSync(
		process.execPath,
		[oxlint, "-c", join(dir, ".oxlintrc.json"), "--format", "json", dir],
		{ encoding: "utf8", maxBuffer: 1 << 26 }
	);
	const report = JSON.parse(result.stdout);
	for (const diagnostic of report.diagnostics) {
		const index = Number(/case(\d+)\.ts$/.exec(diagnostic.filename)?.[1]);
		const rule = /^scramjet-core\((.+)\)$/.exec(diagnostic.code)?.[1];
		if (Number.isNaN(index) || !rule) continue;
		if (!flaggedRules.has(index)) flaggedRules.set(index, new Set());
		flaggedRules.get(index)!.add(rule);
	}
});

afterAll(() => rmSync(dir, { recursive: true, force: true }));

describe("scramjet-core lint rules", () => {
	cases.forEach((c, i) => {
		it(`${c.rule} ${c.flagged ? "rejects" : "accepts"}: ${c.code}`, () => {
			expect(flaggedRules.get(i)?.has(c.rule) ?? false).toBe(c.flagged);
		});
	});
});
