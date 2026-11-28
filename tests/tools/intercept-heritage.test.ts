import { describe, expect, it } from "vitest";
import {
	needsInterceptHeritage,
	rewriteInterceptHeritage,
} from "../../tools/intercept-heritage.mjs";

const file = "/repo/src/core/client/dom/x.ts";

describe("intercept heritage rewrite", () => {
	it("turns a global heritage into an iface() lookup, on the same line", () => {
		const src = "client.Intercept(class extends Blob {\n\tget size() {}\n});\n";
		const out = rewriteInterceptHeritage(src, file);
		expect(out.split("\n")[0]).toBe(
			'client.Intercept(class extends $sjIface("Blob") {'
		);
		expect(out.split("\n")[1]).toBe("\tget size() {}");
		expect(out).toContain('import { iface as $sjIface } from "@client/iface";');
	});

	it("leaves a heritage bound in the file alone", () => {
		const src =
			'import { GlobalScope } from "@client/index";\nclient.Intercept(class extends GlobalScope {});\n';
		expect(rewriteInterceptHeritage(src, file)).toBe(src);
	});

	it("only touches the client's modules, not iface.ts itself", () => {
		const src = "client.Intercept(class extends Blob {});";
		expect(needsInterceptHeritage(src, "/repo/src/core/shared/x.ts")).toBe(
			false
		);
		expect(needsInterceptHeritage(src, "/repo/src/core/client/iface.ts")).toBe(
			false
		);
		expect(
			needsInterceptHeritage(src, "C:\\repo\\src\\core\\client\\dom\\x.ts")
		).toBe(true);
	});

	it("fails the build on what it can't rewrite", () => {
		expect(() =>
			rewriteInterceptHeritage("client.Intercept(Foo);", file)
		).toThrow(/inline class expression/);
		expect(() =>
			rewriteInterceptHeritage("client.Intercept(class extends a.B {});", file)
		).toThrow(/bare interface name/);
	});
});
