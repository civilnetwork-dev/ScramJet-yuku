/**
 * rem, the Zig HTML parser the rewriter parses with, has to build exactly the
 * DOM the vendored htmlparser2 builds: every rule in `htmlRules.ts`, and the
 * serializer, were written against htmlparser2's trees.
 */
import { readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { parseDocument, type ParserOptions } from "@/shared/htmlparser";
import { setWasmBytes } from "../../src/zig/wasm";
import { zigParseDocument } from "../../src/zig/packages";

/** a tree as lines, attributes in order, for a readable diff */
function dump(node: any, out: string[] = [], depth = 0): string[] {
	const pad = "  ".repeat(depth);
	const children = (n: any) => {
		for (let i = 0; i < n.children.length; i++) {
			expect(n.children[i].parent).toBe(n);
			dump(n.children[i], out, depth + 1);
		}
	};
	switch (node.type) {
		case "root":
			out.push(pad + "#root");
			children(node);
			break;
		case "text":
			out.push(pad + "#text " + JSON.stringify(node.data));
			break;
		case "comment":
			out.push(pad + "#comment " + JSON.stringify(node.data));
			break;
		case "directive":
			out.push(
				pad + `#pi ${JSON.stringify(node.name)} ${JSON.stringify(node.data)}`
			);
			break;
		case "cdata":
			out.push(pad + "#cdata");
			children(node);
			break;
		default:
			out.push(
				pad + `<${node.name} ${JSON.stringify(Object.entries(node.attribs))}`
			);
			children(node);
	}

	return out;
}

const fixtures = resolve("tests/core/htmlparser/__fixtures__/Documents");

const snippets = [
	"<p><div>a</p></div>",
	"<table><tr><td>1<td>2</table>",
	"<script>if (a < b && '</scr' + 'ipt>') {}</script><p>after",
	"<textarea><b>not bold</b></textarea>",
	"<title>&amp; &lt;b&gt;</title>",
	"<style>a > b { content: '</sty' }</style>",
	"<noscript><img src=x></noscript>",
	"&notin; &notit; &#x0; &#128512; &amp &AMP; &unknown;",
	"<input disabled value=x value=y checked>",
	"<svg><foreignObject><p>html</p></foreignObject><path d=M0/></svg>",
	"<math><mi>x</mi><annotation-xml><b>y</b></annotation-xml></math>",
	"<svg><![CDATA[a<b]]></svg><![CDATA[html]]>",
	"<!---><!-- -- --><!--a--!><!x bogus>",
	"</br><br/><BR><DiV CLASS=A>x</dIv>",
	"<a href=x/>link</a><img src=a.png alt='it''s'>",
	"<?xml version='1.0'?><!DOCTYPE html PUBLIC '-//W3C'>",
	"<plaintext><b>",
	"<p>unclosed <b>bold <i>both</b> italic",
	"text only, no tags & no entities",
	"<template><tr><td>in</td></tr></template>",
	"<select><option>a<option>b</select>",
	"<iframe srcdoc='<p>x</p>'></iframe><object data=a></object>",
	"<div attr=\"&quot;quoted&quot;\" other='&#39;' bare=a&b></div>",
];

const variants: ParserOptions[] = [
	{},
	{ scriptingEnabled: false },
	{ startingForeignContext: "svg" },
	{ startingForeignContext: "math" },
	{ xmlMode: true },
];

beforeAll(() => {
	setWasmBytes(readFileSync(resolve("dist/scramjet.wasm")));
});

describe("rem builds the DOM htmlparser2 builds", () => {
	for (const file of readdirSync(fixtures)) {
		it(file, () => {
			const html = readFileSync(join(fixtures, file), "utf8");
			const options = { xmlMode: file.endsWith(".xml") };
			expect(dump(zigParseDocument(html, options))).toEqual(
				dump(parseDocument(html, options))
			);
		});
	}

	for (const options of variants) {
		it(`snippets with ${JSON.stringify(options)}`, () => {
			for (const html of snippets) {
				expect(dump(zigParseDocument(html, options)), html).toEqual(
					dump(parseDocument(html, options))
				);
			}
		});
	}
});
